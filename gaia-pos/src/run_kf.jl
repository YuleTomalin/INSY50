include("kalman_engine.jl")
using .GaiaKalman

function main()
    tau = length(ARGS) >= 1 ? parse(Float64, ARGS[1]) : 3.0
    result = GaiaKalman.run_and_save_diagnostics(
        run_label = "CLI Audit (tau=$(tau))",
        threshold_tau = tau
    )

    println("=== GAIA 1D Kalman Filter Run #$(result[:run_id]) ===")
    println("Parameters : ", result[:params])
    println("Evaluated  : $(result[:total_evaluated]) transactions")
    println("Breakdown  : ", result[:counts])

    data = GaiaKalman.get_run_diagnostics(result[:run_id])
    anomalies = filter(r -> r[:anomaly_class] != "NORMAL", data[:rows])

    println("\nFlagged Anomalies ($(length(anomalies))):")
    for a in anomalies
        println("  tx_id=$(a[:tx_id]) | action=$(a[:action_type]) | z_t=$(round(a[:latency_ms], digits=2))ms | x_est=$(round(a[:x_est], digits=2))ms | r_t=$(round(a[:std_innovation_r], digits=2)) | D(t)=$(a[:sdi_d]) => $(a[:anomaly_class])")
    end
end

main()