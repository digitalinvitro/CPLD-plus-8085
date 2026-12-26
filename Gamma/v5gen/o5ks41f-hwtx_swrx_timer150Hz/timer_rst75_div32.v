// =====================================================================
// timer_rst75_div32.v — таймер RST 7.5 от метки бита UART TX, делитель 32
//
// Источник — самая медленная регулярная метка в дизайне, baud_tick =
// 4800 Гц (конец каждого бита аппаратного UART TX 4800). 5-битный
// счётчик делит её на 32: на RST75 меандр ≈150 Гц (период
// 32 × 208.32 мкс = 6.66624 мс). Дальнейшее деление (/64, 75 Гц)
// в XC95108-15-PQ100 уже не размещается.
// =====================================================================
`timescale 1ns / 1ps

module timer_rst75_div32 (
    input  wire clk,
    input  wire rst,
    input  wire tick_slow,   // baud_tick 4800 Гц (1 такт 25 МГц)
    output wire rst75
);

    localparam integer DIV_BITS = 5;
    reg [DIV_BITS-1:0] cnt;

    always @(posedge clk or posedge rst) begin
        if (rst)
            cnt <= {DIV_BITS{1'b0}};
        else if (tick_slow)
            cnt <= cnt + 1'b1;
    end

    assign rst75 = cnt[DIV_BITS-1];

endmodule
