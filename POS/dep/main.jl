"""
    GAIA main file: the single entry point for the Julia side.

    CSV syntax:
        ID,TransTotAmt,ClientTransTime,ServerTransTime,Date,Step,ClientDone,ServerDone

    Usage:
        julia --project=. main.jl <file.csv> [firstStep lastStep]   # analyse one file, print the summary
        echo '{"file":"x.csv"}' | julia --project=. main.jl run     # JSON request on stdin, JSON answer on stdout
                                                                    #   (what the site uses by default: Julia starts per
                                                                    #   analysis and exits, so it holds no memory in between)
        julia --project=. main.jl serve                             # resident HTTP API (http/server.jl), needs more RAM

    Pipeline: CSV -> latency (T_s - T_c) -> Kalman filter -> standardized innovation (SI)
              CSV -> client/server state -> State Divergence Indicator (SDI)
              (SI, SDI) -> per-transaction class (normal / latency / desync / latency-associated desync)
              -> JSON (summary + chart series). The browser draws the charts.
"""

include("fh.jl")
include("kalmf.jl")
include("dsync.jl")
include("classify.jl")

using .fhMod, .kfMod, .desMod, .clsMod
using Dates, JSON3

const MAX_POINTS = 6000   # charts never receive more than ~this many points (flagged ones are always kept)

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
_r3(x) = round.(x; digits=3)

"""
    run_analysis(csv; lower, upper, from, to, threshold, Q, R, max_points) -> Dict

`csv` is a full path or a file name inside the data directory (GAIA_DATA_DIR).
The filter always runs over the WHOLE file (so it is warmed up); `lower`/`upper` (Step numbers) and
`from`/`to` (date and time) only choose which transactions are counted and sent for charting. All optional.
The result is a Dict ready for JSON: summary, counts per class, latency statistics and `series` (parallel arrays).
"""
function run_analysis(csv::AbstractString; lower=nothing, upper=nothing, from=nothing, to=nothing,
                      threshold::Real=THRESHOLD, Q::Real=0.1, R::Real=0.5, max_points::Int=MAX_POINTS)
    path = isabspath(csv) ? csv : joinpath(DATA_DIR, csv)
    isfile(path) || error("CSV not found: $(basename(path))")

    tx   = readTransactions(path)                               # chronological
    est, si = run_kalman(tx.latency; Q=Q, R=R)                  # Kalman estimate + standardized innovation
    sdiv = sdi(tx.cdone, tx.sdone)                              # state divergence
    conds, _ = classify_all(si, sdiv; threshold=threshold)

    # which transactions to report / chart
    lo = lower === nothing ? minimum(tx.steps) : Int(lower)
    hi = upper === nothing ? maximum(tx.steps) : Int(upper)
    t0, t1 = _parse_dt(from), _parse_dt(to)
    mask = (tx.steps .>= lo) .& (tx.steps .<= hi)
    t0 === nothing || (mask .&= tx.dt .>= t0)
    t1 === nothing || (mask .&= tx.dt .<= t1)
    idx = findall(mask)
    isempty(idx) && error("No transactions match the selected range.")

    counts  = count_classes(conds[idx])
    verdict = counts[LATENCY_ASSOCIATED_DESYNC] > 0 ? "latency_associated_desync" :
              counts[STATE_DESYNC]              > 0 ? "desync" :
              counts[LATENCY_ANOMALY]           > 0 ? "latency" : "normal"

    lat_ms = sort(tx.latency[idx] .* 1000)
    stats = Dict("mean" => sum(lat_ms) / length(lat_ms), "median" => _pct(lat_ms, 0.5),
                 "p95" => _pct(lat_ms, 0.95), "min" => first(lat_ms), "max" => last(lat_ms))

    # thin out very large selections: keep EVERY flagged transaction plus an even sample of the rest
    keep = idx
    if length(idx) > max_points
        stride = cld(length(idx), max_points)
        keep = [i for (k, i) in enumerate(idx) if conds[i] != NORMAL || (k - 1) % stride == 0]
    end

    series = Dict(
        "t"           => string.(tx.dt[keep]),                  # ISO strings, UTC as recorded
        "step"        => tx.steps[keep],
        "latency_ms"  => _r3(tx.latency[keep] .* 1000),
        "estimate_ms" => _r3(est[keep] .* 1000),
        "si"          => _r3(si[keep]),
        "sdi"         => sdiv[keep],
        "cls"         => Int.(conds[keep]),
    )

    return Dict{String,Any}(
        "file" => basename(path),
        "n_total" => length(tx.dt), "n_selected" => length(idx),
        "shown" => length(keep), "downsampled" => length(keep) < length(idx),
        "first_step" => minimum(tx.steps[idx]), "last_step" => maximum(tx.steps[idx]),
        "from" => string(minimum(tx.dt[idx])), "to" => string(maximum(tx.dt[idx])),
        "threshold" => threshold, "verdict" => verdict,
        "counts" => Dict(string(c) => v for (c, v) in counts),
        "latency_ms" => stats, "series" => series)
end

_opt(body, key) = (v = get(body, key, nothing); v === nothing || (v isa AbstractString && isempty(strip(v))) ? nothing : v)

"""
    handle_request(body) -> (status, Dict)

`body` is the parsed JSON request (same for the `run` command and the HTTP server):
  {"file":"x.csv", "lower":1, "upper":500, "from":"2026-12-08 14:00", "to":"2026-12-08 15:00", "threshold":3.97}
Everything except "file" is optional. The file must be a plain .csv name inside the data directory.
"""
function handle_request(body)
    try
        fname = _opt(body, :file)
        fname === nothing && return 400, Dict("error" => "missing 'file'")
        fname = String(fname)
        (basename(fname) == fname && endswith(lowercase(fname), ".csv")) ||
            return 400, Dict("error" => "invalid file name")
        isfile(joinpath(DATA_DIR, fname)) ||
            return 404, Dict("error" => "file not found in the data directory: $fname")

        lower = _opt(body, :lower);  upper = _opt(body, :upper);  thr = _opt(body, :threshold)
        result = run_analysis(fname;
            lower = lower === nothing ? nothing : Int(lower),
            upper = upper === nothing ? nothing : Int(upper),
            from  = _opt(body, :from), to = _opt(body, :to),
            threshold = thr === nothing ? THRESHOLD : Float64(thr))
        return 200, result
    catch e
        @error "analysis failed" exception=(e, catch_backtrace())
        return 400, Dict("error" => e isa ErrorException ? e.msg : sprint(showerror, e))
    end
end

# Runs one small analysis so the first real request does not pay the compilation cost.
function warm_up()
    mktempdir() do d
        path = joinpath(d, "warmup.csv")
        open(path, "w") do io
            println(io, "ID,TransTotAmt,ClientTransTime,ServerTransTime,Date,Step,ClientDone,ServerDone")
            for i in 1:60
                c = Time(12, 0, 0) + Millisecond(1000i)
                s = c + Millisecond(120 + 10 * (i % 7) + (i == 30 ? 900 : 0))
                println(io, i, ",100.0,", c, ",", s, ",2026-01-01,", i, ",", i != 30, ",true")
            end
        end
        run_analysis(path)
    end
end

if abspath(PROGRAM_FILE) == @__FILE__
    if isempty(ARGS)
        println("usage: julia main.jl <file.csv> [firstStep lastStep]   |   julia main.jl run (JSON on stdin)   |   julia main.jl serve")
    elseif ARGS[1] == "run"
        body = JSON3.read(read(stdin, String))
        status, res = handle_request(body)
        println(stdout, JSON3.write(res))      # one line of JSON; the site reads the last line of stdout
        flush(stdout)
        exit(status == 200 ? 0 : 1)
    elseif ARGS[1] == "serve"
        include(joinpath(@__DIR__, "http", "server.jl"))
        Base.invokelatest(servMod.start_server)
    else
        lo = length(ARGS) >= 3 ? parse(Int, ARGS[2]) : nothing
        hi = length(ARGS) >= 3 ? parse(Int, ARGS[3]) : nothing
        res = run_analysis(ARGS[1]; lower=lo, upper=hi)
        delete!(res, "series")
        println(res)
    end
end
