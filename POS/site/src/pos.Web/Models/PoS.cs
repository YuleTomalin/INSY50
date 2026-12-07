using Microsoft.EntityFrameworkCore;

namespace pos.Web.Models
{
    public class PoS : DbContext
    {
        public DbSet<OrderTable> Orders { get; set; }
        public DbSet<TransactionLog> Transactions { get; set; }

        public PoS(DbContextOptions<PoS> options)
            : base(options)
        {
        }

        protected override void OnModelCreating(ModelBuilder modelBuilder)
        {
            modelBuilder.Entity<TransactionLog>().HasIndex(t => t.ClientOrderId).IsUnique();
            modelBuilder.Entity<TransactionLog>().Property(t => t.TransTotAmt).HasPrecision(12, 2);
        }
    }
}
