module GaiaAuth

using SQLite
using DBInterface
using DataFrames
using HTTP
using SHA
using Random

const DB_PATH = normpath(joinpath(@__DIR__, "..", "db", "gaia.db"))
const COOKIE_NAME = "gaia_admin_session"
const SESSION_TTL_SEC = 8 * 3600.0  # 8 hours

const SESSIONS = Dict{String, NamedTuple{(:username, :expires_at), Tuple{String, Float64}}}()
const SESSION_LOCK = ReentrantLock()

function hash_password(password::String, salt::String; rounds::Int = 10_000)
    digest = Vector{UInt8}(codeunits(salt * ":" * password))
    for _ in 1:rounds
        digest = sha256(digest)
    end
    return bytes2hex(digest)
end

function constant_time_equals(a::String, b::String)
    ca = codeunits(a)
    cb = codeunits(b)
    length(ca) == length(cb) || return false
    diff = UInt8(0)
    for i in eachindex(ca)
        diff |= ca[i] ⊻ cb[i]
    end
    return diff == 0x00
end

function init_auth!()
    db = SQLite.DB(DB_PATH)
    try
        DBInterface.execute(db, "PRAGMA busy_timeout = 3000;")
        DBInterface.execute(
            db,
            """
            CREATE TABLE IF NOT EXISTS admin_users (
                user_id       INTEGER PRIMARY KEY AUTOINCREMENT,
                username      TEXT NOT NULL UNIQUE,
                password_salt TEXT NOT NULL,
                password_hash TEXT NOT NULL,
                created_at    REAL NOT NULL
            );
            """
        )

        existing = DBInterface.execute(db, "SELECT COUNT(*) AS cnt FROM admin_users;") |> DataFrame
        if existing.cnt[1] == 0
            default_user = get(ENV, "GAIA_ADMIN_USER", "admin")
            default_pass = get(ENV, "GAIA_ADMIN_PASS", "gaia2026")
            salt = bytes2hex(rand(RandomDevice(), UInt8, 16))
            pw_hash = hash_password(default_pass, salt)

            DBInterface.execute(
                db,
                "INSERT INTO admin_users (username, password_salt, password_hash, created_at) VALUES (?, ?, ?, ?);",
                (default_user, salt, pw_hash, time() * 1000.0)
            )
            println("Initialized default admin user: '$default_user'")
        end
    finally
        SQLite.close(db)
    end
end

function verify_credentials(username::String, password::String)
    db = SQLite.DB(DB_PATH)
    try
        DBInterface.execute(db, "PRAGMA busy_timeout = 3000;")
        df = DBInterface.execute(
            db,
            "SELECT password_salt, password_hash FROM admin_users WHERE username = ?;",
            (username,)
        ) |> DataFrame

        isempty(df) && return false
        salt = String(df.password_salt[1])
        expected_hash = String(df.password_hash[1])
        candidate_hash = hash_password(password, salt)
        return constant_time_equals(candidate_hash, expected_hash)
    finally
        SQLite.close(db)
    end
end

function create_session(username::String)
    token = bytes2hex(rand(RandomDevice(), UInt8, 32))
    expires_at = time() + SESSION_TTL_SEC
    lock(SESSION_LOCK) do
        SESSIONS[token] = (username = username, expires_at = expires_at)
    end
    return token
end

function extract_cookie(req::HTTP.Request, name::String)
    cookie_hdr = HTTP.header(req, "Cookie", "")
    isempty(cookie_hdr) && return nothing
    for part in split(cookie_hdr, ';')
        kv = split(strip(part), '='; limit=2)
        if length(kv) == 2 && kv[1] == name
            return String(kv[2])
        end
    end
    return nothing
end

function get_authenticated_user(req::HTTP.Request)
    token = extract_cookie(req, COOKIE_NAME)
    isnothing(token) && return nothing

    now_sec = time()
    return lock(SESSION_LOCK) do
        sess = get(SESSIONS, token, nothing)
        isnothing(sess) && return nothing
        if now_sec > sess.expires_at
            delete!(SESSIONS, token)
            return nothing
        end
        return sess.username
    end
end

function destroy_session!(req::HTTP.Request)
    token = extract_cookie(req, COOKIE_NAME)
    isnothing(token) && return
    lock(SESSION_LOCK) do
        delete!(SESSIONS, token)
    end
end

end # module