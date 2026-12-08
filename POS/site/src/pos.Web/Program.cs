using System.Threading.RateLimiting;
using Microsoft.AspNetCore.Authentication.Cookies;
using Microsoft.AspNetCore.HttpOverrides;
using Microsoft.EntityFrameworkCore;
using pos.Web.Models;
var builder = WebApplication.CreateBuilder(args);

// Add services to the container.
builder.Services.AddControllersWithViews();

// Julia analysis service (runs in the same container, loopback only)
builder.Services.AddHttpClient("julia", client =>
{
    client.BaseAddress = new Uri(builder.Configuration["GAIA_JULIA_URL"] ?? "http://127.0.0.1:5050");
    client.Timeout = TimeSpan.FromMinutes(3);
});

// Admin authentication (cookie). Credentials: Admin__Username / Admin__Password environment variables.
builder.Services.AddAuthentication(CookieAuthenticationDefaults.AuthenticationScheme)
    .AddCookie(o =>
    {
        o.LoginPath = "/Account/Login";
        o.AccessDeniedPath = "/Account/Denied";
        o.Cookie.HttpOnly = true;
        o.Cookie.SameSite = SameSiteMode.Strict;
        o.Cookie.SecurePolicy = CookieSecurePolicy.SameAsRequest; // https behind the proxy via forwarded headers
        o.ExpireTimeSpan = TimeSpan.FromHours(2);
        o.SlidingExpiration = true;
    });
builder.Services.AddAuthorization();

// Limit login attempts: 5 per minute per IP
builder.Services.AddRateLimiter(o =>
{
    o.RejectionStatusCode = StatusCodes.Status429TooManyRequests;
    o.AddPolicy("login", ctx => RateLimitPartition.GetFixedWindowLimiter(
        ctx.Connection.RemoteIpAddress?.ToString() ?? "unknown",
        _ => new FixedWindowRateLimiterOptions { PermitLimit = 5, Window = TimeSpan.FromMinutes(1) }));
});

// Render (and most hosts) terminate TLS at a proxy
builder.Services.Configure<ForwardedHeadersOptions>(o =>
{
    o.ForwardedHeaders = ForwardedHeaders.XForwardedFor | ForwardedHeaders.XForwardedProto;
    o.KnownIPNetworks.Clear();
    o.KnownProxies.Clear();
});

// Change the connection string to actual database connection string
builder.Services.AddDbContext<PoS>(options =>
    options.UseNpgsql(
        NormalizeConnectionString(builder.Configuration.GetConnectionString("DefaultConnection"))
    ));

var app = builder.Build();

// Create the tables on first start (no migrations yet). Failure is logged, not fatal.
using (var scope = app.Services.CreateScope())
{
    try { scope.ServiceProvider.GetRequiredService<PoS>().Database.EnsureCreated(); }
    catch (Exception ex) { app.Logger.LogError(ex, "Database initialisation failed (is ConnectionStrings__DefaultConnection set?)"); }
}

app.UseForwardedHeaders();

// Configure the HTTP request pipeline.
if (!app.Environment.IsDevelopment())
{
    app.UseExceptionHandler("/Home/Error");
    // The default HSTS value is 30 days. You may want to change this for production scenarios, see https://aka.ms/aspnetcore-hsts.
    app.UseHsts();
}

app.UseHttpsRedirection();
app.UseRouting();

app.UseRateLimiter();
app.UseAuthentication();
app.UseAuthorization();

app.MapStaticAssets();

app.MapControllerRoute(
    name: "default",
    pattern: "{controller=Home}/{action=Index}/{id?}")
    .WithStaticAssets();


app.Run();

// Render gives a postgres://user:pass@host:port/db URL; Npgsql wants key=value pairs.
static string? NormalizeConnectionString(string? cs)
{
    if (string.IsNullOrWhiteSpace(cs) ||
        !(cs.StartsWith("postgres://") || cs.StartsWith("postgresql://"))) return cs;
    var u = new Uri(cs);
    var ui = u.UserInfo.Split(':', 2);
    var pass = ui.Length > 1 ? Uri.UnescapeDataString(ui[1]) : "";
    return $"Host={u.Host};Port={(u.Port > 0 ? u.Port : 5432)};Database={u.AbsolutePath.TrimStart('/')};" +
           $"Username={Uri.UnescapeDataString(ui[0])};Password={pass};SSL Mode=Require;Trust Server Certificate=true";
}
