`timescale 1ns / 1ps

module cpld_display_7seg (
    input  wire       CLK,          // Тактовая частота 25 МГц
    input  wire       RESET_N,      // Сброс (активный 0)

    // Внутренняя шина портов от арбитра (унарные линии A0 и A1)
    input  wire       SHIFT_SEL,    // OUT 01h (A0=1): сдвиг 1 бита через DATA_BIT (D7)
    input  wire       BLANK_SEL,    // OUT 02h (A1=1): сброс цепочки в '1' (гашение дисплея)
    input  wire       DATA_BIT,     // Бит D7 шины данных от CPU
    input  wire       PORT_WR_STB,  // Строб записи (1 такт CLK по переднему фронту CLKOUT в S_WRITE_IO)

    // Физические выводы индикатора и выход разрешения для колонок клавиатуры
    output wire [7:0] seg,          // a..g, dp (активный 0)
    output wire [3:0] dig,          // Разряды 0..3 на базы PNP КТ502А (активный 0)
    output wire       disp_active   // 1 = сдвиг завершён (маркерный '0' дошёл до конца), 0 = гашение
);

    // 13-битный сдвиговый регистр:
    // [12]    - триггер гашения (blank_ff): 1 = индикатор погашен, 0 = индикатор разрешён
    // [11:4]  - сегменты seg[7:0]
    // [3:0]   - разряды dig[3:0]
    reg [12:0] shift_reg;

    always @(posedge CLK or negedge RESET_N) begin
        if (!RESET_N) begin
            shift_reg <= 13'h1FFF; // После сброса все триггеры в '1' (дисплей погашен)
        end else if (PORT_WR_STB) begin
            if (BLANK_SEL) begin
                // OUT 02h: гасим дисплей, устанавливая все 13 триггеров в '1'
                shift_reg <= 13'h1FFF;
            end else if (SHIFT_SEL) begin
                // OUT 01h: вдвигаем очередной бит с линии D7 (сначала маркерный '0', затем 12 бит данных)
                shift_reg <= {shift_reg[11:0], DATA_BIT};
            end
        end
    end

    wire blank_ff = shift_reg[12];
    assign disp_active = ~blank_ff;

    // Сегменты выдаются напрямую (при погашенных разрядах dig ток через них не течёт)
    assign seg = shift_reg[11:4];

    // Разряды dig[3:0] имеют активный '0'; пока blank_ff == 1, принудительно держим '1' (закрыты)
    assign dig = blank_ff ? 4'hF : shift_reg[3:0];

endmodule
