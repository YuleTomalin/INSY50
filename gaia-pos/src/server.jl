using Oxygen
using HTTP
using JSON3

include("db.jl")
using .GaiaDB

include("log_pipeline.jl")
using .GaiaLogPipeline

include("kalman_engine.jl")
using .GaiaKalman

include("plotting.jl")
using .GaiaPlotting

include("auth.jl")
using .GaiaAuth

const PUBLIC_DIR = normpath(joinpath(@__DIR__, "..", "public"))

GaiaAuth.init_auth!()

function json_response(data, status::Int = 200)
    return HTTP.Response(
        status,
        ["Content-Type" => "application/json; charset=utf-8"],
        JSON3.write(data)
    )
end

function static_response(filename::String, content_type::String)
    path = joinpath(PUBLIC_DIR, filename)
    if !isfile(path)
        return HTTP.Response(404, ["Content-Type" => "text/plain"], "Not Found")
    end
    return HTTP.Response(200, ["Content-Type" => content_type], read(path, String))
end

function require_admin(req::HTTP.Request)
    user = GaiaAuth.get_authenticated_user(req)
    if isnothing(user)
        return json_response(Dict(:error => "Admin authentication required."), 401)
    end
    return nothing
end

# ---- Static Frontend Routes ----
@get "/" function(req::HTTP.Request)
    return static_response("index.html", "text/html; charset=utf-8")
end

@get "/styles.css" function(req::HTTP.Request)
    return static_response("styles.css", "text/css; charset=utf-8")
end

@get "/app.js" function(req::HTTP.Request)
    return static_response("app.js", "application/javascript; charset=utf-8")
end

@get "/favicon.ico" function(req::HTTP.Request)
    path = joinpath(PUBLIC_DIR, "favicon.ico")
    isfile(path) || return HTTP.Response(204)
    return HTTP.Response(200, ["Content-Type" => "image/x-icon"], read(path))
end

# ---- Admin Auth Routes ----
@get "/api/auth/status" function(req::HTTP.Request)
    user = GaiaAuth.get_authenticated_user(req)
    return json_response(Dict(:authenticated => !isnothing(user), :username => user), 200)
end

@post "/api/auth/login" function(req::HTTP.Request)
    try
        body = JSON3.read(String(req.body))
        username = String(get(body, :username, ""))
        password = String(get(body, :password, ""))

        if !GaiaAuth.verify_credentials(username, password)
            return json_response(Dict(:error => "Invalid username or password."), 401)
        end

        token = GaiaAuth.create_session(username)
        cookie = "$(GaiaAuth.COOKIE_NAME)=$(token); HttpOnly; SameSite=Strict; Path=/; Max-Age=28800"
        return HTTP.Response(
            200,
            ["Content-Type" => "application/json; charset=utf-8", "Set-Cookie" => cookie],
            JSON3.write(Dict(:authenticated => true, :username => username))
        )
    catch e
        return json_response(Dict(:error => sprint(showerror, e)), 400)
    end
end

@post "/api/auth/logout" function(req::HTTP.Request)
    GaiaAuth.destroy_session!(req)
    clear_cookie = "$(GaiaAuth.COOKIE_NAME)=; HttpOnly; SameSite=Strict; Path=/; Max-Age=0"
    return HTTP.Response(
        200,
        ["Content-Type" => "application/json; charset=utf-8", "Set-Cookie" => clear_cookie],
        JSON3.write(Dict(:authenticated => false))
    )
end

# ---- Public POS & KDS API Routes (Zero Auth Latency) ----
@get "/api/menu" function(req::HTTP.Request)
    return json_response(GaiaDB.get_active_menu())
end

@get "/api/orders" function(req::HTTP.Request)
    return json_response(GaiaDB.get_orders_with_items())
end

@post "/api/orders" function(req::HTTP.Request)
    try
        body = JSON3.read(String(req.body))
        result = GaiaDB.create_order_tx(
            table_label = String(get(body, :table_label, "Counter-1")),
            items = collect(body[:items]),
            t_client = Float64(body[:t_client]),
            terminal_type = String(get(body, :terminal_type, "POS")),
            s_client = String(get(body, :s_client, "QUEUED"))
        )
        return json_response(result, 201)
    catch e
        return json_response(Dict(:error => sprint(showerror, e)), 400)
    end
end

@post "/api/orders/{id}/state" function(req::HTTP.Request, id::String)
    try
        order_id = parse(Int, id)
        body = JSON3.read(String(req.body))
        result = GaiaDB.update_order_state_tx(
            order_id = order_id,
            new_state = String(body[:new_state]),
            s_client_prev = String(body[:s_client]),
            t_client = Float64(body[:t_client]),
            terminal_type = String(get(body, :terminal_type, "KDS"))
        )
        return json_response(result, 200)
    catch e
        return json_response(Dict(:error => sprint(showerror, e)), 400)
    end
end

@post "/api/sync-check" function(req::HTTP.Request)
    try
        body = JSON3.read(String(req.body))
        result = GaiaDB.sync_check_tx(
            client_states = collect(body[:client_states]),
            t_client = Float64(body[:t_client]),
            terminal_type = String(get(body, :terminal_type, "POS"))
        )
        return json_response(result, 200)
    catch e
        return json_response(Dict(:error => sprint(showerror, e)), 400)
    end
end

# ---- Protected Admin Telemetry, Kalman Filter & Plot Routes ----
@get "/api/logs" function(req::HTTP.Request)
    auth_err = require_admin(req); !isnothing(auth_err) && return auth_err
    return json_response(GaiaDB.get_recent_logs(60))
end

@post "/api/logs/export" function(req::HTTP.Request)
    auth_err = require_admin(req); !isnothing(auth_err) && return auth_err
    try
        res = GaiaLogPipeline.export_structured_logs(snapshot=true)
        return json_response(res, 200)
    catch e
        return json_response(Dict(:error => sprint(showerror, e)), 500)
    end
end

@get "/api/logs/download/csv" function(req::HTTP.Request)
    auth_err = require_admin(req); !isnothing(auth_err) && return auth_err
    res = GaiaLogPipeline.export_structured_logs(snapshot=false)
    csv_content = read(res[:latest_csv_path], String)
    return HTTP.Response(
        200,
        [
            "Content-Type" => "text/csv; charset=utf-8",
            "Content-Disposition" => "attachment; filename=\"gaia_transactions_latest.csv\""
        ],
        csv_content
    )
end

@post "/api/kf/run" function(req::HTTP.Request)
    auth_err = require_admin(req); !isnothing(auth_err) && return auth_err
    try
        body = isempty(req.body) ? Dict() : JSON3.read(String(req.body))
        tau = Float64(get(body, :threshold_tau, 3.0))
        label = String(get(body, :run_label, "Web Dashboard KF Audit"))

        q_var  = haskey(body, :q_var)  && !isnothing(body[:q_var])  ? Float64(body[:q_var])  : nothing
        r_var  = haskey(body, :r_var)  && !isnothing(body[:r_var])  ? Float64(body[:r_var])  : nothing
        x_init = haskey(body, :x_init) && !isnothing(body[:x_init]) ? Float64(body[:x_init]) : nothing
        p_init = haskey(body, :p_init) && !isnothing(body[:p_init]) ? Float64(body[:p_init]) : nothing

        summary = GaiaKalman.run_and_save_diagnostics(
            run_label = label,
            q_var = q_var,
            r_var = r_var,
            x_init = x_init,
            p_init = p_init,
            threshold_tau = tau
        )
        return json_response(summary, 200)
    catch e
        return json_response(Dict(:error => sprint(showerror, e)), 400)
    end
end

@get "/api/kf/latest" function(req::HTTP.Request)
    auth_err = require_admin(req); !isnothing(auth_err) && return auth_err
    return json_response(GaiaKalman.get_run_diagnostics(), 200)
end

@get "/api/kf/runs" function(req::HTTP.Request)
    auth_err = require_admin(req); !isnothing(auth_err) && return auth_err
    return json_response(GaiaKalman.list_runs(25), 200)
end

@get "/api/kf/runs/{id}" function(req::HTTP.Request, id::String)
    auth_err = require_admin(req); !isnothing(auth_err) && return auth_err
    try
        run_id = parse(Int, id)
        return json_response(GaiaKalman.get_run_diagnostics(run_id), 200)
    catch e
        return json_response(Dict(:error => sprint(showerror, e)), 404)
    end
end

@get "/api/kf/plots/{id}/{chart}" function(req::HTTP.Request, id::String, chart::String)
    auth_err = require_admin(req); !isnothing(auth_err) && return auth_err
    try
        run_id = parse(Int, id)
        allowed = Dict(
            "latency.svg"    => "image/svg+xml; charset=utf-8",
            "innovation.svg" => "image/svg+xml; charset=utf-8",
            "sdi.svg"        => "image/svg+xml; charset=utf-8",
            "combined.png"   => "image/png"
        )
        haskey(allowed, chart) || return HTTP.Response(404, ["Content-Type" => "text/plain"], "Unknown chart")

        files = GaiaPlotting.generate_run_plots(run_id)
        bytes = read(files[chart])
        return HTTP.Response(200, ["Content-Type" => allowed[chart]], bytes)
    catch e
        return json_response(Dict(:error => sprint(showerror, e)), 400)
    end
end

# ---- Background Log Extractor ----
@async begin
    last_tx_seen = -1
    while true
        try
            df = GaiaLogPipeline.extract_transactions_df()
            max_tx = isempty(df) ? 0 : maximum(df.tx_id)
            if max_tx != last_tx_seen
                GaiaLogPipeline.export_structured_logs(snapshot=false)
                last_tx_seen = max_tx
            end
        catch e
            @warn "Background log extraction warning" exception=e
        end
        sleep(10)
    end
end

println("Starting GAIA Local POS Server on http://127.0.0.1:8080 ...")
serve(host="127.0.0.1", port=8080, async=false)