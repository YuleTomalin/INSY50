"""
    Written by: yuto
    Description: Julia HTTP API (Oxygen.jl) so the C# site can request an analysis.
                 Loaded by main.jl (`julia main.jl serve`), which defines `run_analysis`.
"""
module servMod

using Oxygen, HTTP, JSON3

const DATA_DIR = Main.DATA_DIR

_json(status::Int, obj) = HTTP.Response(status, ["Content-Type" => "application/json"], JSON3.write(obj))

@get "/health" function()
    return Dict("status" => "healthy", "service" => "GAIA Julia API")
end

# POST /analyze   body: {"file":"transactions_4000_states.csv","lower":1,"upper":500}
@post "/analyze" function(req::HTTP.Request)
    try
        body  = JSON3.read(String(req.body))
        fname = get(body, :file, nothing)
        fname === nothing && return _json(400, Dict("error" => "missing 'file'"))
        fname = String(fname)
        # only plain file names inside res/data (no paths, no traversal)
        (basename(fname) == fname && endswith(lowercase(fname), ".csv")) ||
            return _json(400, Dict("error" => "invalid file name"))
        lower = Int(get(body, :lower, 1))
        upper = get(body, :upper, nothing)
        upper = upper === nothing ? nothing : Int(upper)
        result = Base.invokelatest(Main.run_analysis, fname; lower=lower, upper=upper)
        return _json(200, result)
    catch e
        @error "analysis failed" exception=(e, catch_backtrace())
        return _json(500, Dict("error" => sprint(showerror, e)))
    end
end

function start_server()
    println("Starting GAIA Julia API on 127.0.0.1:5050 ...")
    serve(host="127.0.0.1", port=5050)   # loopback only: reachable by the C# app in the same container, not the internet
end

end
