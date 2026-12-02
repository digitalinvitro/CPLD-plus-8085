// =====================================================================
// tb_v4_stage1.v — ТЕСТ ДИСПЛЕЯ И КЛАВИАТУРЫ v4 stage1
//
// Проверяет экспериментальный дизайн Gamma/v4gen/test_cpld_8085_v4_stage1.v:
//   1) число сдвигов дисплея за один OUT (строб port_wr_stb);
//   2) корректность посадки 13-битных кадров на границах цифр;
//   3) фантомы переходного окна при смене цифры (duty BLANK/CLEAN/GHOST);
//   4) скан клавиатуры 4x5 через ~dig[i] (IN 04h) при активной цифре и
//      при погашенном дисплее;
//   5) совпадение col[3:0] с (disp_active && ~dig[i]);
//   6) тайминги: период OUT, время кадра, частота обновления,
//      задержка строба от спада /WR.
//
// Исполнитель ЦП ВМ85А v4 (scripts/cpld8085/tb_exec_v4.vh) включается
// внутрь модуля. Модель клавиатуры: колонки = пины col CPLD, строки с
// подтяжкой к GND (R21-R25 по UCF), клавиша замыкает колонку на строку.
//
// Режимы (дефайн при компиляции):
//   -DV4_MODE_STROBE : программа A (prog_v4_strobe.memh)
//   -DV4_MODE_FRAME  : программа B (prog_v4_naive.memh)
//   -DV4_MODE_KB     : программа C (prog_v4_clean.memh)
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

    // ---- конфигурация/GSR ----
    localparam T_CONF = 1500;
    reg  cpld_rst = 1'b1;
    initial begin #T_CONF; cpld_rst = 1'b0; end
    wire dut_reset;
    wire cpu_rst = !dut_reset;

    initial begin                               // поведенческая сим: без X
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

    // ---- шина A: ЦП сильный + слабый заряд ----
    assign (strong1, strong0) busA = cpu_drive ? cpu_a_out : 8'hZZ;
    assign (weak1, weak0) busA = cpu_drive ? 8'hZZ : cpu_a_weak;
    always @(busA)
        if (cpu_drive && dut.cpu_ad_oe)
            $display("[%0t] AD-КОНФЛИКТ: CPLD ведёт AD vs данные ЦП %h", $time, cpu_a_out);

    // ---- flash (банк 0) ----
    reg [7:0] fmem [0:65535];
    wire fce = !csr_n, foe = !oer_n;
    wire [18:0] faddr = {3'b000, a15_net, ah_net, busA};
    reg  [7:0] fdata;
    always @(*) fdata = fmem[faddr[15:0]];
    assign #55 busD = (fce && foe) ? fdata : 8'hZZ;

    // ---- SRAM ----
    reg [7:0] smem [0:65535];
    wire sce = !cs_n, soe = !oe_n, swe = !we_n;
    wire [15:0] saddr = {a15_net, ah_net, busA};
    reg  [7:0] sdata;
    always @(*) sdata = smem[saddr];
    assign #55 busD = (sce && soe && !swe) ? sdata : 8'hZZ;
    wire d_strong = (fce && foe) | (sce && soe && !swe) | dut.in_mem_wr;
    reg [7:0] d_charge = 8'h00;
    always @(busD or fce or foe or sce or soe or swe or dut.in_mem_wr)
        if (d_strong && (^busD !== 1'bx)) d_charge <= busD;
    assign (weak1, weak0) busD = d_strong ? 8'hZZ : d_charge;
    always @(negedge swe)
        if (sce) smem[saddr] <= busD;

`ifdef V4VCD
    initial begin
        $dumpfile("work/v4_stage1.vcd");
        $dumpvars(0, tb);
    end
`endif

    // МОДЕЛЬ КЛАВИАТУРЫ 4x5: col = пины CPLD (1 = активна), строка
    // подтянута к GND; нажатая клавиша ведёт строку в '1'.
    // ВАЖНО: без функции с константными аргументами - continuous assign
    // с константами не имеет чувствительности и "замерзает" (ловушка
    // Verilog, из-за которой строки были мёртвы в первой версии TB).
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

    // Сценарий нажатий: K(2,3) ещё ДО старта ЦП; K(0,4) на 1.0 мс;
    // отпускание K(2,3) на 1.8 мс.
    initial begin
        #1 kpress(2, 3);
        #999999; kpress(0, 4);
        #800000; krelease(2, 3);
    end

    reg kb_rec_pending = 0;
    integer col_err = 0;
    reg first_io_seen = 0;
    reg [12:0] final_reg;

    // =================================================================
    // МОНИТОРЫ ДИСПЛЕЯ/СТРОБА/КЛАВИАТУРЫ
    // Состояния FSM (compact-кодирование v4 stage1):
    //   S_WAIT_ALE=0 S_READ_MEM=1 S_READ_IO=2 S_WRITE_IO=3 S_WRITE_MEM=4
    // =================================================================
    localparam ST_WAIT_ALE  = 4'd0,
               ST_READ_IO   = 4'd2,
               ST_WRITE_IO  = 4'd3;

    integer io_writes   = 0;      // входов в S_WRITE_IO (= IO-записей CPU)
    integer shifts      = 0;      // сдвигов цепочки (port_wr_stb)
    integer frame_pass  = 0, frame_fail = 0;
    integer block_cnt   = 0;      // OUT 01h в текущем блоке цифры
    integer frame_idx   = 0;
    reg     frame_idx_set = 0;
    integer frame_chk_idx = 0;
    integer frame_chk_timer = 0;
    integer blanks_seen = 0;
    time    last_blank_t = 0, last_io_t = 0, wr_fall_t = 0, last_loop_t = 0;
    realtime digit_cycle_sum = 0, loop_sum = 0;
    integer digit_cycle_n = 0, loop_n = 0;
    integer verbose = 1;

    // duty-монитор (после первой IO-записи)
    integer d_blank = 0, d_clean = 0, d_ghost = 0, d_dark = 0;
    reg [3:0] last_dig_s = 4'hF; reg [7:0] last_seg_s = 8'hFF;
    integer frame_changes = 0;
    integer ghost_prints = 0;

    // клавиатура: журнал IN 04h
    integer kb_reads = 0, kb_ok = 0, kb_err = 0;
    reg kb_first_seen = 0;

    function [3:0] zeros_in;
        input [3:0] v;
        begin
            case (v)
                4'b1110, 4'b1101, 4'b1011, 4'b0111: zeros_in = 4'd1;
                default: zeros_in = (v == 4'b1111) ? 4'd0 : 4'd2;
            endcase
        end
    endfunction

    // ожидаемые кадры: (маркер 0 << 12) | (seg << 4) | dig
    function [12:0] exp_frame;
        input integer idx;
        case (idx)
            0: exp_frame = 13'h0C0E;   // '0', dig0
            1: exp_frame = 13'h0F9D;   // '1', dig1
            2: exp_frame = 13'h0A4B;   // '2', dig2
            3: exp_frame = 13'h0B07;   // '3', dig3
        endcase
    endfunction

    // спад /WR (реальный, модель ЦП)
    always @(negedge WRn) wr_fall_t = $time;

    // ---- главный мониторовский блок: каждый такт 25 МГц ----
    reg [3:0] st_prev = 4'd0;
    always @(posedge cpld_clk) begin
        if (dut.state == ST_WRITE_IO) first_io_seen = 1;
        // 1) вход в S_WRITE_IO = одна IO-запись (OUT)
        if (dut.state == ST_WRITE_IO && st_prev != ST_WRITE_IO) begin
            io_writes = io_writes + 1;
            last_io_t = $time;
            if (verbose && io_writes <= 64)
                $display("[%0t] IO-запись #%0d: shift_sel=%b blank_sel=%b shift_reg=%h blk=%0d",
                         $time, io_writes, dut.shift_sel, dut.blank_sel,
                         dut.u_display.shift_reg, block_cnt);
            if (dut.blank_sel) begin
                blanks_seen = blanks_seen + 1;
                if (verbose && blanks_seen <= 12)
                    $display("[%0t]   ГАШЕНИЕ #%0d (shift_reg=%h, стробов всего: %0d)",
                             $time, blanks_seen, dut.u_display.shift_reg, shifts);
`ifndef V4_MODE_STROBE
                // Санитарная проверка первого гашения: reg=1FFF (сброс).
                // (Проверку ПРЕДЫДУЩЕГО кадра на входе в гашение делать нельзя:
                // у FIX D строб гашения совпадает с входом в состояние и кадр
                // уже стёрт - см. ANALYSIS_V4_STAGE1.md. Единая точка проверки -
                // отложенная, после 13-го сдвига, ниже.)
                if (!frame_idx_set && dut.u_display.shift_reg !== 13'h1FFF) begin
                    frame_fail = frame_fail + 1;
                    $display("[%0t] *** ДО ПЕРВОГО гашения reg=%h, ожидалось 1fff (сброс)",
                             $time, dut.u_display.shift_reg);
                end
                frame_idx_set = 1;
                frame_idx = (blanks_seen - 1) % 4;  // гашение k открывает цифру (k-1)%4
`endif
                block_cnt   = 0;
                if (last_blank_t != 0) begin
                    digit_cycle_sum = digit_cycle_sum + ($time - last_blank_t);
                    digit_cycle_n   = digit_cycle_n + 1;
                end
                last_blank_t = $time;
                if (blanks_seen % 4 == 0) begin
                    if (last_loop_t != 0) begin
                        loop_sum = loop_sum + ($time - last_loop_t);
                        loop_n   = loop_n + 1;
                    end
                    last_loop_t = $time;
                end
            end else if (dut.shift_sel) begin
                block_cnt = block_cnt + 1;
`ifndef V4_MODE_STROBE
                // 13-й OUT блока открывает следующий кадр. Проверку кадра
                // откладываем на 8 тактов 25МГц: строб 13-го сдвига приходит
                // ПОСЛЕ входа в состояние (+160 нс у orig/fixB, в момент входа
                // у FIX D), к +320 нс reg уже устоялся во всех вариантах.
                if (block_cnt == 13) begin
                    frame_chk_idx    = frame_idx;
                    frame_chk_timer  = 8;
                    if (blanks_seen == 0)             // наивный протокол: без гашений
                        frame_idx = (frame_idx + 1) % 4;
                    block_cnt = 0;
                end
`endif
            end
        end

        // отложенная верификация кадра (единая точка для всех дизайнов)
`ifndef V4_MODE_STROBE
        if (frame_chk_timer > 0) begin
            frame_chk_timer = frame_chk_timer - 1;
            if (frame_chk_timer == 0) begin
                if (dut.u_display.shift_reg === exp_frame(frame_chk_idx)) begin
                    frame_pass = frame_pass + 1;
                    if (verbose && frame_pass <= 4)
                        $display("[%0t] КАДР %0d ПОСАЖЕН ВЕРНО: shift_reg=%h",
                                 $time, frame_chk_idx, dut.u_display.shift_reg);
                end else begin
                    frame_fail = frame_fail + 1;
                    $display("[%0t] *** КАДР %0d НЕВЕРЕН: shift_reg=%h, ожидалось %h",
                             $time, frame_chk_idx, dut.u_display.shift_reg,
                             exp_frame(frame_chk_idx));
                end
            end
        end
`endif

        // 2) сдвиг цепочки (port_wr_stb)
        if (dut.port_wr_stb) begin
            shifts = shifts + 1;
            if (verbose && shifts <= 80)
                $display("[%0t]   СДВИГ #%0d (латентность от спада /WR: %0t пс, D7=%b)",
                         $time, shifts, $time - wr_fall_t, dut.A[7]);
        end

        // 3) чтение IN 04h: один сэмпл на вход в S_READ_IO
        if (dut.state == ST_READ_IO && st_prev != ST_READ_IO)
            kb_rec_pending = 1;
        else if (kb_rec_pending && dut.state == ST_READ_IO) begin
            kb_rec_pending = 0;
            record_kb(dut.kb_rd_sel, busA[4:0],
                      dut.u_display.shift_reg[12], dut.u_display.shift_reg[3:0]);
        end

        // 4) duty-классификация состояния пинов дисплея
        if (first_io_seen) begin
            if (dut.u_display.shift_reg[12])                       d_blank = d_blank + 1;
            else if (zeros_in(dut.u_display.shift_reg[3:0]) == 1) begin
                d_clean = d_clean + 1;
                if (dut.u_display.shift_reg[3:0] !== last_dig_s ||
                    dut.u_display.shift_reg[11:4] !== last_seg_s)
                    frame_changes = frame_changes + 1;
            end
            else if (zeros_in(dut.u_display.shift_reg[3:0]) >= 2) begin
                d_ghost = d_ghost + 1;
                if (ghost_prints < 5) begin
                    ghost_prints = ghost_prints + 1;
                    $display("[%0t]   ФАНТОМ: shift_reg=%h (dig=%b seg=%h) - активно >=2 разрядов!",
                             $time, dut.u_display.shift_reg,
                             dut.u_display.shift_reg[3:0], dut.u_display.shift_reg[11:4]);
                end
            end
            else d_dark = d_dark + 1;
            last_dig_s = dut.u_display.shift_reg[3:0];
            last_seg_s = dut.u_display.shift_reg[11:4];
        end

        // 5) контроль col[3:0] = (disp_active && ~dig[i])
        if (first_io_seen) begin
            if ((dut.disp_active && !dut.u_display.shift_reg[3]) !== (col3 === 1'b1) ||
                (dut.disp_active && !dut.u_display.shift_reg[2]) !== (col2 === 1'b1) ||
                (dut.disp_active && !dut.u_display.shift_reg[1]) !== (col1 === 1'b1) ||
                (dut.disp_active && !dut.u_display.shift_reg[0]) !== (col0 === 1'b1))
                col_err = col_err + 1;
        end

        st_prev <= dut.state;
    end

    // ---- запись и верификация IN 04h ----
    task record_kb;
        input        rd_sel;
        input [4:0]  rows;
        input        blank_ff;
        input [3:0]  dgn;
        integer r, expv, digit_lit;
        begin
            if (!rd_sel) begin
                $display("[%0t] IN (порт не 04h): D4..D0=%b", $time, rows);
            end else begin
                kb_reads = kb_reads + 1;
                if (kb_reads <= 8)
                    $display("[%0t]   IN-отладка: busA=%h col={%b%b%b%b} row={%b%b%b%b%b} key=%b%b%b%b/%b%b%b%b/%b%b%b%b/%b%b%b%b/%b%b%b%b",
                             $time, busA, col3 === 1'b1, col2 === 1'b1, col1 === 1'b1, col0 === 1'b1,
                             row4, row3, row2, row1, row0,
                             keyrow[0][3], keyrow[0][2], keyrow[0][1], keyrow[0][0],
                             keyrow[1][3], keyrow[1][2], keyrow[1][1], keyrow[1][0],
                             keyrow[2][3], keyrow[2][2], keyrow[2][1], keyrow[2][0],
                             keyrow[3][3], keyrow[3][2], keyrow[3][1], keyrow[3][0],
                             keyrow[4][3], keyrow[4][2], keyrow[4][1], keyrow[4][0]);
                // какой разряд горит: единственный 0 в dig при blank_ff=0
                digit_lit = -1;
                if (!blank_ff) begin
                    if (dgn == 4'b1110) digit_lit = 0;
                    if (dgn == 4'b1101) digit_lit = 1;
                    if (dgn == 4'b1011) digit_lit = 2;
                    if (dgn == 4'b0111) digit_lit = 3;
                end
                // ожидание: бит r = 1 <=> нажата клавиша (digit_lit, r)
                expv = 0;
                if (digit_lit >= 0)
                    for (r = 0; r < 5; r = r + 1)
                        if (keyrow[r][digit_lit]) expv = expv | (1 << r);
                if (rows === expv[4:0]) begin
                    kb_ok = kb_ok + 1;
                    $display("[%0t] IN 04h ОК: D4..D0=%b (горит разряд %0d, blank=%b)",
                             $time, rows, digit_lit, blank_ff);
                end else begin
                    kb_err = kb_err + 1;
                    $display("[%0t] *** IN 04h ОШИБКА: D4..D0=%b, ожидалось %b (горит разряд %0d, blank=%b, dig=%b)",
                             $time, rows, expv[4:0], digit_lit, blank_ff, dgn);
                end
            end
        end
    endtask

    // =================================================================
    // ИТОГОВЫЙ ОТЧЁТ (за 1 мкс до STOP исполнителя)
    // =================================================================
    initial begin
        #(`STOP - 1000);
        $display("");
        $display("============ ИТОГИ СИМУЛЯЦИИ v4 stage1 ============");
        $display("Время симуляции (дисплей активен с первой IO-записи)");
        $display("IO-записей (OUT) всего          : %0d", io_writes);
        $display("Сдвигов цепочки (port_wr_stb)  : %0d", shifts);
        if (io_writes > 0)
            $display("Сдвигов на 1 OUT (в среднем)   : %0d.%03d  <-- ДОЛЖНО БЫТЬ 1.000",
                     shifts / io_writes, (shifts * 1000 / io_writes) % 1000);
        $display("Кадров посажено верно/неверно  : %0d / %0d", frame_pass, frame_fail);
        if (loop_n > 0)
            $display("Средний полный цикл 4 цифр     : %0d нс (циклов %0d)",
                     loop_sum / loop_n, loop_n);
        if (digit_cycle_n > 0) begin : hz
            reg [63:0] avg_ns, hz1000;
            avg_ns  = digit_cycle_sum / digit_cycle_n;
            hz1000  = 1000000000000 / avg_ns;   // Гц*1000
            $display("Средний слот одной цифры (гашение->гашение): %0d нс (записей %0d)",
                     avg_ns, digit_cycle_n);
            $display("Частота смены цифр              : %0d.%03d кГц",
                     hz1000 / 1000000, (hz1000 / 1000) % 1000);
            $display("Частота обновления ОДНОЙ цифры (слот/4): %0d.%03d кГц",
                     hz1000 / 4000000, (hz1000 / 4000) % 1000);
        end
        begin : duty
            integer total;
            total = d_blank + d_clean + d_ghost + d_dark;
            if (total > 0) begin
                $display("DUTY пинов дисплея (тактов 25МГц: %0d):", total);
                $display("  ГАШЕНИЕ (blank_ff=1)      : %0d.%02d %%", d_blank*100/total, (d_blank*10000/total)%100);
                $display("  ЧИСТАЯ цифра (1 разряд)   : %0d.%02d %%", d_clean*100/total, (d_clean*10000/total)%100);
                $display("  ФАНТОМ (>=2 разрядов!)    : %0d.%02d %%", d_ghost*100/total, (d_ghost*10000/total)%100);
                $display("  ТЕМНО (blank=0, dig=1111) : %0d.%02d %%", d_dark*100/total, (d_dark*10000/total)%100);
            end
        end
        $display("Смен кадра в чистом состоянии  : %0d", frame_changes);
        $display("Ошибок гейтинга col vs dig     : %0d", col_err);
        $display("IN 04h: прочитано %0d, верных %0d, ОШИБОК %0d", kb_reads, kb_ok, kb_err);
`ifdef V4_MODE_STROBE
        begin : strobe_verdict
            final_reg = dut.u_display.shift_reg;
            $display("Итоговый shift_reg             : %h", final_reg);
            if (shifts == io_writes && final_reg === 13'h1FFE)
                $display("ВЕРДИКТ: PASS - ровно 1 сдвиг за OUT, цепочка = 1FFE");
            else if (shifts == 2 * io_writes && final_reg === 13'h1FFC)
                $display("ВЕРДИКТ: FAIL - ДВОЙНОЙ сдвиг за OUT (2 строба), цепочка = 1FFC");
            else
                $display("ВЕРДИКТ: НЕОДНОЗНАЧНО - сдвигов %0d на %0d OUT, reg=%h", shifts, io_writes, final_reg);
        end
`endif
`ifdef V4_MODE_FRAME
        begin : frame_verdict
            if (frame_fail == 0 && frame_pass > 0 && col_err == 0)
                $display("ВЕРДИКТ КАДРОВ: PASS (%0d кадров, col_err=%0d)", frame_pass, col_err);
            else
                $display("ВЕРДИКТ КАДРОВ: FAIL (верных %0d, ошибок %0d, col_err %0d)", frame_pass, frame_fail, col_err);
        end
`endif
`ifdef V4_MODE_KB
        begin : kb_verdict
            if (kb_err == 0 && kb_reads > 4 && col_err == 0)
                $display("ВЕРДИКТ КЛАВИАТУРЫ: PASS (%0d чтений, включая скан во тьме и при цифрах)", kb_reads);
            else
                $display("ВЕРДИКТ КЛАВИАТУРЫ: FAIL (ошибок %0d, чтений %0d, col_err %0d)", kb_err, kb_reads, col_err);
        end
`endif
        $display("===================================================");
        $finish;
    end

    // ---- исполнитель ЦП (последним: включает initial-цикл исполнения) ----
`include "tb_exec_v4.vh"
endmodule
