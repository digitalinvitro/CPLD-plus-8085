// =====================================================================
// uart_tx_1m -- o5ks3 helper variant (drop-in, extra tick_1m output)
//
// Main difference from the stock uart_tx_1m.v: the "ready / tx_free"
// comparator (shreg == 9'h1FF) is registered in tx_free_q instead of
// being decoded combinationally and inlined into the arbiter and UART
// load logic. ready therefore lags the shift register by one 40 ns clk.
//
// Also exports tick_1m = baud_tick (1 MHz enable) for cpld_timer_rst75
// (RST 7.5 timer); existing instantiations may leave tick_1m unconnected.
//
// Combined with fsm_cpld_plus_8085_o5ks3 in retro_pcld_top (XC95108):
//   stock fsm + stock uart : 100/108 MC, 207/216 FB inputs
//   o5ks3 fsm + stock uart :  98/108 MC, 206/216 FB inputs
//   o5ks3 fsm + this uart  :  97/108 MC, 189/216 FB inputs
//   + cpld_timer_rst75     : 103/108 MC, 197/216 FB inputs
// =====================================================================
`timescale 1ns / 1ps

module uart_tx_1m (
    input  wire       clk,        // 25 MHz CPLD clock
    input  wire       rst,        // reset, active high (GSR)
    input  wire       load,       // load new byte (1 clk strobe)
    input  wire [7:0] din,        // byte from CPU data bus A
    output wire       tx,         // to CH340G RXD
    output wire       ready,      // transmitter idle (IN 04h, D5)
    output wire       tick_1m     // 1 MHz enable (1 clk pulse every 25 clk)
);

    localparam [4:0] BAUD_DIV = 5'd25;   // 25 MHz / 25 = 1.000.000 baud

    reg [8:0] shreg    = 9'h1FF;   // [8:1]=data, [0]=TX; idle = all ones
    reg [4:0] baud_cnt = 5'd0;     // mod-25 bit timer
    reg       tx_free_q = 1'b1;    // registered (shreg == 9'h1FF)

    wire baud_tick = (baud_cnt == BAUD_DIV - 5'd1);
    wire tx_free   = tx_free_q;
    wire load_ok   = tx_free;

    always @(posedge clk or posedge rst) begin
        if (rst) tx_free_q <= 1'b1;
        else     tx_free_q <= (shreg == 9'h1FF);
    end

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            shreg    <= 9'h1FF;   // TX='1' idle, no BREAK
            baud_cnt <= 5'd0;
        end else begin
            baud_cnt <= baud_tick ? 5'd0 : baud_cnt + 5'd1;

            if (load && load_ok) begin
                shreg    <= {din, 1'b0};   // start bit [0]=0, data [8:1]
                baud_cnt <= 5'd0;          // first bit lasts 25 clocks
            end else if (baud_tick) begin
                shreg    <= {1'b1, shreg[8:1]};  // shift right, fill idle '1'
            end
        end
    end

    assign tx      = shreg[0];
    assign ready   = tx_free;
    assign tick_1m = baud_tick;

endmodule
