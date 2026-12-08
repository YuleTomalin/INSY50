"""
    Written by: yuto
    Description: Classification and plotting for GAIA. Every chart is drawn against date and time.
"""
module plMod

using Plots, Measures, Dates
using ..fhMod

export plot_dashboard, plot_class_counts
export classify_all, classifyTransaction, count_classes
export TransCond, NORMAL, LATENCY_ANOMALY, STATE_DESYNC, LATENCY_ASSOCIATED_DESYNC, THRESHOLD

const THRESHOLD = 3.97

@enum TransCond begin
    NORMAL = 0
    LATENCY_ANOMALY = 1
    STATE_DESYNC = 2
    LATENCY_ASSOCIATED_DESYNC = 3
end

const CLASS_LABEL = Dict(
    NORMAL => "Normal",
    LATENCY_ANOMALY => "Latency anomaly",
    STATE_DESYNC => "State desynchronization",
    LATENCY_ASSOCIATED_DESYNC => "Latency-associated desynchronization")

const CLASS_COLOR = Dict(
    NORMAL => :seagreen,
    LATENCY_ANOMALY => :darkorange,
    STATE_DESYNC => :royalblue,
    LATENCY_ASSOCIATED_DESYNC => :crimson)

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

"Count of every class (zero included) for a vector of conditions."
function count_classes(conds::AbstractVector{TransCond})
    return Dict(c => count(==(c), conds) for c in instances(TransCond))
end

"Classify every transaction. Returns (conditions, counts)."
function classify_all(SI::AbstractVector{<:Real}, SDI::AbstractVector{<:Integer}; threshold::Real=THRESHOLD)
    length(SI) == length(SDI) || error("Input vectors must have matching lengths.")
    conds = TransCond[classifyTransaction(s, d; threshold=threshold) for (s, d) in zip(SI, SDI)]
    return conds, count_classes(conds)
end

"""
    plot_dashboard(dt, latency, estimate, si, sdi, conds; threshold, title)

Four panels sharing one date/time axis:
  (a) measured latency and the Kalman estimate (ms), anomalies marked
  (b) standardized innovation with the ± threshold lines
  (c) State Divergence Indicator
  (d) classification of each transaction
`latency` and `estimate` are in seconds.
"""
function plot_dashboard(dt::Vector{DateTime}, latency::Vector{Float64}, estimate::Vector{Float64},
                        si::Vector{Float64}, sdiv::Vector{Int}, conds::Vector{TransCond};
                        threshold::Real=THRESHOLD, title::AbstractString="")
    gr()
    anom = abs.(si) .> threshold
    lat_ms = latency .* 1000
    est_ms = estimate .* 1000
    common = (titlelocation=:left, titlefontsize=11, guidefontsize=10, legendfontsize=8,
              foreground_color_legend=nothing, background_color_legend=:white)

    # (a) latency
    p1 = plot(dt, lat_ms; lc=:gray55, lw=0.8, alpha=0.8, label="Measured latency (T_S − T_C)",
              ylabel="Latency (ms)", title="(a) Transaction latency and Kalman estimate",
              legend=:topright, common...)
    plot!(p1, dt, est_ms; lc=:royalblue, lw=2, label="Kalman estimate")
    any(anom) && scatter!(p1, dt[anom], lat_ms[anom]; mc=:crimson, ms=4, markerstrokewidth=0,
                          label="Anomalous latency (|r| > $(threshold))")

    # (b) standardized innovation
    p2 = plot(dt, si; lc=:purple, lw=0.8, label="Standardized innovation (r)",
              ylabel="Innovation (σ)", title="(b) Standardized innovation", legend=:topright, common...)
    hline!(p2, [threshold, -threshold]; lc=:black, ls=:dash, lw=1.2, label="±$(threshold) threshold")
    any(anom) && scatter!(p2, dt[anom], si[anom]; mc=:crimson, ms=4, markerstrokewidth=0, label="Beyond threshold")

    # (c) SDI
    p3 = plot(dt, sdiv; seriestype=:steppost, fillrange=0, fillalpha=0.25, lc=:royalblue, lw=1.2,
              label="State Divergence Indicator D(t)", ylabel="Client vs. server state",
              yticks=([0, 1], ["Synchronized", "Divergent"]), ylims=(-0.1, 1.25),
              title="(c) State divergence", legend=:topright, common...)

    # (d) classification
    p4 = plot(; ylabel="Classification", xlabel="Date and time (UTC)",
              yticks=(0:3, ["Normal", "Latency", "Desync", "Latency + desync"]), ylims=(-0.5, 3.5),
              title="(d) Transaction classification", legend=:outerbottom, legend_columns=2, common...)
    for c in instances(TransCond)
        idx = findall(==(c), conds)
        lbl = "$(CLASS_LABEL[c]) (n = $(length(idx)))"
        if isempty(idx)   # keep the legend entry even when a class never occurs
            scatter!(p4, [dt[1]], [NaN]; mc=CLASS_COLOR[c], ms=5, markerstrokewidth=0, label=lbl)
        else
            scatter!(p4, dt[idx], fill(Int(c), length(idx)); mc=CLASS_COLOR[c],
                     ms=(c == NORMAL ? 3 : 5), alpha=(c == NORMAL ? 0.5 : 0.9), markerstrokewidth=0, label=lbl)
        end
    end

    return plot(p1, p2, p3, p4; layout=grid(4, 1, heights=[0.30, 0.24, 0.14, 0.32]), link=:x,
                size=(1600, 1500), left_margin=12mm, right_margin=8mm, bottom_margin=6mm,
                plot_title=title, plot_titlefontsize=14)
end

"Bar chart of how many transactions fall in each class."
function plot_class_counts(counts::Dict; title::AbstractString="")
    gr()
    cs = collect(instances(TransCond))
    vals = [counts[c] for c in cs]
    top = max(maximum(vals), 1)
    p = plot(; legend=false, ylabel="Number of transactions", title=title, titlefontsize=12,
             xticks=(1:4, ["Normal", "Latency\nanomaly", "State\ndesync", "Latency-assoc.\ndesync"]),
             ylims=(0, top * 1.15), size=(1000, 600), left_margin=10mm, bottom_margin=8mm)
    for (i, c) in enumerate(cs)
        bar!(p, [i], [vals[i]]; color=CLASS_COLOR[c], bar_width=0.6)
        annotate!(p, i, vals[i], text(string(vals[i]), 10, :bottom))
    end
    return p
end

end # module
