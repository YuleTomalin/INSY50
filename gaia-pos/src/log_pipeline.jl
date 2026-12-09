module GaiaLogPipeline

using SQLite
using DBInterface
using DataFrames
using CSV
using JSON3
using Dates
using Statistics

const DB_PATH = normpath(joinpath(@__DIR__, "..", "db", "gaia.db"))
const LOGS_DIR = normpath(joinpath(@__DIR__, "..", "logs"))

function ms_to_iso_utc(ms::Real)
    dt = DateTime(1970, 1, 1) + Millisecond(round(Int64, ms))
    return Dates.format(dt, "yyyy-mm-ddTHH:MM:SS.sssZ")
end

"""
Reads raw transaction telemetry from SQLite, recalculates execution latency (z_t),
cumulative running mean (x_t), and SDI D(t), returning a clean DataFrame.
"""
function extract_transactions_df(; since_tx_id::Int = 0)
    db = SQLite.DB(DB_PATH)
    try
        DBInterface.execute(db, "PRAGMA busy_timeout = 3000;")
        raw_df = DBInterface.execute(
            db,
            """
            SELECT tx_id, order_id, terminal_type, action_type,
                   t_client, t_server, s_client, s_server
            FROM transaction_logs
            WHERE tx_id > ?
            ORDER BY t_server ASC, tx_id ASC;
            """,
            (since_tx_id,)
        ) |> DataFrame

        if isempty(raw_df)
            return DataFrame(
                tx_id = Int[],
                order_id = Union{Int, Missing}[],
                terminal_type = String[],
                action_type = String[],
                t_client_ms = Float64[],
                t_server_ms = Float64[],
                t_server_iso = String[],
                latency_ms = Float64[],
                running_mean_ms = Float64[],
                s_client = String[],
                s_server = String[],
                sdi_d = Int[]
            )
        end

        n = nrow(raw_df)
        t_server_iso = Vector{String}(undef, n)
        latency_ms = Vector{Float64}(undef, n)
        running_mean_ms = Vector{Float64}(undef, n)
        sdi_d = Vector{Int}(undef, n)

        cum_sum = 0.0
        for i in 1:n
            tc = Float64(raw_df.t_client[i])
            ts = Float64(raw_df.t_server[i])
            lt = max(0.0, ts - tc)

            cum_sum += lt
            latency_ms[i] = round(lt, digits=4)
            running_mean_ms[i] = round(cum_sum / i, digits=4)
            t_server_iso[i] = ms_to_iso_utc(ts)
            sdi_d[i] = String(raw_df.s_client[i]) == String(raw_df.s_server[i]) ? 0 : 1
        end

        return DataFrame(
            tx_id = Int.(raw_df.tx_id),
            order_id = raw_df.order_id,
            terminal_type = String.(raw_df.terminal_type),
            action_type = String.(raw_df.action_type),
            t_client_ms = Float64.(raw_df.t_client),
            t_server_ms = Float64.(raw_df.t_server),
            t_server_iso = t_server_iso,
            latency_ms = latency_ms,
            running_mean_ms = running_mean_ms,
            s_client = String.(raw_df.s_client),
            s_server = String.(raw_df.s_server),
            sdi_d = sdi_d
        )
    finally
        SQLite.close(db)
    end
end

function compute_summary(df::DataFrame)
    if isempty(df)
        return Dict(
            :total_transactions => 0,
            :mean_latency_ms => 0.0,
            :p95_latency_ms => 0.0,
            :max_latency_ms => 0.0,
            :desync_count => 0,
            :desync_rate_pct => 0.0,
            :latest_tx_id => 0
        )
    end

    lats = df.latency_ms
    desyncs = sum(df.sdi_d)
    n = nrow(df)

    return Dict(
        :total_transactions => n,
        :mean_latency_ms => round(mean(lats), digits=4),
        :p95_latency_ms => round(quantile(lats, 0.95), digits=4),
        :max_latency_ms => round(maximum(lats), digits=4),
        :desync_count => desyncs,
        :desync_rate_pct => round((desyncs / n) * 100.0, digits=2),
        :latest_tx_id => maximum(df.tx_id)
    )
end

"""
Exports extracted transactions to structured CSV and JSON files inside logs/.
Set snapshot=true to also save a timestamped archive copy.
"""
function export_structured_logs(; snapshot::Bool = false)
    mkpath(LOGS_DIR)
    df = extract_transactions_df()
    summary = compute_summary(df)

    latest_csv = joinpath(LOGS_DIR, "gaia_transactions_latest.csv")
    latest_json = joinpath(LOGS_DIR, "gaia_transactions_latest.json")

    CSV.write(latest_csv, df; missingstring="")

    records = [Dict(pairs(row)) for row in eachrow(df)]
    payload = Dict(
        :exported_at_utc => ms_to_iso_utc(time() * 1000.0),
        :summary => summary,
        :transactions => records
    )
    open(latest_json, "w") do io
        JSON3.pretty(io, payload)
    end

    exported_files = [latest_csv, latest_json]

    if snapshot
        stamp = Dates.format(now(UTC), "yyyymmdd_HHMMSS")
        snap_csv = joinpath(LOGS_DIR, "gaia_transactions_$(stamp).csv")
        snap_json = joinpath(LOGS_DIR, "gaia_transactions_$(stamp).json")
        cp(latest_csv, snap_csv; force=true)
        cp(latest_json, snap_json; force=true)
        append!(exported_files, [snap_csv, snap_json])
    end

    return Dict(
        :summary => summary,
        :files => basename.(exported_files),
        :latest_csv_path => latest_csv
    )
end

end # module