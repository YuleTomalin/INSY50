using Microsoft.AspNetCore.Authorization;
using System.Globalization;
using System.Text;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using pos.Web.Models;
using pos.Web.Services;

namespace pos.Web.Controllers
{
    [Authorize(Roles = "Admin")]
    public class AdminController : Controller
    {
        private static readonly HashSet<string> AllowedExtensions =
            new(StringComparer.OrdinalIgnoreCase) { ".png", ".jpg", ".jpeg", ".gif", ".webp" };
        private const long MaxFileBytes = 5 * 1024 * 1024; // 5 MB per file

        private readonly string _rootStoragePath;
        private readonly PoS _db;

        public AdminController(IWebHostEnvironment env, PoS db)
        {
            _db = db;
            // Defaults to wwwroot/images so uploaded product images work right away
            _rootStoragePath = Path.GetFullPath(Path.Combine(env.WebRootPath, "images"));
            if (!Directory.Exists(_rootStoragePath))
            {
                Directory.CreateDirectory(_rootStoragePath);
            }
        }

        // GET: /Admin/Index?dir=subfolder
        [HttpGet]
        public IActionResult Index(string dir = "")
        {
            string currentPath = ResolveSafePath(dir);
            if (!Directory.Exists(currentPath))
            {
                Directory.CreateDirectory(currentPath);
            }

            ViewBag.CurrentDir = dir;
            ViewBag.Directories = Directory.GetDirectories(currentPath)
                                           .Select(Path.GetFileName)
                                           .ToList();

            ViewBag.Files = Directory.GetFiles(currentPath)
                                     .Select(f => new FileInfo(f))
                                     .ToList();

            return View();
        }

        // GET: /Admin/ExportCsv?minAgeSeconds=30
        // Exports the transaction log in the exact column order GAIA's Julia side reads:
        //   ID,TransTotAmt,ClientTransTime,ServerTransTime,Date,Step,ClientDone,ServerDone
        // Times are UTC (HH:mm:ss.fff). Only committed transactions older than minAgeSeconds are exported,
        // so reports from the browser have had time to arrive.
        [HttpGet]
        public async Task<IActionResult> ExportCsv(int minAgeSeconds = 30)
        {
            var rows = await TransactionCsv.QueryAsync(_db, minAgeSeconds);
            var name = $"transactions_{DateTime.UtcNow:yyyyMMdd_HHmm}.csv";
            return File(Encoding.UTF8.GetBytes(TransactionCsv.Build(rows)), "text/csv", name);
        }

        // POST: /Admin/UploadFile
        [HttpPost]
        [ValidateAntiForgeryToken]
        [RequestSizeLimit(25 * 1024 * 1024)]
        public async Task<IActionResult> UploadFile(List<IFormFile> files, string dir = "")
        {
            if (files == null || files.Count == 0)
            {
                TempData["Error"] = "Please select at least one file to send.";
                return RedirectToAction(nameof(Index), new { dir });
            }

            string targetDir = ResolveSafePath(dir);
            int uploadedCount = 0;

            foreach (var file in files)
            {
                if (file.Length > 0)
                {
                    string safeFileName = Path.GetFileName(file.FileName);
                    if (!AllowedExtensions.Contains(Path.GetExtension(safeFileName)) || file.Length > MaxFileBytes)
                    {
                        TempData["Error"] = $"'{safeFileName}' rejected: only png/jpg/gif/webp up to 5 MB.";
                        continue;
                    }
                    string destination = Path.Combine(targetDir, safeFileName);

                    using var stream = new FileStream(destination, FileMode.Create);
                    await file.CopyToAsync(stream);
                    uploadedCount++;
                }
            }

            if (uploadedCount > 0)
                TempData["Success"] = $"{uploadedCount} file(s) sent successfully.";
            return RedirectToAction(nameof(Index), new { dir });
        }

        // POST: /Admin/CreateDirectory
        [HttpPost]
        [ValidateAntiForgeryToken]
        public IActionResult CreateDirectory(string folderName, string dir = "")
        {
            if (string.IsNullOrWhiteSpace(folderName))
            {
                TempData["Error"] = "Directory name cannot be empty.";
                return RedirectToAction(nameof(Index), new { dir });
            }

            string parentDir = ResolveSafePath(dir);
            string safeFolderName = Path.GetFileName(folderName.Trim());
            string newFolderPath = Path.Combine(parentDir, safeFolderName);

            if (Directory.Exists(newFolderPath))
            {
                TempData["Error"] = $"Directory '{safeFolderName}' already exists.";
            }
            else
            {
                Directory.CreateDirectory(newFolderPath);
                TempData["Success"] = $"Directory '{safeFolderName}' created.";
            }

            return RedirectToAction(nameof(Index), new { dir });
        }

        // POST: /Admin/DeleteItem
        [HttpPost]
        [ValidateAntiForgeryToken]
        public IActionResult DeleteItem(string targetName, bool isDirectory, string dir = "")
        {
            if (string.IsNullOrWhiteSpace(targetName))
                return RedirectToAction(nameof(Index), new { dir });

            string parentDir = ResolveSafePath(dir);
            string safeName = Path.GetFileName(targetName);
            string fullPath = Path.Combine(parentDir, safeName);

            if (isDirectory && Directory.Exists(fullPath))
            {
                Directory.Delete(fullPath, recursive: true);
                TempData["Success"] = $"Directory '{safeName}' deleted.";
            }
            else if (!isDirectory && System.IO.File.Exists(fullPath))
            {
                System.IO.File.Delete(fullPath);
                TempData["Success"] = $"File '{safeName}' deleted.";
            }

            return RedirectToAction(nameof(Index), new { dir });
        }

        // Blocks path traversal outside wwwroot/images
        private string ResolveSafePath(string relativeDir)
        {
            if (string.IsNullOrWhiteSpace(relativeDir))
                return _rootStoragePath;

            string combined = Path.GetFullPath(Path.Combine(_rootStoragePath, relativeDir));
            bool inside = combined.Equals(_rootStoragePath, StringComparison.OrdinalIgnoreCase) ||
                          combined.StartsWith(_rootStoragePath + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase);
            if (!inside)
            {
                throw new UnauthorizedAccessException("Access outside root storage is denied.");
            }
            return combined;
        }
    }
}