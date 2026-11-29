using Microsoft.AspNetCore.Mvc;

namespace pos.Web.Controllers
{
    public class AdminController : Controller
    {
        private readonly string _rootStoragePath;

        public AdminController(IWebHostEnvironment env)
        {
            // Defaults to wwwroot/images so uploaded product images work right away
            _rootStoragePath = Path.Combine(env.WebRootPath, "images");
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

        // POST: /Admin/UploadFile
        [HttpPost]
        [ValidateAntiForgeryToken]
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
                    string destination = Path.Combine(targetDir, safeFileName);

                    using var stream = new FileStream(destination, FileMode.Create);
                    await file.CopyToAsync(stream);
                    uploadedCount++;
                }
            }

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
            if (!combined.StartsWith(_rootStoragePath, StringComparison.OrdinalIgnoreCase))
            {
                throw new UnauthorizedAccessException("Access outside root storage is denied.");
            }
            return combined;
        }
    }
}