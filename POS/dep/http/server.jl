"""
    Written by: yuto
    Description: OPTIONAL resident HTTP API (plain HTTP.jl). The site uses on-demand `main.jl run` by default;
                 use this (GAIA_JULIA_MODE=server) only on a host with enough RAM.
                 Loaded by main.jl (`julia main.jl serve`), which defines `run_analysis` and `warm_up`.
"""
module servMod

using HTTP, JSON3

_json(status::Int, obj) = HTTP.Response(status, ["Content-Type" => "application/json"], JSON3.write(obj))

# POST /analyze  (same JSON body as `main.jl run`; see handle_request in main.jl)
function analyze(req::HTTP.Request)
    body = try
        JSON3.read(String(req.body))
    catch
        return _json(400, Dict("error" => "invalid JSON"))
    end
    status, res = Base.invokelatest(Main.handle_request, body)
    return _json(status, res)
end

function handler(req::HTTP.Request)
    path = HTTP.URI(req.target).path
    if req.method == "GET" && path == "/health"
        return _json(200, Dict("status" => "healthy", "service" => "GAIA Julia API"))
    elseif req.method == "POST" && path == "/analyze"
        return analyze(req)
    end
    return _json(404, Dict("error" => "not found"))
end

function start_server()
    println("Starting GAIA Julia API on 127.0.0.1:5050 ...")
    # loopback only: reachable by the C# app in the same container, not from the internet
    server = HTTP.serve!(handler, "127.0.0.1", 5050)
    try                                   # compile the hot path after the port is open
        Base.invokelatest(Main.warm_up)
        println("Warm-up done.")
    catch e
        @warn "warm-up failed" exception=(e, catch_backtrace())
    end
    wait(server)
end

end
