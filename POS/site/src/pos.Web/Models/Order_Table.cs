using System.ComponentModel.DataAnnotations;
using System.ComponentModel.DataAnnotations.Schema;

namespace pos.Web.Models
{
    public class OrderTable
    {
        private OrderTable() { }

        public int Id { get; set; }

        [MaxLength(255)]
        public string Order_ID { get; set; } = null!;

        public string Order_Name { get; set; } = null!;

        public int TransTotAmt { get; set; }

        public DateTimeOffset Client_Trans_Time { get; set; }

        public DateTimeOffset Server_Trans_Time { get; set; }

        public DateOnly Date { get; set; }

        public TimeSpan Elapsed { get; set; }

        public OrderTable(
            string order_ID,
            string order_Name,
            int transTotAmt,
            DateTimeOffset client_Trans_Time,
            DateTimeOffset server_Trans_Time,
            DateOnly date)
        {
            Order_ID = order_ID;
            Order_Name = order_Name;
            TransTotAmt = transTotAmt;
            Client_Trans_Time = client_Trans_Time;
            Server_Trans_Time = server_Trans_Time;
            Date = date;

            Elapsed = server_Trans_Time - client_Trans_Time;
        }
    }
}