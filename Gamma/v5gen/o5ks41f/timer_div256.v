//=====================================================================
// timer_div256.v — двухкаскадный 8-битный делитель (1 МГц -> 256 мкс)
// Оптимизирован под Xilinx XC95108 (8 МЦ, 2 PTC, минимум входов UIM).
//=====================================================================
module timer_div256 (
    input  wire clk_1m,    // вход 1 МГц (период 1 мкс, например u_tx/baud_cnt[4])
    input  wire rst,       // асинхронный сброс (активный 1)
    output wire tick_out   // выход 256 мкс (меандр 128/128 мкс на RST75)
);

    // Каскад 1: делитель на 16 (1 мкс -> 16 мкс), 4 МЦ
    reg [3:0] lo_cnt;
    always @(posedge clk_1m or posedge rst) begin
        if (rst)
            lo_cnt <= 4'd0;
        else
            lo_cnt <= lo_cnt + 4'd1;
    end

    // Запрет объединения в 8-битный перенос при синтезе XST
    (* keep = "TRUE" *) wire clk_16u = lo_cnt[3];

    // Каскад 2: делитель на 16 (16 мкс -> 256 мкс), 4 МЦ
    // Срабатывает по спаду lo_cnt[3] (в момент перехода lo_cnt 15 -> 0)
    reg [4:0] hi_cnt;
    always @(negedge clk_16u or posedge rst) begin
        if (rst)
            hi_cnt <= 5'd0;
        else
            hi_cnt <= hi_cnt + 5'd1;
    end

    assign tick_out = hi_cnt[4];

endmodule
