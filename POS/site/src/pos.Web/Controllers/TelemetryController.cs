using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using pos.Web.Models;

namespace pos.Web.Controllers;

public record OrderTelemetry(
    Guid ClientOrderId,
    decimal Total,
    double ClientStartMs,      // Date.now() when the cashier pressed "Complete Order"
    double ClockOffsetMs,      // estimated server - client, from /api/time handshake
    double ClockSyncRttMs,     // round trip of the best handshake sample
    bool ClientDone = false,   // used by /api/orders/report
    double? RttMs = null);     // used by /api/orders/report

[ApiController]
public class TelemetryController : ControllerBase
{
    private const double DayMs = 86_400_000;
    private readonly PoS _db;
    public TelemetryController(PoS db) => _db = db;

    private static double NowMs() => (DateTime.UtcNow - DateTime.UnixEpoch).TotalMilliseconds;

    // Clock handshake: the browser compares this with its own clock.
    [HttpGet("api/time")]
    [ResponseCache(Duration = 0, Location = ResponseCacheLocation.None, NoStore = true)]
    public IActionResult Time() => Ok(new { serverUtcMs = NowMs() });

    // The order itself. T_S is taken right after the commit.
    [HttpPost("api/orders")]
    public async Task<IActionResult> Create([FromBody] OrderTelemetry t)
    {
        if (!IsValid(t)) return BadRequest(new { error = "invalid payload" });

        var row = await GetOrCreate(t);
        row.TransTotAmt = t.Total;
        row.ServerDone = true;
        await _db.SaveChangesAsync();               // commit of the order

        row.ServerDoneUtc = DateTimeOffset.UtcNow;  // T_S: after the commit (includes DB lock waits)
        await _db.SaveChangesAsync();

        return Ok(new { id = row.Id, clientOrderId = row.ClientOrderId });
    }

    // The client's own view (S_client) after it got a response or gave up (timeout).
    [HttpPost("api/orders/report")]
    public async Task<IActionResult> Report([FromBody] OrderTelemetry t)
    {
        if (!IsValid(t)) return BadRequest(new { error = "invalid payload" });

        var row = await GetOrCreate(t);
        row.ClientDone = t.ClientDone;
        row.RttMs = t.RttMs;
        await _db.SaveChangesAsync();
        return NoContent();
    }

    private static bool IsValid(OrderTelemetry? t) =>
        t != null
        && t.ClientOrderId != Guid.Empty
        && t.Total >= 0 && t.Total < 10_000_000m
        && double.IsFinite(t.ClientStartMs) && Math.Abs(t.ClientStartMs - NowMs()) < DayMs
        && double.IsFinite(t.ClockOffsetMs) && Math.Abs(t.ClockOffsetMs) < DayMs
        && double.IsFinite(t.ClockSyncRttMs) && t.ClockSyncRttMs >= 0
        && (t.RttMs == null || (double.IsFinite(t.RttMs.Value) && t.RttMs.Value >= 0));

    // The order POST and the client report can arrive in either order, so both create-or-update the same row.
    private async Task<TransactionLog> GetOrCreate(OrderTelemetry t)
    {
        var existing = await _db.Transactions.FirstOrDefaultAsync(x => x.ClientOrderId == t.ClientOrderId);
        if (existing != null) return existing;

        var raw = DateTimeOffset.UnixEpoch.AddMilliseconds(t.ClientStartMs);
        var row = new TransactionLog
        {
            ClientOrderId = t.ClientOrderId,
            TransTotAmt = t.Total,
            ClientStartRawUtc = raw,
            ClockOffsetMs = t.ClockOffsetMs,
            ClockSyncRttMs = t.ClockSyncRttMs,
            ClientStartUtc = raw.AddMilliseconds(t.ClockOffsetMs),   // corrected onto the server clock
        };
        _db.Transactions.Add(row);
        try
        {
            await _db.SaveChangesAsync();
            return row;
        }
        catch (DbUpdateException) // the other request won the race (unique index on ClientOrderId)
        {
            _db.Entry(row).State = EntityState.Detached;
            return await _db.Transactions.FirstAsync(x => x.ClientOrderId == t.ClientOrderId);
        }
    }
}
