// =====================================================================
// tb_o4.v — универсальная симуляция вариантов R/o2/o4a/o4b
// (дисплей + клавиатура + ОЗУ/ДМА через исполнитель ЦП ВМ85А v4).
//
// Отличия от tb_cpld8085.v:
//   - мониторы дисплея/клавиатуры по ПИНАМ (без иерархии внутрь DUT) -
//     подходят всем вариантам дизайна;
//   - модель матрицы клавиатуры 4x5 с подтяжками строк к GND (R21-R25):
//     строка = '1' только если в её колонке есть нажатая клавиша и
//     колонка col[c] выдает '1';
//   - рекордер IN 04h: каждая_IO-чтение проверяется против матрицы
//     (транспорт строк на шину AD) и, для режима KB_MERGED (o4b),
//     против правила col[i] = ~dig[i];
//   - вердикты: SRAM-записи, окна /WE, кол-загейки, клавиатура.
//
// Режимы компиляции:
//   -DKB_MERGED : колонки от разрядов дисплея (o4b)
//   (без него: колонки от reg_kbcol - R/o2/o4a, иерархическая проверка)
// =====================================================================
`timescale 1ns/1ps

module tb;
    reg cpld_clk = 0;
    always #20 cpld_clk = ~cpld_clk;            // 25 МГц (LTC6905 /4)

    wire X1, X2;
    reg  clkout_r = 0;
    always @(posedge X1) clkout_r <= ~clkout_r; // ЦП: CLK OUT = X1/2

    // ---- шины платы ----
    wire [7:0] busA, busD;
    reg   ALE = 0, WRn = 1, RDn = 1, IOM = 1;
    reg [7:0]  cpu_a_out  = 8'hFF;
    reg [7:0]  cpu_a_weak = 8'h00;
    reg        cpu_drive  = 0;
    reg [6:0]  ah8_14    = 7'b0000000;
    reg        A15       = 0;
    reg        S0r = 0, S1r = 0, RSTOUT = 0, INTAn = 1, HLDA = 0;
    wire       RX = 1'b1;
    wire       SND;
    reg        SOD_cpu = 1'bz;
    wire col0, col1, col2, col3;
    wire [7:0] seg; wire [3:0] dig;

    localparam T_CONF = 1500;
    reg  cpld_rst = 1'b1;
    initial begin #T_CONF; cpld_rst = 1'b0; end
    wire dut_reset;
    wire cpu_rst = !dut_reset;

    initial begin
        dut.t0_q = 1'b0; dut.x1_q = 1'b0; dut.x2_q = 1'b0;
    end

    wire [6:0] ah_net;
    wire a15_net;
    assign (strong1, strong0) ah_net  = ah8_14;
    assign (strong1, strong0) a15_net = A15;

    wire csr_n, oer_n, cs_n, oe_n, we_n, cs1, hold_w;

    retro_pcld_top dut(
        .cpld_clk(cpld_clk), .cpld_rst(cpld_rst),
        .ALE(ALE), .WRn(WRn), .RDn(RDn), .IOM(IOM), .A15(a15_net),
        .A(busA), .D(busD),
        .CSr_n(csr_n), .OEr_n(oer_n), .CS_n(cs_n), .OE_n(oe_n), .WE_n(we_n),
        .CS1(cs1), .X1(X1), .READY(), .RESET_IN(dut_reset),
        .RST75(), .SID(RX), .TX(), .seg(seg), .dig(dig), .SND(SND),
        .X2(X2), .RSTOUT(RSTOUT), .SOD(SOD_cpu), .INTAn(INTAn),
        .HLDA(HLDA), .HOLD(hold_w), .CLKOUT(clkout_r), .S0(S0r), .S1(S1r),
        .AH8(ah_net[0]), .AH9(ah_net[1]), .AH10(ah_net[2]), .AH11(ah_net[3]),
        .AH12(ah_net[4]), .AH13(ah_net[5]), .AH14(ah_net[6]),
        .RX(RX), .col0(col0), .col1(col1), .col2(col2), .col3(col3),
        .row0(row0), .row1(row1), .row2(row2), .row3(row3), .row4(row4)
    );

    assign (strong1, strong0) busA = cpu_drive ? cpu_a_out : 8'hZZ;
    assign (weak1, weak0) busA = cpu_drive ? 8'hZZ : cpu_a_weak;
    always @(busA)
        if (cpu_drive && dut.cpu_ad_oe)
            $display("[%0t] AD-КОНФЛИКТ: CPLD ведёт AD vs данные ЦП %h", $time, cpu_a_out);

    // ---- flash, банк 0 ----
    reg [7:0] fmem [0:65535];
    wire fce = !csr_n, foe = !oer_n;
    wire [18:0] faddr = {3'b000, a15_net, ah_net, busA};
    reg  [7:0] fdata;
    always @(*) fdata = fmem[faddr[15:0]];
    assign #55 busD = (fce && foe) ? fdata : 8'hZZ;

    // ---- SRAM 64Kx8 ----
    reg [7:0] smem [0:65535];
    wire sce = !cs_n, soe = !oe_n, swe = !we_n;
    wire [15:0] saddr = {a15_net, ah_net, busA};
    reg  [7:0] sdata;
    reg    win_bad = 1'b0;
    integer sram_win_err = 0;
    time we_fall_t = 0;
    always @(posedge swe) we_fall_t = $time;
    always @(*) sdata = smem[saddr];
    assign #55 busD = (sce && soe && !swe) ? sdata : 8'hZZ;
    wire d_strong = (fce && foe) | (sce && soe && !swe) | dut.in_mem_wr;
    reg [7:0] d_charge = 8'h00;
    always @(busD or fce or foe or sce or soe or swe or dut.in_mem_wr)
        if (d_strong && (^busD !== 1'bx)) d_charge <= busD;
    assign (weak1, weak0) busD = d_strong ? 8'hZZ : d_charge;
    integer sram_writes = 0;
    always @(negedge swe)
        if (sce) begin
            if (^saddr === 1'bx) begin
                $display("[%0t] *** SRAM WRITE: АДРЕС=X (бой на A-шине!) data=%h", $time, busD);
            end else if ((`TWP_REQ > 0) && (($time - we_fall_t) < `TWP_REQ)) begin
                $display("[%0t] *** SRAM WRITE НЕ СОВЕРШЁН (tWP=%0t пс < %0d нс) addr=%05h data=%02h",
                         $time, $time - we_fall_t, `TWP_REQ, saddr, busD);
            end else begin
                smem[saddr] <= busD;
                sram_writes = sram_writes + 1;
            end
        end
    always @(negedge swe) win_bad <= 1'b0;
    always @(saddr or sce or swe)
        if (sce && swe && !win_bad && (^saddr === 1'bx)) begin
            win_bad   <= 1'b1;
            sram_win_err = sram_win_err + 1;
            $display("[%0t] *** ОЗУ: АДРЕС НЕСТАБИЛЕН (X) В ОКНЕ /WE", $time);
        end

    // =================================================================
    // МОДЕЛЬ КЛАВИАТУРЫ 4x5: строки с подтяжкой к GND, клавиша замыкает
    // col[c] на row[r]. keyrow[r][c]=1 -> нажата. Без функций с
    // константными аргументами (ловушка Verilog - замороженные строки).
    // =================================================================
    reg [3:0] keyrow [0:4];
    integer ki;
    initial for (ki = 0; ki < 5; ki = ki + 1) keyrow[ki] = 4'h0;

    wire c0a = (col0 === 1'b1), c1a = (col1 === 1'b1),
         c2a = (col2 === 1'b1), c3a = (col3 === 1'b1);
    wire row0 = (keyrow[0][0] && c0a) || (keyrow[0][1] && c1a) ||
                (keyrow[0][2] && c2a) || (keyrow[0][3] && c3a);
    wire row1 = (keyrow[1][0] && c0a) || (keyrow[1][1] && c1a) ||
                (keyrow[1][2] && c2a) || (keyrow[1][3] && c3a);
    wire row2 = (keyrow[2][0] && c0a) || (keyrow[2][1] && c1a) ||
                (keyrow[2][2] && c2a) || (keyrow[2][3] && c3a);
    wire row3 = (keyrow[3][0] && c0a) || (keyrow[3][1] && c1a) ||
                (keyrow[3][2] && c2a) || (keyrow[3][3] && c3a);
    wire row4 = (keyrow[4][0] && c0a) || (keyrow[4][1] && c1a) ||
                (keyrow[4][2] && c2a) || (keyrow[4][3] && c3a);

    task kpress(input integer c, input integer r);
        begin keyrow[r][c] = 1'b1;
              $display("[%0t] КЛАВИАТУРА: нажата K(col=%0d,row=%0d)", $time, c, r); end
    endtask
    task krelease(input integer c, input integer r);
        begin keyrow[r][c] = 1'b0;
              $display("[%0t] КЛАВИАТУРА: отпущена K(col=%0d,row=%0d)", $time, c, r); end
    endtask

    // Сценарий: K(2,3) до старта ЦП; K(0,4) на 1.0 мс; отпуск K(2,3) на 1.8 мс
    initial begin
        #1 kpress(2, 3);
        #999999; kpress(0, 4);
        #800000; krelease(2, 3);
    end

    // =================================================================
    // МОНИТОРЫ: дисплея (пины), колонок (по режиму), IN 04h, SND
    // =================================================================
    reg [7:0] last_seg = 8'hxx; reg [3:0] last_dig = 4'hx;
    integer disp_events = 0;
    integer kb_reads = 0, kb_ok = 0, kb_err = 0, col_err = 0;
    integer snd_events = 0;
    reg last_snd = 1'bx;
    reg in_prev = 0;
    integer in_delay = 0;
    reg first_activity = 0;

    function [4:0] exp_rows;
        input [3:0] kbcol;   // активная колонка (one-hot, 0 = нет)
        integer r;
        begin
            exp_rows = 5'b00000;
            for (r = 0; r < 5; r = r + 1)
                if (kbcol[0] && keyrow[r][0]) exp_rows[r] = 1'b1;
                else if (kbcol[1] && keyrow[r][1]) exp_rows[r] = 1'b1;
                else if (kbcol[2] && keyrow[r][2]) exp_rows[r] = 1'b1;
                else if (kbcol[3] && keyrow[r][3]) exp_rows[r] = 1'b1;
        end
    endfunction

    always @(posedge cpld_clk) begin
        // дисплей: события по пинам
        if ({seg, dig} !== {last_seg, last_dig} && first_activity) begin
            disp_events = disp_events + 1;
            if (disp_events <= 16)
                $display("[%0t] ИНДИКАТОР: seg=%h dig=%b", $time, seg, dig);
            last_seg = seg; last_dig = dig;
        end
        if ({seg, dig} !== {last_seg, last_dig}) begin
            last_seg = seg; last_dig = dig;
        end

        // SND: события по пину
        if (SND !== last_snd && first_activity) begin
            snd_events = snd_events + 1;
            if (snd_events <= 8)
                $display("[%0t] SND: %b", $time, SND);
            last_snd = SND;
        end
        if (SND !== last_snd) last_snd = SND;

        // колонки: контроль по режиму
        if (first_activity) begin
`ifdef KB_MERGED
            // o4b: col[i]='1' <=> dig[i]=0; иначе Z
            if ((dig[0] === 1'b0) !== (col0 === 1'b1) ||
                (dig[1] === 1'b0) !== (col1 === 1'b1) ||
                (dig[2] === 1'b0) !== (col2 === 1'b1) ||
                (dig[3] === 1'b0) !== (col3 === 1'b1))
                col_err = col_err + 1;
`else
            // R/o2/o4a: col[i]='1' <=> reg_kbcol[i]=1
            if ((dut.reg_kbcol[0] === 1'b1) !== (col0 === 1'b1) ||
                (dut.reg_kbcol[1] === 1'b1) !== (col1 === 1'b1) ||
                (dut.reg_kbcol[2] === 1'b1) !== (col2 === 1'b1) ||
                (dut.reg_kbcol[3] === 1'b1) !== (col3 === 1'b1))
                col_err = col_err + 1;
`endif
        end

        // рекордер IO-чтений: RDn низок + IOM высок = цикл IN.
        // Сэмпл откладываем на 8 тактов 25 МГц (+320 нс): CPLD начинает
        // вести шину A только через ~120-160 нс после спада RDn (детекция
        // rd_fall), раньше на шине слабый заряд адреса порта.
        if (RDn === 1'b0 && IOM === 1'b1) begin
            if (!in_prev && in_delay == 0) in_delay = 8;
            in_prev = 1;
        end else begin
            in_prev = 0;
            in_delay = 0;
        end
        if (in_delay > 0) begin
            in_delay = in_delay - 1;
            if (in_delay == 0 && RDn === 1'b0 && IOM === 1'b1) begin
                kb_reads = kb_reads + 1;
            begin : kb_check
                reg [3:0] act_col;
                reg [4:0] expv;
                act_col = 4'b0000;
`ifdef KB_MERGED
                // колонка скана = горящий разряд
                if (dig === 4'b1110) act_col = 4'b0001;
                else if (dig === 4'b1101) act_col = 4'b0010;
                else if (dig === 4'b1011) act_col = 4'b0100;
                else if (dig === 4'b0111) act_col = 4'b1000;
                expv = exp_rows(act_col);
                if (busA[4:0] === expv) begin
                    kb_ok = kb_ok + 1;
                    if (kb_ok <= 10)
                        $display("[%0t] IN 04h ОК: D4..D0=%b (разряд %b, col=%b)",
                                 $time, busA[4:0], dig, act_col);
                end else begin
                    kb_err = kb_err + 1;
                    $display("[%0t] *** IN 04h ОШИБКА: D4..D0=%b, ожидалось %b (dig=%b col=%b)",
                             $time, busA[4:0], expv, dig, act_col);
                end
`else
                expv = exp_rows(dut.reg_kbcol);
                if (busA[4:0] === expv) begin
                    kb_ok = kb_ok + 1;
                    if (kb_ok <= 6)
                        $display("[%0t] IN 04h ОК: D4..D0=%b (kbcol=%b)",
                                 $time, busA[4:0], dut.reg_kbcol);
                end else begin
                    kb_err = kb_err + 1;
                    $display("[%0t] *** IN 04h ОШИБКА: D4..D0=%b, ожидалось %b (kbcol=%b)",
                             $time, busA[4:0], expv, dut.reg_kbcol);
                end
`endif
            end
        end
        end

        if (dut.state !== 0) first_activity = 1;
    end

    // ---- ИТОГИ ----
    initial begin
        #(`STOP - 1000);
        $display("");
        $display("============ ИТОГИ СИМУЛЯЦИИ ============");
        $display("SRAM записей (ОЗУ/ДМА)        : %0d (ошибок окна /WE: %0d)", sram_writes, sram_win_err);
        $display("Событий индикатора (seg/dig)  : %0d", disp_events);
        $display("Событий SND                   : %0d", snd_events);
        $display("Ошибок гейтинга колонок       : %0d", col_err);
        $display("IN 04h: чтений %0d, верных %0d, ОШИБОК %0d", kb_reads, kb_ok, kb_err);
        if ((sram_writes > 0 || kb_reads > 0) && sram_win_err == 0 && kb_err == 0 && col_err == 0)
            $display("ВЕРДИКТ: PASS (проверенные блоки: ОЗУ/ДМА, дисплей, клавиатура)");
        else
            $display("ВЕРДИКТ: FAIL (см. ошибки выше)");
        $display("=========================================");
        $finish;
    end

`include "tb_exec_v4.vh"
endmodule
