// =====================================================================
// rx_edge_irq65.v - RX falling edge -> one-shot RST 6.5 pulse
//
// RX is synchronized to 25 MHz (idle=1).  A falling edge loads hold_cnt
// with HOLD_TICKS and asserts RST65.  The counter decrements on tick_4
// (160 ns, shared X1/4 enable), so the pulse width is 6.28..6.40 us for
// 40 ticks (phase dependent by at most 3 clocks).
// This removes the separate 1 MHz divider (tick_1m_div25).
// =====================================================================
`timescale 1ns / 1ps

module rx_edge_irq65 (
    input  wire clk,        // 25 MHz CPLD clock
    input  wire rst,        // GSR, active high
    input  wire rx,         // UART RX (idle = 1)
    input  wire tick_4,     // 6.25 MHz enable (1 clk every 4)
    output wire irq_rst65   // to CPU RST65 output
);

    localparam [5:0] HOLD_TICKS = 6'd40; // 6.28..6.40 us (40 * 160 ns)

    reg       rx_s0, rx_s1;
    reg [5:0] hold_cnt;
    reg       irq_q;

    wire rx_fall = rx_s1 & ~rx_s0;

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            rx_s0    <= 1'b1;
            rx_s1    <= 1'b1;
            hold_cnt <= 6'd0;
            irq_q    <= 1'b0;
        end else begin
            rx_s0 <= rx;
            rx_s1 <= rx_s0;

            if (rx_fall) begin
                hold_cnt <= HOLD_TICKS;
                irq_q    <= 1'b1;
            end else if (tick_4 && (hold_cnt != 6'd0)) begin
                hold_cnt <= hold_cnt - 6'd1;
                if (hold_cnt == 6'd1)
                    irq_q <= 1'b0;
            end
        end
    end

    assign irq_rst65 = irq_q;

endmodule
