include("log_pipeline.jl")
using .GaiaLogPipeline

function main()
    watch_mode = "--watch" in ARGS
    snapshot_mode = "--snapshot" in ARGS

    if !watch_mode
        res = GaiaLogPipeline.export_structured_logs(snapshot=snapshot_mode)
        println("Log extraction complete:")
        println("  Summary : ", res[:summary])
        println("  Files   : ", join(res[:files], ", "))
        return
    end

    println("Watching gaia.db for new transactions every 5 seconds (Ctrl+C to stop)...")
    last_seen_tx = -1
    while true
        df = GaiaLogPipeline.extract_transactions_df()
        current_max = isempty(df) ? 0 : maximum(df.tx_id)
        if current_max != last_seen_tx
            res = GaiaLogPipeline.export_structured_logs(snapshot=false)
            last_seen_tx = current_max
            println("[$(GaiaLogPipeline.ms_to_iso_utc(time()*1000))] Exported $(res[:summary][:total_transactions]) tx(s) | Mean: $(res[:summary][:mean_latency_ms]) ms | Desyncs: $(res[:summary][:desync_count])")
        end
        sleep(5)
    end
end

main()