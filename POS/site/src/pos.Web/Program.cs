using Microsoft.EntityFrameworkCore;
var builder = WebApplication.CreateBuilder(args);

// Add services to the container.
builder.Services.AddControllersWithViews();

// Change the connection string to actual database connection string
builder.Services.AddDbContext<Model.PoS>(options =>
{
    options.UseSqlServer("Server=LAPTOP-M6QCUNPN\\LOCALDB#2A045F8E\\SQLEXPRESS01;Database=INSYDB;Trusted_Connection=true;");
    // Change Server="..." to Host Server
}

var app = builder.Build();

// Configure the HTTP request pipeline.
if (!app.Environment.IsDevelopment())
{
    app.UseExceptionHandler("/Home/Error");
    // The default HSTS value is 30 days. You may want to change this for production scenarios, see https://aka.ms/aspnetcore-hsts.
    app.UseHsts();
}

app.UseHttpsRedirection();
app.UseRouting();

app.UseAuthorization();

app.MapStaticAssets();

app.MapControllerRoute(
    name: "default",
    pattern: "{controller=Home}/{action=Index}/{id?}")
    .WithStaticAssets();


app.Run();