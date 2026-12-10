module GaiaDB

using SQLite
using DBInterface
using DataFrames

const DB_PATH = normpath(joinpath(@__DIR__, "..", "db", "gaia.db"))

const VALID_STATES = Set(["QUEUED", "PREPARING", "READY", "SERVED", "CANCELLED"])
const TERMINAL_STATES = Set(["SERVED", "CANCELLED"])

# High-resolution UTC epoch time in milliseconds (matches browser timeOrigin + now)
now_epoch_ms() = time() * 1000.0

function with_db(f::Function)
    db = SQLite.DB(DB_PATH)
    try
        DBInterface.execute(db, "PRAGMA foreign_keys = ON;")
        DBInterface.execute(db, "PRAGMA busy_timeout = 3000;")
        return f(db)
    finally
        SQLite.close(db)
    end
end

function get_active_menu()
    return with_db() do db
        df = DBInterface.execute(
            db,
            "SELECT item_id, name, category, price FROM menu_items WHERE is_active = 1 ORDER BY category, name;"
        ) |> DataFrame
        return [Dict(pairs(row)) for row in eachrow(df)]
    end
end

function get_orders_with_items()
    return with_db() do db
        orders_df = DBInterface.execute(
            db,
            """
            SELECT order_id, table_label, server_state, total_amount, created_at, updated_at
            FROM orders
            ORDER BY order_id DESC
            LIMIT 100;
            """
        ) |> DataFrame

        items_df = DBInterface.execute(
            db,
            """
            SELECT oi.order_id, oi.item_id, m.name, oi.quantity, oi.unit_price
            FROM order_items oi
            JOIN menu_items m ON m.item_id = oi.item_id;
            """
        ) |> DataFrame

        items_by_order = Dict{Int, Vector{Dict{Symbol, Any}}}()
        for row in eachrow(items_df)
            oid = Int(row.order_id)
            list = get!(items_by_order, oid, Dict{Symbol, Any}[])
            push!(list, Dict(
                :item_id => row.item_id,
                :name => row.name,
                :quantity => row.quantity,
                :unit_price => row.unit_price
            ))
        end

        result = Dict{Symbol, Any}[]
        for row in eachrow(orders_df)
            oid = Int(row.order_id)
            push!(result, Dict(
                :order_id => oid,
                :table_label => row.table_label,
                :server_state => row.server_state,
                :total_amount => row.total_amount,
                :created_at => row.created_at,
                :updated_at => row.updated_at,
                :items => get(items_by_order, oid, Dict{Symbol, Any}[])
            ))
        end
        return result
    end
end

function create_order_tx(;
    table_label::String,
    items::Vector,
    t_client::Float64,
    terminal_type::String = "POS",
    s_client::String = "QUEUED"
)
    isempty(strip(table_label)) && error("table_label cannot be empty.")
        isempty(items) && error("Order must contain at least one item.")
        for item in items
            Int(item[:quantity]) > 0 || error("Item quantity must be > 0.")
        end

    return with_db() do db
        DBInterface.execute(db, "BEGIN IMMEDIATE;")
        try
            now_ms = now_epoch_ms()
            total_amount = 0.0
            resolved_items = Tuple{Int, Int, Float64}[]

            for item in items
                item_id = Int(item[:item_id])
                qty = Int(item[:quantity])
                res = DBInterface.execute(
                    db,
                    "SELECT price FROM menu_items WHERE item_id = ? AND is_active = 1;",
                    (item_id,)
                ) |> DataFrame

                isempty(res) && error("Menu item $item_id not found or inactive.")
                unit_price = Float64(res.price[1])
                total_amount += unit_price * qty
                push!(resolved_items, (item_id, qty, unit_price))
            end

            DBInterface.execute(
                db,
                """
                INSERT INTO orders (table_label, server_state, total_amount, created_at, updated_at)
                VALUES (?, 'QUEUED', ?, ?, ?);
                """,
                (table_label, total_amount, now_ms, now_ms)
            )
            order_id = Int(SQLite.last_insert_rowid(db))

            for (item_id, qty, unit_price) in resolved_items
                DBInterface.execute(
                    db,
                    """
                    INSERT INTO order_items (order_id, item_id, quantity, unit_price)
                    VALUES (?, ?, ?, ?);
                    """,
                    (order_id, item_id, qty, unit_price)
                )
            end

            DBInterface.execute(
                db,
                """
                INSERT INTO order_state_history (order_id, prev_state, new_state, changed_by, changed_at)
                VALUES (?, NULL, 'QUEUED', ?, ?);
                """,
                (order_id, terminal_type, now_ms)
            )

            DBInterface.execute(db, "COMMIT;")

            # Server completion timestamp (immediately after DB commit)
            t_server = now_epoch_ms()
            latency_ms = max(0.0, t_server - t_client)
            s_server = "QUEUED"
            sdi_d = s_client == s_server ? 0 : 1

            DBInterface.execute(
                db,
                """
                INSERT INTO transaction_logs
                    (order_id, terminal_type, action_type, t_client, t_server, latency_ms, s_client, s_server, sdi_d)
                VALUES (?, ?, 'CREATE_ORDER', ?, ?, ?, ?, ?, ?);
                """,
                (order_id, terminal_type, t_client, t_server, latency_ms, s_client, s_server, sdi_d)
            )
            tx_id = Int(SQLite.last_insert_rowid(db))

            return Dict(
                :order_id => order_id,
                :server_state => s_server,
                :total_amount => total_amount,
                :tx_id => tx_id,
                :t_client => t_client,
                :t_server => t_server,
                :latency_ms => latency_ms,
                :sdi_d => sdi_d
            )
        catch e
            try DBInterface.execute(db, "ROLLBACK;") catch end
            rethrow(e)
        end
    end
end

function update_order_state_tx(;
    order_id::Int,
    new_state::String,
    s_client_prev::String,
    t_client::Float64,
    terminal_type::String = "KDS"
)
    new_state in VALID_STATES || error("Invalid order state: $new_state")
    
    return with_db() do db
        DBInterface.execute(db, "BEGIN IMMEDIATE;")
        try
            cur_df = DBInterface.execute(
                db,
                "SELECT server_state FROM orders WHERE order_id = ?;",
                (order_id,)
            ) |> DataFrame

            isempty(cur_df) && error("Order $order_id not found.")
            s_server_prev = String(cur_df.server_state[1])

            if s_server_prev in TERMINAL_STATES
                error("Order $order_id is already in terminal state '$s_server_prev'.")
            end

            # Check if client's perceived state disagreed with DB before update
            sdi_d = s_client_prev == s_server_prev ? 0 : 1

            now_ms = now_epoch_ms()
            DBInterface.execute(
                db,
                "UPDATE orders SET server_state = ?, updated_at = ? WHERE order_id = ?;",
                (new_state, now_ms, order_id)
            )

            DBInterface.execute(
                db,
                """
                INSERT INTO order_state_history (order_id, prev_state, new_state, changed_by, changed_at)
                VALUES (?, ?, ?, ?, ?);
                """,
                (order_id, s_server_prev, new_state, terminal_type, now_ms)
            )

            DBInterface.execute(db, "COMMIT;")

            t_server = now_epoch_ms()
            latency_ms = max(0.0, t_server - t_client)

            DBInterface.execute(
                db,
                """
                INSERT INTO transaction_logs
                    (order_id, terminal_type, action_type, t_client, t_server, latency_ms, s_client, s_server, sdi_d)
                VALUES (?, ?, 'UPDATE_STATE', ?, ?, ?, ?, ?, ?);
                """,
                (order_id, terminal_type, t_client, t_server, latency_ms, s_client_prev, s_server_prev, sdi_d)
            )
            tx_id = Int(SQLite.last_insert_rowid(db))

            return Dict(
                :order_id => order_id,
                :prev_server_state => s_server_prev,
                :new_server_state => new_state,
                :s_client_prev => s_client_prev,
                :sdi_d => sdi_d,
                :tx_id => tx_id,
                :latency_ms => latency_ms
            )
        catch e
            try DBInterface.execute(db, "ROLLBACK;") catch end
            rethrow(e)
        end
    end
end

function sync_check_tx(;
    client_states::Vector,
    t_client::Float64,
    terminal_type::String = "POS"
)
    return with_db() do db
        orders_df = DBInterface.execute(
            db,
            "SELECT order_id, server_state FROM orders;"
        ) |> DataFrame

        server_map = Dict(Int(r.order_id) => String(r.server_state) for r in eachrow(orders_df))
        t_server = now_epoch_ms()
        latency_ms = max(0.0, t_server - t_client)

        logged = Dict{Symbol, Any}[]
        for entry in client_states
            oid = Int(entry[:order_id])
            s_client = String(entry[:s_client])
            s_server = get(server_map, oid, "MISSING")
            sdi_d = s_client == s_server ? 0 : 1

            DBInterface.execute(
                db,
                """
                INSERT INTO transaction_logs
                    (order_id, terminal_type, action_type, t_client, t_server, latency_ms, s_client, s_server, sdi_d)
                VALUES (?, ?, 'SYNC_CHECK', ?, ?, ?, ?, ?, ?);
                """,
                (oid, terminal_type, t_client, t_server, latency_ms, s_client, s_server, sdi_d)
            )
            push!(logged, Dict(
                :order_id => oid,
                :s_client => s_client,
                :s_server => s_server,
                :sdi_d => sdi_d
            ))
        end

        return Dict(
            :checked_count => length(logged),
            :desync_count => count(x -> x[:sdi_d] == 1, logged),
            :latency_ms => latency_ms,
            :details => logged
        )
    end
end

function get_recent_logs(limit::Int = 50)
    return with_db() do db
        df = DBInterface.execute(
            db,
            """
            SELECT tx_id, order_id, terminal_type, action_type,
                   t_client, t_server, latency_ms, s_client, s_server, sdi_d
            FROM transaction_logs
            ORDER BY tx_id DESC
            LIMIT ?;
            """,
            (limit,)
        ) |> DataFrame
        return [Dict(pairs(row)) for row in eachrow(df)]
    end
end

end # module