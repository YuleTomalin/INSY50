"""
    Written by: yuto
    Description: Plotting and classification for GAIA.
"""
module plMod

using Plots, Measures, StatsBase
using ..fhMod

export plotStdInnov, plotSI, plotSDI, cif, classify_all, classifyTransaction
export TransCond, NORMAL, LATENCY_ANOMALY, STATE_DESYNC, LATENCY_ASSOCIATED_DESYNC, THRESHOLD

const THRESHOLD = 3.97

@enum TransCond begin
    NORMAL = 0
    LATENCY_ANOMALY = 1
    STATE_DESYNC = 2
    LATENCY_ASSOCIATED_DESYNC = 3
end

function _output(p, toPdf::Bool, dirPdf::AbstractString)
    if toPdf
        Plots.pdf(p, dirPdf)
        println("PDF Export complete. Exported to: ", dirPdf)
    else
        gui()
        readline()
    end
end

function _check_bounds(n, lo, hi)
    1 <= lo <= hi <= n || error("Invalid plotting bounds ($lo, $hi) for $n transactions.")
end

"Plot standardized innovation (top) and SDI (bottom) for steps[lo:hi]."
function plotStdInnov(steps::Vector{Int32}, si::Vector{Float64}, sdiv::Vector{Int},
                      xlbl_main::String, toPdf::Bool, dirPdf::String, lo::Int, hi::Int;
                      threshold::Float64=THRESHOLD)
    _check_bounds(length(steps), lo, hi)
    gr()
    r = lo:hi
    p_seq = plot(steps[r], si[r], label="Std Innov", xlabel=xlbl_main, ylabel="Value", lc=:red, alpha=0.8, lw=0.7)
    hline!(p_seq, [threshold, -threshold], color=:black, ls=:dash, label="±$threshold")

    p_desync = plot(steps[r], sdiv[r], seriestype=:steppost, label="SDI", xlabel="Transactions",
                    ylabel="State Divergence", yticks=([0, 1], ["Synchronized", "Divergent"]),
                    ylims=(-0.1, 1.1), lc=:blue, lw=1.5)

    fpl = plot(p_seq, p_desync, layout=(2, 1), link=:x, size=(2560, 1440), left_margin=10mm,
               bottom_margin=10mm, plot_title="Latency Anomaly and State Divergence Analysis")
    _output(fpl, toPdf, dirPdf)
    return fpl
end

function plotSI(steps::Vector{Int32}, SI::Vector{Float64}, toPdf::Bool, dirPdf::String, lo::Int, hi::Int)
    _check_bounds(length(steps), lo, hi)
    gr()
    p = plot(steps[lo:hi], SI[lo:hi], label="Standardized Innovation", xlabel="Transactions",
             ylabel="Standardized Innovation", lc=:lightblue, alpha=0.85, lw=0.7)
    _output(p, toPdf, dirPdf)
    return p
end

function plotSDI(steps::Vector{Int32}, SDI::Vector{Int}, toPdf::Bool, dirPdf::String, lo::Int, hi::Int)
    _check_bounds(length(steps), lo, hi)
    gr()
    p = scatter(steps[lo:hi], SDI[lo:hi], label="SDI", mc=:red, ms=2)
    _output(p, toPdf, dirPdf)
    return p
end

"""
    classifyTransaction(s, sd; threshold)

  |s| > threshold, sd = 1  -> LATENCY_ASSOCIATED_DESYNC
  |s| > threshold, sd = 0  -> LATENCY_ANOMALY
  |s| ≤ threshold, sd = 1  -> STATE_DESYNC
  otherwise                -> NORMAL
"""
function classifyTransaction(s::Real, sd::Integer; threshold::Real=THRESHOLD)
    (sd == 0 || sd == 1) || error("Invalid SDI value: expected 0 or 1.")
    hi = abs(s) > threshold
    if hi && sd == 1
        return LATENCY_ASSOCIATED_DESYNC
    elseif hi
        return LATENCY_ANOMALY
    elseif sd == 1
        return STATE_DESYNC
    else
        return NORMAL
    end
end

"Classify every transaction. Returns (conditions, counts) where counts has an entry for all four classes."
function classify_all(SI::AbstractVector{<:Real}, SDI::AbstractVector{<:Integer}; threshold::Real=THRESHOLD)
    length(SI) == length(SDI) || error("Input vectors must have matching lengths.")
    conditions = [classifyTransaction(s, d; threshold=threshold) for (s, d) in zip(SI, SDI)]
    cm = countmap(conditions)
    counts = Dict(c => get(cm, c, 0) for c in instances(TransCond))
    return conditions, counts
end

"""
    cif(steps, SI, SDI, toPdf, dirPdf, lo, hi; threshold)

Co-occurrence indicator: classifies each transaction as normal, latency anomaly, state desync,
or latency-associated desync, prints a summary, and plots steps[lo:hi].
"""
function cif(steps::Vector{Int32}, SI::Vector{Float64}, SDI::Vector{Int},
             toPdf::Bool, dirPdf::String, lo::Int, hi::Int; threshold::Float64=THRESHOLD)
    length(steps) == length(SI) == length(SDI) || error("Input vectors must have matching lengths.")
    _check_bounds(length(steps), lo, hi)

    conditions, counts = classify_all(SI, SDI; threshold=threshold)

    println("\n=====  TRANSACTION CLASSIFICATION SUMMARY =====")
    for c in instances(TransCond)
        println(c, ": ", counts[c])
    end

    gr()
    codes = Int.(conditions)
    p = plot(steps[lo:hi], codes[lo:hi], seriestype=:scatter, label="Classification",
             xlabel="Transactions", ylabel="Classification",
             yticks=(0:3, ["N", "LA", "SD", "LAD"]), markersize=4, legend=(0.2, 0.8))
    _output(p, toPdf, dirPdf)
    return conditions, counts
end

end # module
