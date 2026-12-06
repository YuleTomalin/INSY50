using Microsoft.EntityFrameworkCore;

namespace pos.Web.Models
{
    public class PoS : DbContext
    {
        public DbSet<OrderTable> Orders { get; set; }

        public PoS(DbContextOptions<PoS> options)
            : base(options)
        {
        }
    }
}