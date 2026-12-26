// =====================================================================
// uart_tx_4800.v - hardware UART TX 8N1, 4800 baud (XC95108 area build)
//
// Clock: 25 MHz CPLD clk.  The existing X1 divider (t0_q/x1_q) provides
// a one-clk enable every 4 clocks (6.25 MHz) on tick_4.
// 1302 * 4 = 5208 clocks per bit = 208.32 us (4800.307 baud,
// +0.0064 %).  This keeps the 25 MHz global clock for all FFs.
//
// Resources: baud_cnt[10:0] (11) + shreg[9:0] (10) = 21 FFs.
//   baud_cnt counts tick_4 pulses 0..1301.
//   shreg[0] = TX bit, [9] = stop bit, [8:1] = data.
//   load && ready: shreg <= {1'b1, din, 1'b0}; baud_cnt <= 0.
//   Every baud_tick: shift right, fill with 0.
//   ready = ~|shreg: high only after the full 10-bit frame (including
//   the full stop bit).  Idle: shreg=0, ready=1, TX=1.
//   baud_tick = one-clk pulse every 1302 tick_4 (4800 Hz) for RST75.
// =====================================================================
`timescale 1ns / 1ps

module uart_tx_4800 (
    input  wire       clk,          // 25 MHz
    input  wire       rst,          // GSR, active high
    input  wire       tick_4,       // 6.25 MHz enable (1 clk every 4)
    input  wire       load,         // port write strobe OUT 08h
    input  wire [7:0] din,          // data byte from A
    output wire       tx,           // TX -> CH340G.RXD (idle=1)
    output wire       ready,        // TX ready (IN 04h, D5)
    output wire       baud_tick     // 4800 Hz enable (1 clk)
);

    localparam [10:0] BAUD_LAST = 11'd1301; // 1302 * 4 = 5208 clk

    reg [10:0] baud_cnt = 11'd0;
    reg [9:0]  shreg    = 10'b0;

    wire tick     = tick_4 && (baud_cnt == BAUD_LAST);
    wire upper_z  = ~|shreg[9:1];
    wire ready_i  = ~|shreg;

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            baud_cnt <= 11'd0;
            shreg    <= 10'b0;
        end else begin
            if (load && ready_i) begin
                baud_cnt <= 11'd0;
                shreg    <= {1'b1, din, 1'b0};
            end else if (tick_4) begin
                if (baud_cnt == BAUD_LAST) begin
                    baud_cnt <= 11'd0;
                    shreg    <= {1'b0, shreg[9:1]};
                end else begin
                    baud_cnt <= baud_cnt + 11'd1;
                end
            end
        end
    end

    assign tx        = shreg[0] | upper_z;
    assign ready     = ready_i;
    assign baud_tick = tick;

endmodule
