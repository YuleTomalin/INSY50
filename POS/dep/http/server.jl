"""
    Written by: yuto
    Description: Julia HTTP API (Oxygen.jl) so the C# site can request an analysis.
                 Loaded by main.jl (`julia main.jl serve`), which defines `run_analysis` and `warm_up`.
"""
module servMod

using Oxygen, HTTP, JSON3

_json(status::Int, obj) = HTTP.Response(status, ["Content-Type" => "application/json"], JSON3.write(obj))

_opt(body, key) = (v = get(body, key, nothing); v === nothing || (v isa AbstractString && isempty(strip(v))) ? nothing : v)

@get "/health" function()
    return Dict("status" => "healthy", "service" => "GAIA Julia API")
end

# POST /analyze
#   {"file":"transactions.csv", "lower":1, "upper":500, "from":"2026-12-08 14:00", "to":"2026-12-08 15:00", "threshold":3.97}
#   Everything except "file" is optional.
@post "/analyze" function(req::HTTP.Request)
    try
        body = JSON3.read(String(req.body))
        fname = _opt(body, :file)
        fname === nothing && return _json(400, Dict("error" => "missing 'file'"))
        fname = String(fname)
        # only plain .csv names inside the data directory (no paths, no traversal)
        (basename(fname) == fname && endswith(lowercase(fname), ".csv")) ||
            return _json(400, Dict("error" => "invalid file name"))
        isfile(joinpath(Main.DATA_DIR, fname)) ||
            return _json(404, Dict("error" => "file not found in the data directory: $fname"))

        lower = _opt(body, :lower);  upper = _opt(body, :upper)
        thr   = _opt(body, :threshold)
        result = Base.invokelatest(Main.run_analysis, fname;
            lower = lower === nothing ? nothing : Int(lower),
            upper = upper === nothing ? nothing : Int(upper),
            from  = _opt(body, :from), to = _opt(body, :to),
            threshold = thr === nothing ? Main.THRESHOLD : Float64(thr))
        return _json(200, result)
    catch e
        @error "analysis failed" exception=(e, catch_backtrace())
        msg = e isa ErrorException ? e.msg : sprint(showerror, e)
        return _json(400, Dict("error" => msg))
    end
end

function start_server()
    println("Warming up (first plot compiles; this may take a while) ...")
    try
        Base.invokelatest(Main.warm_up)
        println("Warm-up done.")
    catch e
        @warn "warm-up failed" exception=(e, catch_backtrace())
    end
    println("Starting GAIA Julia API on Local: 127.0.0.1:5050 ...")
    serve(host="127.0.0.1", port=5050)   # loopback only: reachable by the C# app in the same container, not the internet
end

end
