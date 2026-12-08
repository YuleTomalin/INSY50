"""
    GAIA main file: the single entry point for the Julia side.

    CSV syntax:
        ID,TransTotAmt,ClientTransTime,ServerTransTime,Date,Step,ClientDone,ServerDone

    Usage:
        julia --project=. main.jl <file.csv> [firstStep lastStep]   # analyse one file
        julia --project=. main.jl serve                             # start the HTTP API (http/server.jl)

    From Julia:
        include("main.jl")
        run_analysis("transactions.csv"; from="2026-12-08 14:00", to="2026-12-08 15:00")

    Pipeline: CSV -> latency (T_S - T_C) -> Kalman filter -> standardized innovation (SI)
              CSV -> client/server state -> State Divergence Indicator (SDI)
              (SI, SDI) -> per-transaction class (normal / latency / desync / latency-associated desync)
              -> dashboard charts against date and time.
"""

# Headless plotting (servers / Docker have no display)
get!(ENV, "GKSwstype", "100")

include("fh.jl")
include("kalmf.jl")
include("dsync.jl")
include("pl.jl")

using .fhMod, .kfMod, .desMod, .plMod
using CSV, DataFrames, Dates

# "2026-12-08 14:30", "2026-12-08T14:30", "2026-12-08" ... -> DateTime (nothing / "" -> nothing)
function _parse_dt(x)
    x === nothing && return nothing
    x isa DateTime && return x
    str = replace(strip(String(x)), ' ' => 'T')
    isempty(str) && return nothing
    for f in (dateformat"yyyy-mm-ddTHH:MM:SS.s", dateformat"yyyy-mm-ddTHH:MM:SS",
              dateformat"yyyy-mm-ddTHH:MM", dateformat"yyyy-mm-dd")
        try
            return DateTime(str, f)
        catch
        end
    end
    error("Unrecognised date/time '$x' (use e.g. 2026-12-08 14:30)")
end

_pct(sorted, p) = sorted[clamp(ceil(Int, p * length(sorted)), 1, length(sorted))]

"""
    run_analysis(csv; lower, upper, from, to, threshold, Q, R, plots, outdir) -> Dict

`csv` is a full path or a file name inside the data directory (GAIA_DATA_DIR).
The filter always runs over the WHOLE file (so it is warmed up); `lower`/`upper` (Step numbers) and
`from`/`to` (date and time) only choose which transactions are counted and charted. All are optional.
Charts are written to <outdir>/plots/<run_id>/ as PNG and PDF.
"""
function run_analysis(csv::AbstractString; lower=nothing, upper=nothing, from=nothing, to=nothing,
                      threshold::Real=THRESHOLD, Q::Real=0.1, R::Real=0.5,
                      plots::Bool=true, outdir::AbstractString=OUT_DIR)
    path = isabspath(csv) ? csv : joinpath(DATA_DIR, csv)
    isfile(path) || error("CSV not found: $(basename(path))")

    df = getCSV(path)
    size(df, 2) >= 8 || error("Expected 8 columns (ID,TransTotAmt,ClientTransTime,ServerTransTime,Date,Step,ClientDone,ServerDone), found $(size(df, 2)).")
    nrow(df) >= 2 || error("The file needs at least 2 transactions.")

    # time order: the filter must see transactions chronologically
    dt = getDateTimes(df)
    if !issorted(dt)
        df = df[sortperm(dt), :]
        dt = getDateTimes(df)
    end

    steps = Int.(getSteps(df))
    lat   = getLatency(df)                                    # seconds
    est, si = run_kalman(lat; Q=Q, R=R)                       # Kalman estimate + standardized innovation
    sdiv  = sdi(getClientState(df), getServerState(df))       # state divergence
    conds, _ = classify_all(si, sdiv; threshold=threshold)

    # which transactions to report / chart
    lo = lower === nothing ? minimum(steps) : Int(lower)
    hi = upper === nothing ? maximum(steps) : Int(upper)
    t0, t1 = _parse_dt(from), _parse_dt(to)
    mask = (steps .>= lo) .& (steps .<= hi)
    t0 === nothing || (mask .&= dt .>= t0)
    t1 === nothing || (mask .&= dt .<= t1)
    any(mask) || error("No transactions match the selected range.")

    counts  = count_classes(conds[mask])
    verdict = counts[LATENCY_ASSOCIATED_DESYNC] > 0 ? "latency_associated_desync" :
              counts[STATE_DESYNC]              > 0 ? "desync" :
              counts[LATENCY_ANOMALY]           > 0 ? "latency" : "normal"

    lat_ms = sort(lat[mask] .* 1000)
    stats = Dict("mean" => sum(lat_ms) / length(lat_ms), "median" => _pct(lat_ms, 0.5),
                 "p95" => _pct(lat_ms, 0.95), "min" => first(lat_ms), "max" => last(lat_ms))

    run_id = "$(first(splitext(basename(path))))_$(Dates.format(now(UTC), "yyyymmdd-HHMMSS"))"
    files = Dict{String,String}()
    if plots
        dir = joinpath(outdir, "plots", run_id)
        mkpath(dir)
        span = "$(Dates.format(minimum(dt[mask]), "yyyy-mm-dd HH:MM:SS")) to $(Dates.format(maximum(dt[mask]), "yyyy-mm-dd HH:MM:SS"))"
        ttl = "GAIA analysis of $(basename(path)): $(count(mask)) of $(length(dt)) transactions, $span"
        dash = plot_dashboard(dt[mask], lat[mask], est[mask], si[mask], sdiv[mask], conds[mask];
                              threshold=threshold, title=ttl)
        savefig(dash, joinpath(dir, "dashboard.png"))
        savefig(dash, joinpath(dir, "dashboard.pdf"))
        savefig(plot_class_counts(counts; title="Transactions per class"), joinpath(dir, "classes.png"))
        files["dashboard_png"] = "dashboard.png"
        files["dashboard_pdf"] = "dashboard.pdf"
        files["classes_png"]   = "classes.png"
    end

    return Dict{String,Any}(
        "file" => basename(path), "run_id" => run_id,
        "n_total" => length(dt), "n_selected" => count(mask),
        "first_step" => minimum(steps[mask]), "last_step" => maximum(steps[mask]),
        "from" => string(minimum(dt[mask])), "to" => string(maximum(dt[mask])),
        "threshold" => threshold, "verdict" => verdict,
        "counts" => Dict(string(c) => v for (c, v) in counts),
        "latency_ms" => stats, "plots" => files)
end

# Runs one small analysis so the first real request is not slow (Plots compiles on first use).
function warm_up()
    mktempdir() do d
        n = 60
        base = Time(12, 0, 0)
        df = DataFrame(
            ID = 1:n, TransTotAmt = fill(100.0, n),
            ClientTransTime = [base + Millisecond(1000i) for i in 1:n],
            ServerTransTime = [base + Millisecond(1000i + 120 + 10 * (i % 7) + (i == 30 ? 900 : 0)) for i in 1:n],
            Date = fill(Date(2026, 1, 1), n), Step = 1:n,
            ClientDone = [i != 30 for i in 1:n], ServerDone = fill(true, n))
        CSV.write(joinpath(d, "warmup.csv"), df)
        run_analysis(joinpath(d, "warmup.csv"); outdir=d)
    end
end

if abspath(PROGRAM_FILE) == @__FILE__
    if isempty(ARGS)
        println("usage: julia main.jl <file.csv> [firstStep lastStep]   |   julia main.jl serve")
    elseif ARGS[1] == "serve"
        include(joinpath(@__DIR__, "http", "server.jl"))
        Base.invokelatest(servMod.start_server)
    else
        lo = length(ARGS) >= 3 ? parse(Int, ARGS[2]) : nothing
        hi = length(ARGS) >= 3 ? parse(Int, ARGS[3]) : nothing
        println(run_analysis(ARGS[1]; lower=lo, upper=hi))
    end
end
