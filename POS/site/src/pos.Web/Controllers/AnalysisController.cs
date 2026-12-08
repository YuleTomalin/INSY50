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
/// CSV files live in GAIA_DATA_DIR and charts in GAIA_OUT_DIR/plots (both OUTSIDE wwwroot, so they are never public).
/// </summary>
[Authorize(Roles = "Admin")]
public class AnalysisController : Controller
{
    private const long MaxCsvBytes = 50 * 1024 * 1024;
    private static readonly Regex SafeName = new(@"^[A-Za-z0-9._-]+$", RegexOptions.Compiled);
    private static readonly JsonSerializerOptions Json = new() { PropertyNameCaseInsensitive = true };

    private readonly IHttpClientFactory _http;
    private readonly PoS _db;
    private readonly string _dataDir;
    private readonly string _outDir;

    public AnalysisController(IConfiguration cfg, IWebHostEnvironment env, IHttpClientFactory http, PoS db)
    {
        _http = http;
        _db = db;
        // Same variables the Julia side reads. Fallback for local runs: <repo>/POS/res
        var fallback = Path.GetFullPath(Path.Combine(env.ContentRootPath, "..", "..", "..", "res"));
        _dataDir = Path.GetFullPath(cfg["GAIA_DATA_DIR"] ?? Path.Combine(fallback, "data"));
        _outDir = Path.GetFullPath(cfg["GAIA_OUT_DIR"] ?? fallback);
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
            var client = _http.CreateClient("julia");
            using var resp = await client.PostAsJsonAsync("/analyze", payload);
            var text = await resp.Content.ReadAsStringAsync();

            if (resp.IsSuccessStatusCode)
            {
                model.Result = JsonSerializer.Deserialize<AnalysisResult>(text, Json);
            }
            else
            {
                string? err = null;
                try { err = JsonDocument.Parse(text).RootElement.GetProperty("error").GetString(); } catch { }
                model.Error = "Analysis failed: " + (err ?? $"the analysis service answered {(int)resp.StatusCode}.");
            }
        }
        catch (HttpRequestException)
        {
            model.Error = "The Julia analysis service is not reachable. It may still be starting (the first start takes a minute or two), or it is not running.";
        }
        catch (TaskCanceledException)
        {
            model.Error = "The analysis took too long and was stopped. Try a smaller file or range.";
        }
        return View("Index", model);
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

    // GET /Analysis/Plot?run=...&name=dashboard.png  (charts are served only through this admin-only action)
    [HttpGet]
    public IActionResult Plot(string run, string name)
    {
        if (!IsSafe(run) || !IsSafe(name)) return BadRequest();
        var ext = Path.GetExtension(name).ToLowerInvariant();
        if (ext != ".png" && ext != ".pdf") return BadRequest();

        var root = Path.GetFullPath(Path.Combine(_outDir, "plots")) + Path.DirectorySeparatorChar;
        var full = Path.GetFullPath(Path.Combine(_outDir, "plots", run, name));
        if (!full.StartsWith(root, StringComparison.Ordinal) || !System.IO.File.Exists(full)) return NotFound();
        return PhysicalFile(full, ext == ".png" ? "image/png" : "application/pdf");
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
        try
        {
            using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(2));
            var r = await _http.CreateClient("julia").GetAsync("/health", cts.Token);
            model.JuliaOnline = r.IsSuccessStatusCode;
        }
        catch { model.JuliaOnline = false; }
        return model;
    }
}
