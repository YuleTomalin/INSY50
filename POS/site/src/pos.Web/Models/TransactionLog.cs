namespace pos.Web.Models;

/// <summary>
/// One row per POS transaction: the raw material for GAIA's latency (z = T_S - T_C) and
/// State Divergence Indicator (ClientDone != ServerDone). All timestamps are UTC.
/// </summary>
public class TransactionLog
{
    public long Id { get; set; }

    /// <summary>Generated in the browser so the client can report on an order even if the request timed out.</summary>
    public Guid ClientOrderId { get; set; }

    public decimal TransTotAmt { get; set; }

    /// <summary>T_C: client initiation time, corrected onto the server clock (raw + offset).</summary>
    public DateTimeOffset? ClientStartUtc { get; set; }

    /// <summary>T_C exactly as read from the browser clock (Date.now()).</summary>
    public DateTimeOffset? ClientStartRawUtc { get; set; }

    /// <summary>Estimated (server clock - client clock) in ms, from the sync handshake.</summary>
    public double ClockOffsetMs { get; set; }

    /// <summary>Round trip of the best handshake sample; the offset error is at most half of this.</summary>
    public double ClockSyncRttMs { get; set; }

    /// <summary>T_S: server completion time, taken right AFTER the order was committed to the database.</summary>
    public DateTimeOffset? ServerDoneUtc { get; set; }

    /// <summary>What the POS screen believes: true only if the client received a successful response before its timeout.</summary>
    public bool ClientDone { get; set; }

    /// <summary>What the server knows: true once the order is committed.</summary>
    public bool ServerDone { get; set; }

    /// <summary>Client-measured round trip (performance.now, single clock). Cross-check for the T_S - T_C latency.</summary>
    public double? RttMs { get; set; }

    public DateTimeOffset CreatedUtc { get; set; } = DateTimeOffset.UtcNow;
}