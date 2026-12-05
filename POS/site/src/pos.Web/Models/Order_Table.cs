using System.ComponentModel.DataAnnotations.Schema;
namespace pos.Web.Models
{
    public class Order_Table
    {
        private Order_Table() { }
        public int Id { get; set; }
        [Column(TypeName = "varchar(255)")]
        public string Order_ID { get; set; }

        public int Order_Name { get; set; }
        public int TransTotAmt { get; set; }
        public TimeOnly Client_Trans_Time { get; set; }
        public TimeOnly Server_Trans_Time { get; set; }
        public DateOnly Date { get; set; }
        public DateTime Elapsed { get; set; }

        public OrderTable(string order_Id, int order_Name, int transTotAmt, TimeOnly client_Trans_Time, TimeOnly server_Trans_Time, DateOnly date)
        {
            Order_ID = order_Id;
            Order_Name = order_Name;
            TransTotAmt = transTotAmt;
            Client_Trans_Time = client_Trans_Time;
            Server_Trans_Time = server_Trans_Time;
            Date = date;
        }
    }
}