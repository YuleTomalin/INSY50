using SQLite
using DBInterface
using DataFrames

const DB_PATH = joinpath(@__DIR__, "gaia.db")
const SCHEMA_PATH = joinpath(@__DIR__, "schema.sql")

function split_sql_statements(sql_text::String)
    # Remove single-line SQL comments
    cleaned_lines = filter(line -> !startswith(strip(line), "--"), split(sql_text, '\n'))
    cleaned_sql = join(cleaned_lines, '\n')
    # Split by semicolon and drop empty statements
    raw_stmts = split(cleaned_sql, ';')
    return filter(!isempty, strip.(raw_stmts))
end

function init_database()
    println("Initializing GAIA SQLite database at: $DB_PATH")
    db = SQLite.DB(DB_PATH)

    # Enable WAL mode for realistic concurrent read + write behavior
    DBInterface.execute(db, "PRAGMA journal_mode = WAL;")
    DBInterface.execute(db, "PRAGMA busy_timeout = 3000;")

    schema_sql = read(SCHEMA_PATH, String)
    statements = split_sql_statements(schema_sql)

    for stmt in statements
        DBInterface.execute(db, stmt)
    end
    println("Schema applied successfully ($(length(statements)) statements executed).")

    # Seed initial menu items (idempotent via INSERT OR IGNORE)
    seed_menu = [
        ("Classic Burger",       "Main",     185.00),
        ("Crispy Chicken Meal",  "Main",     210.00),
        ("Spicy Ramen Bowl",     "Main",     245.00),
        ("Truffle Pasta",        "Main",     260.00),
        ("Loaded Fries",         "Side",     110.00),
        ("Garlic Bread",         "Side",      85.00),
        ("Iced Caramel Latte",   "Beverage", 130.00),
        ("House Lemonade",       "Beverage",  90.00)
    ]

    for (name, category, price) in seed_menu
        DBInterface.execute(
            db,
            "INSERT OR IGNORE INTO menu_items (name, category, price) VALUES (?, ?, ?);",
            (name, category, price)
        )
    end

    # Verify tables and seeded menu
    tables_df = DBInterface.execute(
        db,
        "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name;"
    ) |> DataFrame
    println("\nTables created:")
    println(tables_df)

    menu_df = DBInterface.execute(db, "SELECT * FROM menu_items;") |> DataFrame
    println("\nSeeded Menu Items:")
    println(menu_df)

    SQLite.close(db)
end

init_database()