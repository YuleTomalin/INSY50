using System.Globalization;
using System.Text;
using Microsoft.EntityFrameworkCore;
using pos.Web.Models;

namespace pos.Web.Services;

/// <summary>Turns the transaction log into the CSV that GAIA's Julia side reads.</summary>
public static class TransactionCsv
{
    public const string Header = "ID,TransTotAmt,ClientTransTime,ServerTransTime,Date,Step,ClientDone,ServerDone";

    /// <summary>Committed transactions older than minAgeSeconds (so the browser's report has had time to arrive).</summary>
    public static Task<List<TransactionLog>> QueryAsync(PoS db, int minAgeSeconds)
    {
        var cutoff = DateTimeOffset.UtcNow.AddSeconds(-Math.Max(0, minAgeSeconds));
        return db.Transactions
            .Where(t => t.ServerDoneUtc != null && t.ClientStartUtc != null && t.CreatedUtc <= cutoff)
            .OrderBy(t => t.ClientStartUtc)
            .ToListAsync();
    }

    /// <summary>Times are UTC (HH:mm:ss.fff); Step is the chronological position 1..n.</summary>
    public static string Build(IEnumerable<TransactionLog> rows)
    {
        var inv = CultureInfo.InvariantCulture;
        var sb = new StringBuilder(Header).Append('\n');
        int step = 0;
        foreach (var r in rows)
        {
            step++;
            var c = r.ClientStartUtc!.Value.UtcDateTime;
            var s = r.ServerDoneUtc!.Value.UtcDateTime;
            sb.Append(r.Id).Append(',')
              .Append(r.TransTotAmt.ToString("0.00", inv)).Append(',')
              .Append(c.ToString("HH:mm:ss.fff", inv)).Append(',')
              .Append(s.ToString("HH:mm:ss.fff", inv)).Append(',')
              .Append(c.ToString("yyyy-MM-dd", inv)).Append(',')
              .Append(step).Append(',')
              .Append(r.ClientDone ? "true" : "false").Append(',')
              .Append(r.ServerDone ? "true" : "false").Append('\n');
        }
        return sb.ToString();
    }
}
