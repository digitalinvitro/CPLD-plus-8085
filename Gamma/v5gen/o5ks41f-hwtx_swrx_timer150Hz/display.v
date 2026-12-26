module cpld_display_7seg (
    input  wire       CLK,          // Тактовая частота 25 МГц
    input  wire       RESET_N,      // Сброс (активный 0)

    // Внутренняя шина портов от арбитра
    input  wire SEG_SEL,            // 01H (сегменты) 
    input  wire DIG_SEL,            // 02H (разряды)
    input  wire [7:0] PORT_WR_DATA, // Байт данных от CPU
    input  wire       PORT_WR_STB,  // Строб записи (1 такт CLK)

    // Физические выводы индикатора
    output wire [7:0] seg,          // a..g, dp (активный 0)
    output wire [3:0] dig           // Разряды 0..3 на базы PNP КТ502А (активный 0)
);

    reg [7:0] reg_seg; // Регистр порта 01H
    reg [3:0] reg_dig; // Регистр порта 02H

    always @(posedge CLK or negedge RESET_N) begin
        if (!RESET_N) begin
            reg_seg <= 8'hFF; // После сброса все сегменты погашены (1)
            reg_dig <= 4'hF;  // После сброса все разряды выключены (0 -> после инверсии 1)
        end else if (PORT_WR_STB) begin
            if (SEG_SEL) reg_seg <= PORT_WR_DATA;      // OUT 01H
            if (DIG_SEL) reg_dig <= PORT_WR_DATA[3:0]; // OUT 02H
        end
    end

    // Вывод на пины с учетом схемотехники (общий анод + PNP КТ502А):
    assign seg = reg_seg;   // 0 зажигает сегмент
    assign dig = reg_dig;  // 1 в регистре -> 0 на базу КТ502А -> открывает ключ разряда

endmodule
