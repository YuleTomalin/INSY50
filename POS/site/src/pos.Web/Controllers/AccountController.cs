using System.Security.Claims;
using System.Security.Cryptography;
using System.Text;
using Microsoft.AspNetCore.Authentication;
using Microsoft.AspNetCore.Authentication.Cookies;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.RateLimiting;

namespace pos.Web.Controllers
{
    public class AccountController : Controller
    {
        private readonly IConfiguration _config;
        public AccountController(IConfiguration config) => _config = config;

        [HttpGet, AllowAnonymous]
        public IActionResult Login(string? returnUrl = null)
        {
            ViewBag.ReturnUrl = returnUrl;
            return View();
        }

        // Credentials come from configuration / environment variables (never from source code):
        //   Admin__Username, Admin__Password   (set them in Render's Environment tab)
        // If they are not set, login is disabled (fail closed).
        [HttpPost, AllowAnonymous, ValidateAntiForgeryToken, EnableRateLimiting("login")]
        public async Task<IActionResult> Login(string username, string password, string? returnUrl = null)
        {
            var expectedUser = _config["Admin:Username"];
            var expectedPass = _config["Admin:Password"];

            if (string.IsNullOrEmpty(expectedUser) || string.IsNullOrEmpty(expectedPass))
            {
                ViewBag.Error = "Admin login is not configured on this server.";
                return View();
            }

            bool ok = FixedEq(username ?? "", expectedUser) & FixedEq(password ?? "", expectedPass);
            if (!ok)
            {
                await Task.Delay(500); // slow down guessing
                ViewBag.Error = "Invalid username or password.";
                return View();
            }

            var identity = new ClaimsIdentity(
                new[] { new Claim(ClaimTypes.Name, expectedUser), new Claim(ClaimTypes.Role, "Admin") },
                CookieAuthenticationDefaults.AuthenticationScheme);
            await HttpContext.SignInAsync(CookieAuthenticationDefaults.AuthenticationScheme,
                new ClaimsPrincipal(identity),
                new AuthenticationProperties { IsPersistent = false });

            if (!string.IsNullOrEmpty(returnUrl) && Url.IsLocalUrl(returnUrl))
                return Redirect(returnUrl);
            return RedirectToAction("Index", "Admin");
        }

        [HttpPost, ValidateAntiForgeryToken]
        public async Task<IActionResult> Logout()
        {
            await HttpContext.SignOutAsync(CookieAuthenticationDefaults.AuthenticationScheme);
            return RedirectToAction("Index", "Home");
        }

        [AllowAnonymous]
        public IActionResult Denied() => StatusCode(403);

        // constant-time comparison (hash first so lengths match)
        private static bool FixedEq(string a, string b) =>
            CryptographicOperations.FixedTimeEquals(
                SHA256.HashData(Encoding.UTF8.GetBytes(a)),
                SHA256.HashData(Encoding.UTF8.GetBytes(b)));
    }
}
