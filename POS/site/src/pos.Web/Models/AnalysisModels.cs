using System.Text.Json.Serialization;

namespace pos.Web.Models;

public class CsvFileInfo
{
    public string Name { get; set; } = "";
    public long SizeBytes { get; set; }
    public DateTime ModifiedUtc { get; set; }
}

/// <summary>What the admin typed into the analysis form. Everything except File is optional.</summary>
public class AnalysisRequest
{
    public string? File { get; set; }
    public int? Lower { get; set; }        // first transaction (Step) to chart
    public int? Upper { get; set; }        // last transaction (Step) to chart
    public string? From { get; set; }      // yyyy-MM-ddTHH:mm  (UTC)
    public string? To { get; set; }
    public double? Threshold { get; set; } // |standardized innovation| above this = anomalous
}

/// <summary>The JSON answer of the Julia service (GAIA's run_analysis).</summary>
public class AnalysisResult
{
    [JsonPropertyName("file")] public string File { get; set; } = "";
    [JsonPropertyName("n_total")] public int NTotal { get; set; }
    [JsonPropertyName("n_selected")] public int NSelected { get; set; }
    [JsonPropertyName("shown")] public int Shown { get; set; }
    [JsonPropertyName("downsampled")] public bool Downsampled { get; set; }
    [JsonPropertyName("first_step")] public int FirstStep { get; set; }
    [JsonPropertyName("last_step")] public int LastStep { get; set; }
    [JsonPropertyName("from")] public string From { get; set; } = "";
    [JsonPropertyName("to")] public string To { get; set; } = "";
    [JsonPropertyName("threshold")] public double Threshold { get; set; }
    [JsonPropertyName("verdict")] public string Verdict { get; set; } = "";
    [JsonPropertyName("counts")] public Dictionary<string, int> Counts { get; set; } = new();
    [JsonPropertyName("latency_ms")] public Dictionary<string, double> LatencyMs { get; set; } = new();
}

public class AnalysisPageModel
{
    public List<CsvFileInfo> Files { get; set; } = new();
    public bool JuliaOnline { get; set; }
    public string JuliaMode { get; set; } = "process";
    public AnalysisRequest Form { get; set; } = new();
    public AnalysisResult? Result { get; set; }
    /// <summary>The Julia answer (summary + chart series) as JSON, embedded in the page for the browser to draw.</summary>
    public string? ResultJson { get; set; }
    public string? Error { get; set; }
}
