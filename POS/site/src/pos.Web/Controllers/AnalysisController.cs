using System.ComponentModel;
using System.Diagnostics;
using System.Net.Http.Json;
using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using pos.Web.Models;
using pos.Web.Services;

namespace pos.Web.Controllers;

/// <summary>
/// Admin page that lets the admin pick a CSV, choose a range, and ask the Julia service to analyse it.
/// CSV files live in GAIA_DATA_DIR (OUTSIDE wwwroot, so never public). Charts are drawn in the browser from the JSON Julia returns.
/// </summary>
[Authorize(Roles = "Admin")]
public class AnalysisController : Controller
{
    private const long MaxCsvBytes = 50 * 1024 * 1024;
    private static readonly Regex SafeName = new(@"^[A-Za-z0-9._-]+$", RegexOptions.Compiled);
    private static readonly JsonSerializerOptions Json = new() { PropertyNameCaseInsensitive = true };

    private readonly IHttpClientFactory _http;
    private readonly PoS _db;
    private static readonly SemaphoreSlim JuliaLock = new(1, 1); // never two Julia processes at once (memory)

    private readonly IConfiguration _cfg;
    private readonly ILogger<AnalysisController> _log;
    private readonly long _maxJuliaBytes;
    private readonly string _dataDir;
    private readonly string _depDir;
    private readonly bool _serverMode;

    public AnalysisController(IConfiguration cfg, IWebHostEnvironment env, IHttpClientFactory http, PoS db, ILogger<AnalysisController> log)
    {
        _http = http;
        _db = db;
        _cfg = cfg;
        _log = log;
        // Julia is stopped if it grows past this (MB), so it cannot take the whole container down. 0 = no limit.
        _maxJuliaBytes = (long.TryParse(cfg["GAIA_JULIA_MAX_MB"], out var mb) ? mb : 1200) * 1024 * 1024;
        _serverMode = string.Equals(cfg["GAIA_JULIA_MODE"], "server", StringComparison.OrdinalIgnoreCase);
        _depDir = Path.GetFullPath(cfg["GAIA_DEP_DIR"] ?? Path.Combine(env.ContentRootPath, "..", "..", "..", "dep"));
        // Same variable the Julia side reads. Fallback for local runs: <repo>/POS/res/data
        var fallback = Path.GetFullPath(Path.Combine(env.ContentRootPath, "..", "..", "..", "res", "data"));
        _dataDir = Path.GetFullPath(cfg["GAIA_DATA_DIR"] ?? fallback);
        Directory.CreateDirectory(_dataDir);
    }

    // GET /Analysis
    [HttpGet]
    public async Task<IActionResult> Index() => View(await BuildModel(new AnalysisRequest()));

    // POST /Analysis/Run
    // Either a CSV picked on the admin's own computer (csvFile: uploaded to the library first)
    // or a file already in the library (form.File). An uploaded file wins if both are present.
    [HttpPost, ValidateAntiForgeryToken, RequestSizeLimit(MaxCsvBytes)]
    public async Task<IActionResult> Run(AnalysisRequest form, IFormFile? csvFile)
    {
        if (csvFile != null && csvFile.Length > 0)
        {
            var (saved, error) = await SaveCsvAsync(csvFile);
            if (saved == null)
            {
                var failed = await BuildModel(form);
                failed.Error = error;
                return View("Index", failed);
            }
            form.File = saved;
        }

        var model = await BuildModel(form);

        if (SafeCsvPath(form.File) == null)
        {
            model.Error = "Choose a CSV file from your computer (or pick one already on the server).";
            return View("Index", model);
        }

        try
        {
            var payload = new
            {
                file = form.File,
                lower = form.Lower,
                upper = form.Upper,
                from = form.From,
                to = form.To,
                threshold = form.Threshold
            };

            var (ok, text) = _serverMode ? await CallJuliaServerAsync(payload) : await RunJuliaProcessAsync(payload);

            if (ok)
            {
                model.Result = JsonSerializer.Deserialize<AnalysisResult>(text, Json);
                // embedded in a <script type="application/json"> block: make "<" harmless (valid JSON escape)
                model.ResultJson = text.Replace("<", "\\u003c");
            }
            else
            {
                string? err = null;
                try { err = JsonDocument.Parse(text).RootElement.GetProperty("error").GetString(); } catch { }
                model.Error = "Analysis failed: " + (err ?? "the analysis did not return a result.");
            }
        }
        catch (HttpRequestException)
        {
            model.Error = "The Julia analysis service is not reachable (server mode).";
        }
        catch (Win32Exception)
        {
            model.Error = "Julia could not be started on this server.";
        }
        catch (TimeoutException)
        {
            model.Error = "Another analysis is still running. Try again in a moment.";
        }
        catch (TaskCanceledException)
        {
            model.Error = "The analysis took too long and was stopped. Try a smaller file or range.";
        }
        return View("Index", model);
    }

    // Default mode: start Julia for this one analysis, read the JSON answer from stdout, let it exit.
    // Julia (and its memory) is gone again afterwards, which is what keeps a 512 MB instance alive.
    private async Task<(bool ok, string text)> RunJuliaProcessAsync(object payload)
    {
        if (!await JuliaLock.WaitAsync(TimeSpan.FromMinutes(1))) throw new TimeoutException();
        try
        {
            var psi = new ProcessStartInfo(_cfg["GAIA_JULIA_BIN"] ?? "julia")
            {
                RedirectStandardInput = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                UseShellExecute = false
            };
            psi.ArgumentList.Add("--project=" + _depDir);
            foreach (var flag in (_cfg["GAIA_JULIA_FLAGS"] ?? "--threads=1 --heap-size-hint=200M")
                         .Split(' ', StringSplitOptions.RemoveEmptyEntries))
                psi.ArgumentList.Add(flag);
            psi.ArgumentList.Add(Path.Combine(_depDir, "main.jl"));
            psi.ArgumentList.Add("run");

            var started = DateTime.UtcNow;
            using var proc = Process.Start(psi) ?? throw new Win32Exception("Julia did not start");
            await proc.StandardInput.WriteAsync(JsonSerializer.Serialize(payload));
            proc.StandardInput.Close();

            var stdout = proc.StandardOutput.ReadToEndAsync();
            var stderr = proc.StandardError.ReadToEndAsync();   // drained so Julia never blocks on a full pipe

            // Watch Julia's memory (resident set). If it passes the limit, stop it: a clean error here is far
            // better than the host killing the whole container (which shows up as HTTP 502).
            long peak = 0;
            var overLimit = false;
            var monitor = Task.Run(async () =>
            {
                while (true)
                {
                    try
                    {
                        if (proc.HasExited) break;
                        proc.Refresh();
                        var ws = proc.WorkingSet64;
                        if (ws > peak) peak = ws;
                        if (_maxJuliaBytes > 0 && ws > _maxJuliaBytes)
                        {
                            overLimit = true;
                            try { proc.Kill(true); } catch { }
                            break;
                        }
                    }
                    catch { break; }
                    await Task.Delay(50);
                }
            });

            using var cts = new CancellationTokenSource(TimeSpan.FromMinutes(3));
            try { await proc.WaitForExitAsync(cts.Token); }
            catch (OperationCanceledException)
            {
                try { proc.Kill(true); } catch { }
                _log.LogWarning("Julia analysis timed out after 3 minutes (peak {Peak} MB)", peak / 1048576);
                throw new TaskCanceledException();
            }
            await monitor;

            var err = await stderr;
            var lines = (await stdout).Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
            _log.LogInformation("Julia analysis: exit {Exit}, {Secs:0.0}s, Julia peak {Peak} MB, site process {Site} MB, limit {Limit} MB",
                overLimit ? -1 : proc.ExitCode, (DateTime.UtcNow - started).TotalSeconds,
                peak / 1048576, Environment.WorkingSet / 1048576, _maxJuliaBytes / 1048576);

            if (overLimit)
                return (false, JsonSerializer.Serialize(new { error =
                    $"The analysis needed more than {_maxJuliaBytes / 1048576} MB of memory, which this server cannot spare. " +
                    "Try again, or run it on a larger instance (GAIA_JULIA_MAX_MB raises the limit)." }));

            if (proc.ExitCode != 0 && err.Length > 0)
                _log.LogWarning("Julia stderr: {Err}", err.Length > 2000 ? err[^2000..] : err);

            return (proc.ExitCode == 0, lines.LastOrDefault() ?? "");
        }
        finally { JuliaLock.Release(); }
    }

    // Optional mode (GAIA_JULIA_MODE=server): a resident Julia HTTP service. Faster per request, needs far more RAM.
    private async Task<(bool ok, string text)> CallJuliaServerAsync(object payload)
    {
        using var resp = await _http.CreateClient("julia").PostAsJsonAsync("/analyze", payload);
        return (resp.IsSuccessStatusCode, await resp.Content.ReadAsStringAsync());
    }

    /// <summary>Validates an uploaded CSV and stores it in the library. Returns (savedName, null) or (null, errorMessage).</summary>
    private async Task<(string? name, string? error)> SaveCsvAsync(IFormFile csvFile)
    {
        if (csvFile.Length > MaxCsvBytes) return (null, "File is larger than 50 MB.");

        var name = Regex.Replace(Path.GetFileName(csvFile.FileName), @"[^A-Za-z0-9._-]", "_");
        if (!name.EndsWith(".csv", StringComparison.OrdinalIgnoreCase)) return (null, "Only .csv files are accepted.");

        // Cheap sanity check: the Julia side reads columns by position, so the header must look right.
        using (var reader = new StreamReader(csvFile.OpenReadStream()))
        {
            var header = (await reader.ReadLineAsync() ?? "").TrimStart('\uFEFF');
            if (header.Split(',').Length < 8 ||
                !header.Contains("ClientTransTime", StringComparison.OrdinalIgnoreCase) ||
                !header.Contains("ServerTransTime", StringComparison.OrdinalIgnoreCase))
                return (null, "Header not recognised. Expected: " + TransactionCsv.Header);
        }

        // never overwrite an existing file
        var target = Path.Combine(_dataDir, name);
        if (System.IO.File.Exists(target))
            target = Path.Combine(_dataDir, $"{Path.GetFileNameWithoutExtension(name)}_{DateTime.UtcNow:yyyyMMddHHmmss}.csv");

        await using (var fs = new FileStream(target, FileMode.CreateNew))
            await csvFile.CopyToAsync(fs);

        return (Path.GetFileName(target), null);
    }

    // POST /Analysis/SaveExport : write the live transaction log into the library
    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> SaveExport(int minAgeSeconds = 30)
    {
        var rows = await TransactionCsv.QueryAsync(_db, minAgeSeconds);
        if (rows.Count < 2)
        {
            TempData["Error"] = "Fewer than 2 completed transactions are available to export yet.";
            return RedirectToAction(nameof(Index));
        }
        var name = $"transactions_{DateTime.UtcNow:yyyyMMdd_HHmmss}.csv";
        await System.IO.File.WriteAllTextAsync(Path.Combine(_dataDir, name), TransactionCsv.Build(rows));
        TempData["Success"] = $"Saved {rows.Count} transactions as {name}.";
        return RedirectToAction(nameof(Index));
    }

    // POST /Analysis/Delete
    [HttpPost, ValidateAntiForgeryToken]
    public IActionResult Delete(string file)
    {
        var path = SafeCsvPath(file);
        if (path == null) TempData["Error"] = "File not found.";
        else { System.IO.File.Delete(path); TempData["Success"] = $"Deleted {file}."; }
        return RedirectToAction(nameof(Index));
    }

    // GET /Analysis/Download?file=...
    [HttpGet]
    public IActionResult Download(string file)
    {
        var path = SafeCsvPath(file);
        return path == null ? NotFound() : PhysicalFile(path, "text/csv", file);
    }

    // ---- helpers ----
    private static bool IsSafe(string? s) => !string.IsNullOrEmpty(s) && !s.Contains("..") && SafeName.IsMatch(s);

    /// <summary>Full path of a CSV in the library, or null if the name is not a plain existing .csv file there.</summary>
    private string? SafeCsvPath(string? name)
    {
        if (!IsSafe(name) || !name!.EndsWith(".csv", StringComparison.OrdinalIgnoreCase)) return null;
        var path = Path.GetFullPath(Path.Combine(_dataDir, name));
        var root = _dataDir.TrimEnd(Path.DirectorySeparatorChar) + Path.DirectorySeparatorChar;
        return path.StartsWith(root, StringComparison.Ordinal) && System.IO.File.Exists(path) ? path : null;
    }

    private async Task<AnalysisPageModel> BuildModel(AnalysisRequest form)
    {
        var model = new AnalysisPageModel
        {
            Form = form,
            Files = Directory.GetFiles(_dataDir, "*.csv")
                .Select(f => new FileInfo(f))
                .OrderByDescending(f => f.LastWriteTimeUtc)
                .Select(f => new CsvFileInfo { Name = f.Name, SizeBytes = f.Length, ModifiedUtc = f.LastWriteTimeUtc })
                .ToList()
        };
        model.JuliaMode = _serverMode ? "server" : "process";
        if (!_serverMode)
        {
            model.JuliaOnline = Directory.Exists(_depDir);   // nothing is resident: Julia starts per analysis
        }
        else
        {
            try
            {
                using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(2));
                var r = await _http.CreateClient("julia").GetAsync("/health", cts.Token);
                model.JuliaOnline = r.IsSuccessStatusCode;
            }
            catch { model.JuliaOnline = false; }
        }
        return model;
    }
}
