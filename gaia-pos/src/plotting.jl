module GaiaPlotting

# Headless GR backend before loading Plots
ENV["GKSwstype"] = "100"

using Plots
using Dates
using SQLite
using DBInterface
using DataFrames

const DB_PATH = normpath(joinpath(@__DIR__, "..", "db", "gaia.db"))
const REPORTS_DIR = normpath(joinpath(@__DIR__, "..", "reports"))
const PLOT_LOCK = ReentrantLock()

function ms_to_utc_dt(ms::Real)
    return DateTime(1970, 1, 1) + Millisecond(round(Int64, ms))
end

function fetch_run_dataframe(run_id::Int)
    db = SQLite.DB(DB_PATH)
    try
        DBInterface.execute(db, "PRAGMA busy_timeout = 3000;")
        run_df = DBInterface.execute(
            db,
            "SELECT * FROM kf_runs WHERE run_id = ?;",
            (run_id,)
        ) |> DataFrame
        isempty(run_df) && error("KF run_id=$run_id not found.")

        df = DBInterface.execute(
            db,
            """
            SELECT d.tx_id, t.t_server, t.latency_ms, t.sdi_d,
                   d.x_est, d.p_est, d.std_innovation_r, d.anomaly_class
            FROM kf_diagnostics d
            JOIN transaction_logs t ON t.tx_id = d.tx_id
            WHERE d.run_id = ?
            ORDER BY t.t_server ASC, d.tx_id ASC;
            """,
            (run_id,)
        ) |> DataFrame
        isempty(df) && error("No diagnostic rows found for run_id=$run_id.")

        return (run_meta = first(eachrow(run_df)), df = df)
    finally
        SQLite.close(db)
    end
end

function safe_time_limits(times::Vector{DateTime})
    t_min, t_max = extrema(times)
    if t_min == t_max
        return (t_min - Second(1), t_max + Second(1))
    end
    pad = Millisecond(max(200, round(Int64, Dates.value(t_max - t_min) * 0.03)))
    return (t_min - pad, t_max + pad)
end

function build_charts(run_meta, df::DataFrame)
    times = ms_to_utc_dt.(Float64.(df.t_server))
    z_t   = Float64.(df.latency_ms)
    x_est = Float64.(df.x_est)
    sigma = sqrt.(max.(0.0, Float64.(df.p_est)))
    r_t   = Float64.(df.std_innovation_r)
    d_t   = Int.(df.sdi_d)
    cls   = String.(df.anomaly_class)
    tau   = Float64(run_meta.threshold_tau)
    xlims_val = safe_time_limits(times)

    idx_lat    = findall(==("ANOMALOUS_LATENCY"), cls)
    idx_desync = findall(==("ANOMALOUS_DESYNC"), cls)
    idx_both   = findall(==("LATENCY_INDUCED_DESYNC"), cls)

    # ---- Plot 1: Raw Latency z_t vs. Kalman Estimate x_hat_{t|t} (+/- 1 sigma) ----
    p1 = plot(
        times, z_t;
        label = "Measured Latency z_t",
        color = :steelblue,
        alpha = 0.55,
        lw = 1.5,
        marker = (:circle, 3),
        xlabel = "Timestamp (UTC)",
        ylabel = "Latency (ms)",
        title = "Run #$(run_meta.run_id): Measured Latency vs. 1D Kalman Estimate",
        xlims = xlims_val,
        xrotation = 18,
        legend = :topright,
        size = (920, 340),
        dpi = 140
    )
    plot!(
        p1, times, x_est;
        ribbon = sigma,
        fillalpha = 0.20,
        fillcolor = :darkorange,
        color = :darkorange,
        lw = 2.4,
        label = "KF Estimate x_hat (±1σ)"
    )
    !isempty(idx_lat) && scatter!(
        p1, times[idx_lat], z_t[idx_lat];
        marker = (:utriangle, 7), color = :orange, label = "Anomalous Latency"
    )
    !isempty(idx_desync) && scatter!(
        p1, times[idx_desync], z_t[idx_desync];
        marker = (:square, 6), color = :purple, label = "Anomalous Desync"
    )
    !isempty(idx_both) && scatter!(
        p1, times[idx_both], z_t[idx_both];
        marker = (:star5, 9), color = :red, label = "Latency-Induced Desync"
    )

    # ---- Plot 2: Standardized Innovation r_t with +/- tau Thresholds ----
    y_bound = max(tau + 1.0, maximum(abs.(r_t)) + 0.5)
    p2 = plot(
        times, r_t;
        label = "Standardized Innovation r_t",
        color = :teal,
        lw = 1.6,
        marker = (:circle, 3),
        xlabel = "Timestamp (UTC)",
        ylabel = "Std. Innovation (σ)",
        title = "Standardized Innovation (r_t) & Anomaly Threshold (±$(tau)σ)",
        xlims = xlims_val,
        ylims = (-y_bound, y_bound),
        xrotation = 18,
        legend = :topright,
        size = (920, 320),
        dpi = 140
    )
    hspan!(p2, [-tau, tau]; fillalpha = 0.10, color = :green, label = "Normal Band (±$(tau)σ)")
    hline!(p2, [tau, -tau]; linestyle = :dash, color = :crimson, lw = 1.5, label = "Threshold ±τ")

    idx_r_anom = findall(x -> abs(x) > tau, r_t)
    !isempty(idx_r_anom) && scatter!(
        p2, times[idx_r_anom], r_t[idx_r_anom];
        marker = (:circle, 6), color = :red, label = "|r_t| > τ"
    )

    # ---- Plot 3: State Divergence Indicator D(t) & Classification Timeline ----
    p3 = plot(
        times, d_t;
        seriestype = :steppost,
        label = "SDI D(t)",
        color = :slategray,
        lw = 2.0,
        fill = (0, 0.12, :crimson),
        xlabel = "Timestamp (UTC)",
        ylabel = "SDI D(t)",
        title = "State Divergence Indicator D(t) & Diagnostic Classification",
        xlims = xlims_val,
        ylims = (-0.15, 1.35),
        yticks = ([0, 1], ["0 (Synced)", "1 (Desync)"]),
        xrotation = 18,
        legend = :topright,
        size = (920, 300),
        dpi = 140
    )
    !isempty(idx_lat) && scatter!(
        p3, times[idx_lat], fill(0.05, length(idx_lat));
        marker = (:utriangle, 7), color = :orange, label = "Anomalous Latency (D=0)"
    )
    !isempty(idx_desync) && scatter!(
        p3, times[idx_desync], fill(1.0, length(idx_desync));
        marker = (:square, 6), color = :purple, label = "Anomalous Desync (D=1)"
    )
    !isempty(idx_both) && scatter!(
        p3, times[idx_both], fill(1.08, length(idx_both));
        marker = (:star5, 9), color = :red, label = "Latency-Induced Desync (D=1)"
    )

    # ---- Combined 3-Panel Report ----
    combined = plot(p1, p2, p3; layout = (3, 1), size = (1000, 960), dpi = 160)

    return (latency = p1, innovation = p2, sdi = p3, combined = combined)
end

"""
Generates and saves SVG + combined PNG charts for a KF run into reports/run_<id>/.
Returns file paths.
"""
function generate_run_plots(run_id::Int; force::Bool = false)
    run_dir = joinpath(REPORTS_DIR, "run_$(run_id)")
    files = Dict(
        "latency.svg"    => joinpath(run_dir, "latency.svg"),
        "innovation.svg" => joinpath(run_dir, "innovation.svg"),
        "sdi.svg"        => joinpath(run_dir, "sdi.svg"),
        "combined.png"   => joinpath(run_dir, "combined.png")
    )

    if !force && all(isfile, values(files))
        return files
    end

    lock(PLOT_LOCK) do
        if !force && all(isfile, values(files))
            return files
        end
        mkpath(run_dir)
        data = fetch_run_dataframe(run_id)
        charts = build_charts(data.run_meta, data.df)

        savefig(charts.latency,    files["latency.svg"])
        savefig(charts.innovation, files["innovation.svg"])
        savefig(charts.sdi,        files["sdi.svg"])
        savefig(charts.combined,   files["combined.png"])
        return files
    end
end

end # module