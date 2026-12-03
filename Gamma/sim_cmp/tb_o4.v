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
    // v6 (v3.3): линия RX = «очередь непуста». Покой = 1, данные = 0:
    // TERM_SLICE ловит это как старт-бит через реальный RIM, а приём
    // байта идёт из mailbox-версии RX_BYTE сим-образа.
    wire       RX = (mb_rh !== mb_rt) ? 1'b0 : 1'b1;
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
    // v7: при DMA адрес ОЗУ = защёлканный в CPLD cpld_a (в железе SRAM
    // адресуется защёлкой); живые A15/AH ЦП уходят в Z после AKRQM/HABF,
    // из-за чего saddr получал X-биты и шинные записи терялись.
    wire [15:0] saddr = dut.in_dma_bus ? dut.cpld_a : {a15_net, ah_net, busA};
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
    // ---- сторож изменения TH: кто инкрементирует и что в слоте ----
    always @(mb_th)
        $display("[%0t] TH <- %h; tq[(th-1)&15]=%h tq[th]=%h",
                 $time, mb_th, mb_tq[(mb_th == 0) ? 15 : mb_th - 1],
                 mb_tq[mb_th]);
    integer drain_hits = 0;

    // ---- трасса FSM в окне баннера (диагностика ДМА) ----
    reg [2:0] last_fsm = 0;
    always @(posedge cpld_clk) begin
        if ($time > 204000 && $time < 215000)
            $display("[%0t] FSM st=%0d HOLD=%b HLDA=%b WE=%b a=%h d=%h A15=%b ah=%b",
                     $time, dut.state, dut.HOLD, HLDA, we_n, dut.cpld_a, dut.cpld_d, A15, ah8_14);
    end
    integer mb_wr_cnt = 0;
    always @(negedge swe)
        if (sce) begin
            if (saddr[15:8] == 8'hFF && mb_wr_cnt < 60) begin
                mb_wr_cnt = mb_wr_cnt + 1;
                $display("[%0t] MB-WR#%0d %h <- %h (cpld_a=%h cpld_d=%h busA=%h a15=%b ah=%b HLDA=%b)",
                         $time, mb_wr_cnt, saddr, busD, dut.cpld_a, dut.cpld_d, busA,
                         A15, ah8_14, HLDA);
            end
            if (^saddr === 1'bx) begin
                $display("[%0t] *** SRAM WRITE: АДРЕС=X (бой на A-шине!) data=%h", $time, busD);
            end else if ((`TWP_REQ > 0) && (($time - we_fall_t) < `TWP_REQ)) begin
                $display("[%0t] *** SRAM WRITE НЕ СОВЕРШЁН (tWP=%0t пс < %0d нс) addr=%05h data=%02h",
                         $time, $time - we_fall_t, `TWP_REQ, saddr, busD);
            end else begin
                if (saddr[15:8] == 8'hFF && saddr < 8'hFFE6 && saddr > 8'hFFD8
                    && (busD === 8'hxx || busD[7:3] === 5'bxxxxx))
                    $display("[%0t] SRAM smem[%h] <- XX! (busD=%h)", $time, saddr, busD);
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

`ifndef MON_SIM
    // Сценарий: K(2,3) до старта ЦП; K(0,4) на 1.0 мс; отпуск K(2,3) на 1.8 мс
    // (в MON_SIM клавиши чистые: только F из сценария монитора)
    initial begin
        #1 kpress(2, 3);
        #999999; kpress(0, 4);
        #800000; krelease(2, 3);
    end
`endif

    // =================================================================
    // МОНИТОРЫ: дисплея (пины), колонок (по режиму), IN 04h, SND
    // =================================================================
    reg [7:0] last_seg = 8'hxx; reg [3:0] last_dig = 4'hx;
    integer disp_events = 0;
    reg pass_dig0 = 0, pass_dig1 = 0, pass_dig2 = 0, pass_dig3 = 0;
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
        // PASS-глифы RAM-теста: P,A,S,S = 73,77,6D,6D (на пине ~глиф)
        if (dig === 4'b0111 && seg === (8'h73 ^ 8'hFF)) pass_dig0 = 1;
        if (dig === 4'b1011 && seg === (8'h77 ^ 8'hFF)) pass_dig1 = 1;
        if (dig === 4'b1101 && seg === (8'h6D ^ 8'hFF)) pass_dig2 = 1;
        if (dig === 4'b1110 && seg === (8'h6D ^ 8'hFF)) pass_dig3 = 1;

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


`ifdef MON_SIM
    // =============================================================
    // Почтовый ящик симуляции: RX-кольцо 24 байта с FF80h (пишем мы,
    // монитор читает: head FFA8h / tail FFA9h), TX-кольцо 16 байт с
    // FF98h (монитор пишет: head FFAAh / tail FFABh). Байт-транспорт
    // вместо битового UART: машинный цикл в сим ~12 мкс.
    // =============================================================
    reg [7:0] tx_buf [0:16383];
    integer tx_n = 0;

    // выталкивание TX-кольца монитора в буфер (каждый такт 25 МГц)
    reg [7:0] mb_head, mb_tail;
    always @(posedge cpld_clk) begin
        mb_head = mb_th;
        mb_tail = mb_tt;
        while (mb_tail !== mb_head) begin
            drain_hits = drain_hits + 1;
            if (^mb_tq[mb_tail] === 1'bx)
                $display("[%0t] DRAIN: X-слот %0d (th=%h tt=%h tx_n=%0d)",
                         $time, mb_tail, mb_th, mb_tt, tx_n);
            tx_buf[tx_n] = mb_tq[mb_tail];
            tx_n = tx_n + 1;
            mb_tail = (mb_tail == 15) ? 8'd0 : mb_tail + 8'd1;
            mb_tt = mb_tail;
        end
    end

    // положить байт в RX-кольцо
    task mb_send(input [7:0] b);
        integer idx;
        begin
            idx = mb_rh;
            mb_rq[idx] = b;
            mb_rh = (idx == 23) ? 8'd0 : idx + 8'd1;
        end
    endtask

    task mb_send_str(input [8*24-1:0] s);
        // ВАЖНО: Verilog кладёт ПЕРВЫЙ символ строки в СТАРШИЕ биты -
        // отправляем от старшего индекса к младшему (естественный порядок).
        integer i;
        reg [7:0] c;
        begin
            for (i = 23; i >= 0; i = i - 1) begin
                c = s[i*8 +: 8];
                if (c != 8'h00) mb_send(c);
            end
        end
    endtask

    // поиск строки s в tx_buf с позиции from (с ожиданием до T мкс)
    task wait_seq(input [8*24-1:0] s, input integer from, input integer twait,
                  output integer found);
        // паттерн s хранится первым-символом-в-MSB: сравниваем в обратном
        // порядке байт (s[(slen-1-j)*8 +: 8] - j-й символ строки).
        integer i, j, m, slen;
        time dl;
        begin
            slen = 0;
            for (m = 0; m < 24; m = m + 1) if (s[m*8 +: 8] != 8'h00) slen = m + 1;
            dl = $time + twait;
            found = 0;
            while (!found && $time < dl) begin
                #(twait / 20);
                for (i = from; i + slen <= tx_n && !found; i = i + 1) begin
                    j = 0;
                    while (j < slen && tx_buf[i+j] === s[(slen-1-j)*8 +: 8]) j = j + 1;
                    if (j == slen) found = 1;
                end
            end
        end
    endtask

    // ---- СЦЕНАРИЙ ----
    integer from_pos, res;
    reg dump_word_ok = 0, mod_ok = 0, dump_mod_ok = 0, load_ok = 0,
        dump_load_ok = 0, exec_ok = 0;
    reg echo_ok = 0, dump_short_ok = 0, lc_ok = 0, rem_ok = 0,
        keys_term_ok = 0;
    time dl;
    initial begin
        #(T_CONF + 300_000);            // конфигурация + старт монитора

        // --- клавиша F (row2, col3) -> расширенный RAM-тест ---
        kpress(3, 2);
        #2_000_000;                     // удержание через начало меню
        krelease(3, 2);

        // --- ждём PASS-глифы (конец RAM-теста) ---
        dl = $time + 25_000_000;
        while (!(pass_dig0 && pass_dig1 && pass_dig2 && pass_dig3) && $time < dl)
            #500_000;

        // --- терминальная сессия v3.3 ---
        // T1: короткий синтаксис "D 0 100" (1 цифра адрес, 3 цифры счёт)
        //     + эхо каждого символа (P4, P3)
        from_pos = tx_n;
        mb_send_str("D 0 100"); mb_send(8'h0D);
        wait_seq("D 0 100", from_pos, 4_000_000, echo_ok);
        if (!echo_ok) $display("[МЯ] *** эхо 'D 0 100' НЕ получено");
        wait_seq("00F0: 00 00 00 00 00", from_pos, 12_000_000, dump_short_ok);
        if (!dump_short_ok) $display("[МЯ] *** дамп 0000h..00FFh (16 строк) НЕ СОВПАЛ");

        // T2: дамп слов-паттернов RAM-теста
        from_pos = tx_n;
        mb_send_str("D 8080 08"); mb_send(8'h0D);
        wait_seq("8080: 80 80 81 80 82 80 83 80", from_pos, 4_000_000, dump_word_ok);
        if (!dump_word_ok) $display("[МЯ] *** дамп слов 8080h НЕ СОВПАЛ");

        from_pos = tx_n;
        mb_send_str("M 8100"); mb_send(8'h0D);
        mb_send_str("C9 AB"); mb_send(8'h0D);
        wait_seq("OK", from_pos, 3_000_000, mod_ok);
        if (!mod_ok) $display("[МЯ] *** M 8100: OK не получен");

        // T3b: строчные hex-цифры в параметрах
        from_pos = tx_n;
        mb_send_str("M 8110"); mb_send(8'h0D);
        mb_send_str("cd"); mb_send(8'h0D);
        wait_seq("OK", from_pos, 3_000_000, lc_ok);
        from_pos = tx_n;
        mb_send_str("D 8110 01"); mb_send(8'h0D);
        wait_seq("8110: CD", from_pos, 3_000_000, lc_ok);
        if (!lc_ok) $display("[МЯ] *** строчные hex НЕ приняты");
        mb_send_str("E");

        from_pos = tx_n;
        mb_send_str("D 8100 02"); mb_send(8'h0D);
        wait_seq("8100: C9 AB", from_pos, 3_000_000, dump_mod_ok);
        if (!dump_mod_ok) $display("[МЯ] *** дамп 8100h после M НЕ СОВПАЛ");

        // T3c: последняя строка = остаток (5 байт, не добивка до 16)
        from_pos = tx_n;
        mb_send_str("D 8100 05"); mb_send(8'h0D);
        wait_seq("8100: AB AB 00 00 00", from_pos, 3_000_000, rem_ok);
        if (!rem_ok) $display("[МЯ] *** строка-остаток (5 байт) НЕ СОВПАЛА");

        from_pos = tx_n;
        mb_send_str("L"); mb_send(8'h0D);
        wait_seq(">", from_pos, 3_000_000, res);
        mb_send_str(":0482000011223344D0"); mb_send(8'h0D);
        mb_send_str(":00000001FF"); mb_send(8'h0D);
        wait_seq("..", from_pos, 5_000_000, load_ok);
        load_ok = load_ok && res;
        if (!load_ok) $display("[МЯ] *** L: '>' или '..' не получены");

        from_pos = tx_n;
        mb_send_str("D 8200 04"); mb_send(8'h0D);
        wait_seq("8200: 11 22 33 44", from_pos, 3_000_000, dump_load_ok);
        if (!dump_load_ok) $display("[МЯ] *** дамп 8200h НЕ СОВПАЛ");

        from_pos = tx_n;
        mb_send_str("E 8100"); mb_send(8'h0D);
        wait_seq("GO", from_pos, 4_000_000, exec_ok);
        if (!exec_ok) $display("[МЯ] *** E 8100: GO не получен");

        // T4 (регрессия P1/P2): при «подключённом терминале» (RX в покое)
        // кнопка F должна снова запустить RAM-тест и зажечь PASS-глифы
        pass_dig0 = 0; pass_dig1 = 0; pass_dig2 = 0; pass_dig3 = 0;
        kpress(3, 2);
        #2_000_000;
        krelease(3, 2);
        dl = $time + 30_000_000;
        while (!(pass_dig0 && pass_dig1 && pass_dig2 && pass_dig3) && $time < dl)
            #500_000;
        keys_term_ok = pass_dig0 && pass_dig1 && pass_dig2 && pass_dig3;
        if (!keys_term_ok) $display("[МЯ] *** кнопки НЕ работают при активном терминале");
    end

`endif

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
`ifdef MON_SIM
        $display("PASS-глифы RAM-теста: %b%b%b%b", pass_dig0, pass_dig1, pass_dig2, pass_dig3);
        $display("UART-почтовый ящик: байт принято %0d", tx_n);
        $display("МЯ drain_hits=%0d; TH=%0d TT=%0d RH=%0d RT=%0d",
                 drain_hits, mb_th, mb_tt, mb_rh, mb_rt);
        begin : dump_tx
            integer d_i;
            reg [7:0] cc;
            $write("МЯ TX-ПОТОК: ");
            for (d_i = 0; d_i < tx_n && d_i < 600; d_i = d_i + 1) begin
                cc = tx_buf[d_i];
                if (cc >= 32 && cc < 127) $write("%c", cc);
                else $write("<%02h>", cc);
            end
            $write("\n");
        end
        $display("Сессия: эхо=%b D0100=%b дамп-слова=%b M=%b дамп-M=%b строч.hex=%b остаток=%b L=%b дамп-L=%b E=%b кнопки@терм=%b",
                 echo_ok, dump_short_ok, dump_word_ok, mod_ok, dump_mod_ok,
                 lc_ok, rem_ok, load_ok, dump_load_ok, exec_ok, keys_term_ok);
        if (echo_ok && dump_short_ok && dump_word_ok && mod_ok && dump_mod_ok &&
            lc_ok && rem_ok && load_ok && dump_load_ok && exec_ok && keys_term_ok)
            $display("ВЕРДИКТ: PASS (v3.3: терминал не отбирает дисплей/кнопки; D/M/L/E)");
        else
            $display("ВЕРДИКТ: FAIL (см. строки *** выше)");
`else
        if ((sram_writes > 0 || kb_reads > 0) && sram_win_err == 0 && kb_err == 0 && col_err == 0)
            $display("ВЕРДИКТ: PASS (проверенные блоки: ОЗУ/ДМА, дисплей, клавиатура)");
        else
            $display("ВЕРДИКТ: FAIL (см. ошибки выше)");
`endif
        $display("=========================================");
        $finish;
    end

`include "tb_exec_v4.vh"
endmodule
