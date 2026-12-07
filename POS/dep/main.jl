"""
    GAIA main file: the single entry point for the Julia side.

    CSV syntax:
        ID,TransTotAmt,ClientTransTime,ServerTransTime,Date,Step,ClientDone,ServerDone

    Usage:
        julia --project=. main.jl <file.csv> [lower upper]   # analyse one file (plots to ../res/)
        julia --project=. main.jl serve                      # start the HTTP API (see http/server.jl)

    From Julia:
        include("main.jl"); result = run_analysis("transactions_4000_states.csv")

    Pipeline: CSV -> latency (T_s - T_c) -> Kalman filter -> standardized innovation (SI)
              CSV -> client/server state -> State Divergence Indicator (SDI)
              (SI, SDI) -> per-transaction class: NORMAL / LATENCY_ANOMALY / STATE_DESYNC /
                           LATENCY_ASSOCIATED_DESYNC
    Dependencies are managed by Project.toml (run `Pkg.instantiate()` once); nothing is installed at runtime.
"""

# Headless plotting (servers / Docker have no display)
get!(ENV, "GKSwstype", "100")

include("fh.jl")
include("kalmf.jl")
include("dsync.jl")
include("pl.jl")

using .fhMod, .kfMod, .desMod, .plMod

"""
    run_analysis(csv; lower=1, upper=nothing, threshold=THRESHOLD, Q=0.1, R=0.5,
                 plots=true, outdir=OUT_DIR) -> Dict

`csv` is a full path or a file name inside res/data. Returns a Dict ready to be serialised to JSON:
n, range, threshold, counts (per class), verdict, plot paths.
"""
function run_analysis(csv::AbstractString; lower::Int=1, upper::Union{Int,Nothing}=nothing,
                      threshold::Real=THRESHOLD, Q::Real=0.1, R::Real=0.5,
                      plots::Bool=true, outdir::AbstractString=OUT_DIR)
    path = isabspath(csv) ? csv : joinpath(DATA_DIR, csv)
    isfile(path) || error("CSV not found: $path")

    df    = getCSV(path)
    steps = getSteps(df)
    _, si = kalmf(df; Q=Q, R=R)                                   # standardized innovation
    sdiv  = sdi(getClientState(df), getServerState(df))           # state divergence
    n     = length(steps)
    hi    = something(upper, n)
    _, counts = classify_all(si, sdiv; threshold=threshold)

    verdict = counts[LATENCY_ASSOCIATED_DESYNC] > 0 ? "latency_associated_desync" :
              counts[STATE_DESYNC]              > 0 ? "desync" :
              counts[LATENCY_ANOMALY]           > 0 ? "latency" : "normal"

    files = Dict{String,String}()
    if plots
        mkpath(outdir)
        f1 = joinpath(outdir, "dataplot.pdf")
        f2 = joinpath(outdir, "sdiplot.pdf")
        plotStdInnov(steps, si, sdiv, "Transaction Steps", true, f1, lower, hi; threshold=Float64(threshold))
        cif(steps, si, sdiv, true, f2, lower, hi; threshold=Float64(threshold))
        files["dataplot"] = f1
        files["sdiplot"]  = f2
    end

    return Dict{String,Any}(
        "file" => basename(path), "n" => n, "lower" => lower, "upper" => hi,
        "threshold" => threshold, "verdict" => verdict,
        "counts" => Dict(string(c) => v for (c, v) in counts),
        "plots" => files,
    )
end

if abspath(PROGRAM_FILE) == @__FILE__
    if isempty(ARGS)
        println("usage: julia main.jl <file.csv> [lower upper]   |   julia main.jl serve")
    elseif ARGS[1] == "serve"
        include(joinpath(@__DIR__, "http", "server.jl"))
        Base.invokelatest(servMod.start_server)
    else
        lo = length(ARGS) >= 3 ? parse(Int, ARGS[2]) : 1
        hi = length(ARGS) >= 3 ? parse(Int, ARGS[3]) : nothing
        res = run_analysis(ARGS[1]; lower=lo, upper=hi)
        println(res)
    end
end
