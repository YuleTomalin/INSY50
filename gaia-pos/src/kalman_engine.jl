module GaiaKalman

using SQLite
using DBInterface
using DataFrames
using Statistics

const DB_PATH = normpath(joinpath(@__DIR__, "..", "db", "gaia.db"))

function load_chronological_logs()
    db = SQLite.DB(DB_PATH)
    try
        DBInterface.execute(db, "PRAGMA busy_timeout = 3000;")
        df = DBInterface.execute(
            db,
            """
            SELECT tx_id, order_id, terminal_type, action_type,
                   t_client, t_server, latency_ms, s_client, s_server, sdi_d
            FROM transaction_logs
            ORDER BY t_server ASC, tx_id ASC;
            """
        ) |> DataFrame
        return df
    finally
        SQLite.close(db)
    end
end

"""
Estimates baseline (x_init, p_init, q_var, r_var) from recorded latencies.
Uses robust MAD-based variance so occasional spikes do not inflate R.
"""
function calibrate_parameters(latencies::Vector{Float64}; baseline_count::Int = 0)
    isempty(latencies) && error("Cannot calibrate: no transaction logs found.")

    sample = baseline_count > 0 ? latencies[1:min(baseline_count, length(latencies))] : latencies
    med = median(sample)

    # Robust standard deviation via Median Absolute Deviation (MAD)
    mad = median(abs.(sample .- med))
    robust_sigma = 1.4826 * mad

    # Floor variances safely above 0 to prevent division-by-zero in r_t
    r_var = max(0.25, robust_sigma^2)
    q_var = max(0.05, 0.15 * r_var)
    x_init = med
    p_init = r_var

    return (
        x_init = round(x_init, digits=4),
        p_init = round(p_init, digits=4),
        q_var  = round(q_var, digits=4),
        r_var  = round(r_var, digits=4)
    )
end

function classify_anomaly(r_t::Float64, sdi_d::Int, threshold_tau::Float64)
    latency_spike = abs(r_t) > threshold_tau
    desync = (sdi_d == 1)

    if latency_spike && desync
        return "LATENCY_INDUCED_DESYNC"
    elseif latency_spike && !desync
        return "ANOMALOUS_LATENCY"
    elseif !latency_spike && desync
        return "ANOMALOUS_DESYNC"
    else
        return "NORMAL"
    end
end

"""
Executes the 1D Kalman Filter across chronological transaction logs.
Returns a DataFrame with all state predictions, innovations, and classifications.
"""
function run_kalman_filter(
    logs_df::DataFrame;
    q_var::Float64,
    r_var::Float64,
    x_init::Float64,
    p_init::Float64,
    threshold_tau::Float64 = 3.0
)
    n = nrow(logs_df)
    n == 0 && error("No transactions available for Kalman Filter evaluation.")

    x_pred_v = Vector{Float64}(undef, n)
    p_pred_v = Vector{Float64}(undef, n)
    v_v      = Vector{Float64}(undef, n)
    s_v      = Vector{Float64}(undef, n)
    k_v      = Vector{Float64}(undef, n)
    delta_v  = Vector{Float64}(undef, n)
    x_est_v  = Vector{Float64}(undef, n)
    p_est_v  = Vector{Float64}(undef, n)
    r_v      = Vector{Float64}(undef, n)
    class_v  = Vector{String}(undef, n)

    x_est = x_init
    p_est = p_init

    for i in 1:n
        z_t = max(0.0, Float64(logs_df.t_server[i]) - Float64(logs_df.t_client[i]))
        d_t = Int(logs_df.sdi_d[i])

        # 1. Predict
        x_pred = x_est
        p_pred = p_est + q_var

        # 2. Innovation & Innovation Variance
        nu_t = z_t - x_pred
        s_t  = p_pred + r_var

        # 3. Standardized Innovation
        r_t = nu_t / sqrt(s_t)

        # 4. Kalman Gain & Update (Correction)
        k_t     = p_pred / s_t
        delta_t = k_t * nu_t
        x_est   = x_pred + delta_t
        p_est   = (1.0 - k_t) * p_pred

        # 5. Classify
        cls = classify_anomaly(r_t, d_t, threshold_tau)

        x_pred_v[i] = round(x_pred, digits=6)
        p_pred_v[i] = round(p_pred, digits=6)
        v_v[i]      = round(nu_t, digits=6)
        s_v[i]      = round(s_t, digits=6)
        k_v[i]      = round(k_t, digits=6)
        delta_v[i]  = round(delta_t, digits=6)
        x_est_v[i]  = round(x_est, digits=6)
        p_est_v[i]  = round(p_est, digits=6)
        r_v[i]      = round(r_t, digits=6)
        class_v[i]  = cls
    end

    return DataFrame(
        tx_id             = Int.(logs_df.tx_id),
        x_pred            = x_pred_v,
        p_pred            = p_pred_v,
        innovation_v      = v_v,
        innovation_var_s  = s_v,
        kalman_gain_k     = k_v,
        kalman_correction = delta_v,
        x_est             = x_est_v,
        p_est             = p_est_v,
        std_innovation_r  = r_v,
        anomaly_class     = class_v
    )
end

"""
Runs the 1D KF over all current transaction_logs and persists the run and
diagnostics into kf_runs and kf_diagnostics.
"""
function run_and_save_diagnostics(;
    run_label::String = "Auto KF Audit",
    q_var::Union{Float64, Nothing} = nothing,
    r_var::Union{Float64, Nothing} = nothing,
    x_init::Union{Float64, Nothing} = nothing,
    p_init::Union{Float64, Nothing} = nothing,
    threshold_tau::Float64 = 3.0,
    baseline_count::Int = 0
)
    logs_df = load_chronological_logs()
    isempty(logs_df) && error("No transaction logs found. Perform POS/KDS actions first.")

    latencies = max.(0.0, Float64.(logs_df.t_server) .- Float64.(logs_df.t_client))
    cal = calibrate_parameters(latencies; baseline_count=baseline_count)

    q_val = isnothing(q_var)  ? cal.q_var  : q_var
    r_val = isnothing(r_var)  ? cal.r_var  : r_var
    x_val = isnothing(x_init) ? cal.x_init : x_init
    p_val = isnothing(p_init) ? cal.p_init : p_init

    diag_df = run_kalman_filter(
        logs_df;
        q_var = q_val,
        r_var = r_val,
        x_init = x_val,
        p_init = p_val,
        threshold_tau = threshold_tau
    )

    now_ms = time() * 1000.0
    run_id = 0

    db = SQLite.DB(DB_PATH)
    try
        DBInterface.execute(db, "PRAGMA foreign_keys = ON;")
        DBInterface.execute(db, "PRAGMA busy_timeout = 3000;")
        DBInterface.execute(db, "BEGIN IMMEDIATE;")
        try
            DBInterface.execute(
                db,
                """
                INSERT INTO kf_runs
                    (run_label, q_var, r_var, x_init, p_init, threshold_tau, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?);
                """,
                (run_label, q_val, r_val, x_val, p_val, threshold_tau, now_ms)
            )
            run_id = Int(SQLite.last_insert_rowid(db))

            for row in eachrow(diag_df)
                DBInterface.execute(
                    db,
                    """
                    INSERT INTO kf_diagnostics
                        (run_id, tx_id, x_pred, p_pred, innovation_v, innovation_var_s,
                         kalman_gain_k, kalman_correction, x_est, p_est, std_innovation_r, anomaly_class)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                    """,
                    (
                        run_id, row.tx_id, row.x_pred, row.p_pred,
                        row.innovation_v, row.innovation_var_s, row.kalman_gain_k,
                        row.kalman_correction, row.x_est, row.p_est,
                        row.std_innovation_r, row.anomaly_class
                    )
                )
            end
            DBInterface.execute(db, "COMMIT;")
        catch e
            try DBInterface.execute(db, "ROLLBACK;") catch end
            rethrow(e)
        end
    finally
        SQLite.close(db)
    end

    counts = Dict(
        :NORMAL => count(==("NORMAL"), diag_df.anomaly_class),
        :ANOMALOUS_LATENCY => count(==("ANOMALOUS_LATENCY"), diag_df.anomaly_class),
        :ANOMALOUS_DESYNC => count(==("ANOMALOUS_DESYNC"), diag_df.anomaly_class),
        :LATENCY_INDUCED_DESYNC => count(==("LATENCY_INDUCED_DESYNC"), diag_df.anomaly_class)
    )

    return Dict(
        :run_id => run_id,
        :run_label => run_label,
        :params => Dict(
            :q_var => q_val,
            :r_var => r_val,
            :x_init => x_val,
            :p_init => p_val,
            :threshold_tau => threshold_tau
        ),
        :total_evaluated => nrow(diag_df),
        :counts => counts
    )
end

function get_run_diagnostics(run_id::Union{Int, Nothing} = nothing)
    db = SQLite.DB(DB_PATH)
    try
        DBInterface.execute(db, "PRAGMA busy_timeout = 3000;")

        run_df = if isnothing(run_id)
            DBInterface.execute(db, "SELECT * FROM kf_runs ORDER BY run_id DESC LIMIT 1;") |> DataFrame
        else
            DBInterface.execute(db, "SELECT * FROM kf_runs WHERE run_id = ?;", (run_id,)) |> DataFrame
        end

        isempty(run_df) && return Dict(:run => nothing, :rows => Dict{Symbol, Any}[])

        target_run_id = Int(run_df.run_id[1])
        joined_df = DBInterface.execute(
            db,
            """
            SELECT d.tx_id, t.order_id, t.terminal_type, t.action_type,
                   t.t_client, t.t_server, t.latency_ms,
                   t.s_client, t.s_server, t.sdi_d,
                   d.x_pred, d.p_pred, d.innovation_v, d.innovation_var_s,
                   d.kalman_gain_k, d.kalman_correction, d.x_est, d.p_est,
                   d.std_innovation_r, d.anomaly_class
            FROM kf_diagnostics d
            JOIN transaction_logs t ON t.tx_id = d.tx_id
            WHERE d.run_id = ?
            ORDER BY t.t_server ASC, d.tx_id ASC;
            """,
            (target_run_id,)
        ) |> DataFrame

        return Dict(
            :run => Dict(pairs(first(eachrow(run_df)))),
            :rows => [Dict(pairs(r)) for r in eachrow(joined_df)]
        )
    finally
        SQLite.close(db)
    end
end

function list_runs(limit::Int = 25)
    db = SQLite.DB(DB_PATH)
    try
        DBInterface.execute(db, "PRAGMA busy_timeout = 3000;")
        df = DBInterface.execute(
            db,
            """
            SELECT r.run_id, r.run_label, r.q_var, r.r_var, r.threshold_tau, r.created_at,
                   COUNT(d.diag_id) AS total_tx,
                   SUM(CASE WHEN d.anomaly_class != 'NORMAL' THEN 1 ELSE 0 END) AS anomaly_count
            FROM kf_runs r
            LEFT JOIN kf_diagnostics d ON d.run_id = r.run_id
            GROUP BY r.run_id
            ORDER BY r.run_id DESC
            LIMIT ?;
            """,
            (limit,)
        ) |> DataFrame
        return [Dict(pairs(row)) for row in eachrow(df)]
    finally
        SQLite.close(db)
    end
end

end # module