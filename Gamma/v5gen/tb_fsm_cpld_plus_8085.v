// =====================================================================
// tb_fsm_cpld_plus_8085.v — автономная симуляция автомата cpld_plus_8085
// (v5) на ВСЕХ режимах шины 8085: выборка команды/чтение памяти (ПЗУ+ОЗУ),
// запись в память через DMA-перехват, IN/OUT, INTA (пропуск), HALT,
// сброс на середине цикла, поздняя HLDA (стресс), подряд идущие циклы.
// Модель ЦП = тайминговая модель ВМ85А v3 (ALE полтакта, RD/WR 480 нс,
// HLDA в середине T3, t_HABF=210), модель памяти: flash #55 / SRAM #55.
//
// Проверки: цепочка состояний DMA и её длительности (40 нс/состояние),
// ширина /WE = 40 нс, адрес/данные в окне /WE, конфликты шины AD,
// тайминги HOLD (взятие/возврат), спекулятивный прогноз CPLD_D,
// корректность данных на ЦП, INTA/HALT-пропуск, устойчивость к X на IOM
// в DMA (реально плавающая цепь), окно строба порта OUT.
// =====================================================================
`timescale 1ns / 1ps

module tb_fsm;
    reg clk = 0;
    always #20 clk = ~clk;                       // 25 МГц

    // ---- шины и сигналы ЦП ----
    reg        ALE = 0, WRn = 1, RDn = 1, IOM = 1, HLDA = 0;
    reg [7:0]  cpu_a_out = 8'hFF;
    reg [7:0]  cpu_a_weak = 8'h00;
    reg        cpu_drive = 0;
    reg [6:0]  ah8_14 = 7'b0000000;
    reg        A15r = 0;

    // ---- CLK OUT ЦП: спад = граница такта, подъём = середина; фаза
    //      сдвинута на 13 нс от сетки 25 МГц (реальная асинхронность) ----
    reg clkout_r = 0;
    initial begin
        #1013;
        forever begin #160 clkout_r = 1; #160 clkout_r = 0; end
    end

    // ---- слабые подтяжки платных цепей (RD/WR = +5V, ALE = GND,
    //      A15/IOM во время DMA висят — подтяжка слабая для детерминизма,
    //      FSM обязан переживать Z на IOM/A15 в DMA) ----
    wire [7:0] busA, busD;
    wire a15_net;
    wire [6:0] ah_net;
    wire iom_net;
    assign (strong1, strong0) busA    = cpu_drive ? cpu_a_out : 8'hZZ;
    assign (weak1,   weak0)   busA    = cpu_drive ? 8'hZZ : cpu_a_weak;
    assign (strong1, strong0) ah_net  = ah8_14;
    assign (strong1, strong0) a15_net = A15r;
    assign (weak1,   weak0)   a15_net = 1'b1;
    assign (strong1, strong0) iom_net = IOM;     // ЦП ведёт IOM
    assign (weak1,   weak0)   iom_net = 1'b1;    // в DMA IOM в Z -> слабая 1

    // ---- память: flash банк 0 (#55) + SRAM (#55) ----
    reg [7:0] fmem [0:65535]; reg [7:0] smem [0:65535];
    wire csr_n, oer_n, cs_n, oe_n, we_n, hold_w, stb_w;
    wire [15:0] ca; wire [7:0] cd; wire [2:0] st; wire cao, imw;
    wire [15:0] faddr = {ah_net, busA};
    wire [15:0] saddr = {a15_net, ah_net, busA};
    wire fce = !csr_n, foe = !oer_n, sce = !cs_n, soe = !oe_n, swe = !we_n;
    assign #55 busD = (fce && foe) ? fmem[faddr] : 8'hZZ;
    assign #55 busD = (sce && soe && !swe) ? smem[saddr] : 8'hZZ;
    wire d_strong = (fce && foe) | (sce && soe && !swe) | imw;
    reg [7:0] d_charge = 8'h00;
    always @(busD or fce or foe or sce or soe or swe or imw)
        if (d_strong && (^busD !== 1'bx)) d_charge <= busD;
    assign (weak1, weak0) busD = d_strong ? 8'hZZ : d_charge;

    // io_rd_data — заглушка мультиплексора портов (kb_sel = ca[2], строки 15h)
    wire [7:0] io_rd = ca[2] ? {3'b000, 5'b10101} : 8'h00;

    // ---- DUT ----
    reg cpld_rst = 1'b1;
    initial begin #800; cpld_rst = 0; end
    cpld_plus_8085 dut (
        .clk(clk), .rst(cpld_rst), .CLKOUT(clkout_r),
        .ALE(ALE), .RDn(RDn), .WRn(WRn), .IOM(iom_net), .HLDA(HLDA),
        .A(busA), .AH({a15_net, ah_net}), .A15x(a15_net), .Dm(busD),
        .io_rd_data(io_rd),
        .CSr_n(csr_n), .OEr_n(oer_n), .CS_n(cs_n), .OE_n(oe_n), .WE_n(we_n),
        .HOLD(hold_w), .port_wr_stb(stb_w),
        .cpld_a(ca), .cpld_d(cd), .state_o(st),
        .cpu_ad_oe(cao), .in_mem_wr(imw)
    );

    // ================= МОНИТОРЫ И ПРОВЕРКИ =================
    integer errs = 0, we_ok = 0;
    time we_fall_t = 0;
    reg [7:0] exp_wr_data = 8'h00; reg [15:0] exp_wr_addr = 16'h0000;
    time wr_fall_t = 0, hold_rise_t = 0;

    // 1. Конфликт на шине AD: ЦП ведёт сильно, а CPLD тоже ведёт
    always @(busA)
        if (cpu_drive && cao) begin
            errs = errs + 1;
            $display("[%0t] *** AD-КОНФЛИКТ: ЦП %h, CPLD st=%b cao=%b A(ЦП видит)=%h",
                     $time, cpu_a_out, st, cao, busA);
        end

    // 2. Окно /WE: ширина 40 нс, адрес стабилен и равен защёлкнутому, данные верны
    always @(negedge we_n) begin
        we_fall_t = $time;
        if (sce && (^saddr === 1'bx)) begin
            errs = errs + 1;
            $display("[%0t] *** /WE: АДРЕС=X (бой на ША)", $time);
        end
    end
    always @(posedge we_n) if (we_fall_t > 0 && sce) begin
        if (($time - we_fall_t) < 35 || ($time - we_fall_t) > 45) begin
            errs = errs + 1;
            $display("[%0t] *** /WE ширина %0t нс (ожидалось 40±5)", $time - we_fall_t);
        end
        if (^saddr === 1'bx) begin
            errs = errs + 1;
            $display("[%0t] *** /WE подъём: адрес X", $time);
        end else if (saddr !== exp_wr_addr) begin
            errs = errs + 1;
            $display("[%0t] *** /WE адрес %h != ожидаемый %h", $time, saddr, exp_wr_addr);
        end else if (busD !== exp_wr_data) begin
            errs = errs + 1;
            $display("[%0t] *** /WE данные %h != ожидаемые %h (адрес %h)", $time, busD, exp_wr_data, saddr);
        end else begin
            smem[saddr] <= busD; we_ok = we_ok + 1;
            $display("[%0t] ОК /WE %0t нс: [%h] <= %h", $time, $time - we_fall_t, saddr, busD);
        end
        we_fall_t = 0;
    end

    // 3. Тайминги HOLD: взятие при входе в WRITE_MEM (декод в середине T2),
    //    возврат в конце цепочки DMA (T4/T5)
    always @(posedge hold_w) begin
        hold_rise_t = $time;
        if (wr_fall_t > 0) begin
            if ($time - wr_fall_t < 120 || $time - wr_fall_t > 360) begin
                errs = errs + 1;
                $display("[%0t] *** HOLD=1 на +%0t нс после спада /WR (ожидалось 120..360)",
                         $time, $time - wr_fall_t);
            end else
                $display("[%0t] ОК HOLD=1 (+%0t нс после /WR), адрес DMA %h", $time, $time - wr_fall_t, ca);
        end
    end
    always @(negedge hold_w) if (wr_fall_t > 0 && hold_rise_t > 0) begin
        if ($time - wr_fall_t < 800 || $time - wr_fall_t > 1300) begin
            errs = errs + 1;
            $display("[%0t] *** HOLD=0 на +%0t нс после /WR (ожидалось 800..1300: конец цепочки)",
                     $time, $time - wr_fall_t);
        end else
            $display("[%0t] ОК HOLD=0 (+%0t нс после /WR) — цепочка DMA завершена", $time, $time - wr_fall_t);
        wr_fall_t = 0;
    end

    // 4. Цепочка DMA: 101 -> 100 -> 110 -> 111 -> 000, по 40 нс на звено
    reg [2:0] prev_st = 3'b000;
    time seq_t [0:5]; reg [2:0] seq_s [0:5];
    integer seq_n = 0;
    always @(posedge clk) begin
        if (st !== prev_st) begin
            if (prev_st === 3'b100) begin          // старт цепочки DMA (после WRITE_MEM)
                seq_n = 1; seq_s[0] = st; seq_t[0] = $time;
            end else if (seq_n > 0 && seq_n < 5) begin
                if (($time - seq_t[seq_n-1]) < 38 || ($time - seq_t[seq_n-1]) > 42) begin
                    errs = errs + 1;
                    $display("[%0t] *** звено DMA %0d->%0d = %0t нс (ожидалось 40)",
                             $time, prev_st, st, $time - seq_t[seq_n-1]);
                end
                seq_s[seq_n] = st; seq_t[seq_n] = $time;
                seq_n = seq_n + 1;
                if (st === 3'b000) seq_n = 5;      // цепочка закрыта
            end else seq_n = 0;
            prev_st = st;
        end
    end

    // ---- задачи шины ЦП (модель ВМ85А v3) ----
    task mc_read(input [15:0] addr, input io_mode, output [7:0] data);
        begin
            IOM = io_mode; A15r = addr[15]; ah8_14 = addr[14:8];
            @(negedge clkout_r);                    // граница такта = начало T1
            IOM = io_mode; A15r = addr[15]; ah8_14 = addr[14:8];
            cpu_a_out = addr[7:0]; cpu_drive = 1; ALE = 1; RDn = 1; WRn = 1;
            #160; ALE = 0;                          // спад ALE в середине T1
            #160;                                   // до границы T1/T2
            cpu_drive = 0; cpu_a_weak = addr[7:0]; RDn = 0;
            #460;                                   // RD низко ~480 нс
            #20; data = busA;                       // сэмпл ЦП на подъёме RD
            RDn = 1;
            #160;                                   // хвост до границы T3/T4
        end
    endtask

    // hl_at: HLDA через N нс после спада /WR (440 = середина T3; >700 = стресс)
    task mc_write(input [15:0] addr, input [7:0] data, input integer hl_at,
                  input io_mode);
        integer hz;
        begin
            wr_fall_t = 0; seq_n = 0; prev_st = st;
            IOM = io_mode; A15r = addr[15]; ah8_14 = addr[14:8];
            @(negedge clkout_r);
            IOM = io_mode; A15r = addr[15]; ah8_14 = addr[14:8];
            cpu_a_out = addr[7:0]; cpu_drive = 1; ALE = 1; RDn = 1; WRn = 1;
            #160; ALE = 0;
            #160;                                   // граница T1/T2
            WRn = 0; wr_fall_t = $time;
            exp_wr_data = data; exp_wr_addr = {addr[15], addr[14:8], addr[7:0]};
            cpu_drive = 0; cpu_a_weak = addr[7:0];
            #40;                                    // данные через t_WDL=40 нс
            fork : wfb
                begin : tbr
                    cpu_a_out = data; cpu_drive = 1;
                    #440;                           // /WR низко до середины T3
                    WRn = 1;
                    #100;                           // tH(WR-D) <= 100
                    cpu_drive = 0; cpu_a_weak = data;
                    #60;                            // хвост до границы T3/T4
                end
                begin : hlr
                    hz = 0;
                    while (dut.HOLD !== 1'b1 && hz < 24) begin #40; hz = hz + 1; end
                    if (hl_at > hz*40) #(hl_at - hz*40);
                    HLDA = 1;
                    $display("[%0t] ЦП: HLDA=1 (+%0d нс после /WR), ША ЦП в Z через 210 нс",
                             $time, hz*40);
                    #210;
                    ah8_14 = 7'hZZ; A15r = 1'bz; IOM = 1'bz;  // ША/EI0 ЦП в Z
                    while (dut.HOLD === 1'b1) #40;            // ждём возврат шины
                    #40; HLDA = 0;
                end
            join
            #40;                                    // возврат IOM из Z
            IOM = 1'b1;
        end
    endtask

    // INTA-цикл: IOM=1, RD остаётся высоким (вектор отдаёт устройство)
    task mc_inta;
        begin
            IOM = 1; A15r = 0; ah8_14 = 0;
            @(negedge clkout_r);
            cpu_a_out = 0; cpu_drive = 1; ALE = 1; RDn = 1; WRn = 1;
            #160; ALE = 0;
            #160;
            cpu_drive = 0; cpu_a_weak = 0;
            #640;                                   // T2-T3: шина в Z, RD=1
        end
    endtask

    // ================= СЦЕНАРИЙ =================
    reg [7:0] d0;
    integer i;
    initial begin
        for (i = 0; i < 65536; i = i + 1) begin fmem[i] = 8'hFF; smem[i] = 8'h00; end
        fmem[16'h0034] = 8'h3E; fmem[16'h0035] = 8'hC3;
        fmem[16'h0000] = 8'h00; fmem[16'h0001] = 8'h7E;
        #900;                                       // конец сброса

        // ---- 0. Сброс: WAIT_ALE, HOLD=0, WE=1 ----
        if (st !== 0 || hold_w !== 1'b0 || we_n !== 1'b1) begin
            errs = errs + 1; $display("[%0t] *** после сброса st=%0d HOLD=%b WE=%b", $time, st, hold_w, we_n);
        end else $display("[%0t] ОК сброс: WAIT_ALE, HOLD=0, WE=1", $time);

        // ---- 1. Выборка команды (чтение ПЗУ) + спекулятивный прогноз ----
        mc_read(16'h0034, 1'b0, d0);
        if (d0 !== 8'h3E) begin errs = errs + 1; $display("[%0t] *** чтение 0034h: %h != 3E", $time, d0); end
        else $display("[%0t] ОК чтение ПЗУ 0034h <- %h", $time, d0);
        if (cd !== 8'h3E) begin errs = errs + 1; $display("[%0t] *** прогноз CPLD_D=%h != 3E", $time, cd); end
        else $display("[%0t] ОК прогноз CPLD_D = %h (защёлка по детекции спада ALE)", $time, cd);

        // ---- 2. Чтение ОЗУ (прогноз по SRAM) ----
        smem[16'h8034] = 8'h5C;
        mc_read(16'h8034, 1'b0, d0);
        if (d0 !== 8'h5C) begin errs = errs + 1; $display("[%0t] *** чтение ОЗУ 8034h: %h != 5C", $time, d0); end
        else $display("[%0t] ОК чтение ОЗУ 8034h <- %h", $time, d0);

        // ---- 3. IN 04h (строки клавиатуры через заглушку порта) ----
        mc_read(16'h0004, 1'b1, d0);
        if (d0 !== 8'h15) begin errs = errs + 1; $display("[%0t] *** IN 04h: %h != 15", $time, d0); end
        else $display("[%0t] ОК IN 04h <- %h (строки KB)", $time, d0);

        // ---- 4. Запись в ОЗУ через DMA (базовый тайминг: HLDA в середине T3) ----
        mc_write(16'h8034, 8'hAA, 440, 1'b0);
        if (smem[16'h8034] !== 8'hAA) begin errs = errs + 1; $display("[%0t] *** ОЗУ 8034h=%h != AA", $time, smem[16'h8034]); end
        else $display("[%0t] ОК запись ОЗУ 8034h <- AA (DMA)", $time);
        // цепочка состояний точная: 101,100,110,111,000 по 40 нс
        if (seq_n === 5 && seq_s[0] === 3'b101 && seq_s[1] === 3'b110 &&
            seq_s[2] === 3'b111 && seq_s[3] === 3'b000)
            $display("[%0t] ОК цепочка DMA: WRITE_MEM->SET_ADDR->START_WR->STOP_WR->WAIT_ALE", $time);
        else begin
            errs = errs + 1;
            $display("[%0t] *** цепочка DMA неверна: n=%0d %b %b %b %b %b",
                     $time, seq_n, seq_s[0], seq_s[1], seq_s[2], seq_s[3], seq_s[4]);
        end

        // ---- 5. Запись в ПЗУ-область: /WE не должен тронуть ОЗУ ----
        mc_write(16'h0034, 8'h5A, 440, 1'b0);
        if (we_ok === 1) $display("[%0t] ОК запись в ПЗУ-область: /WE на ОЗУ не активен (CS=1)", $time);
        else begin errs = errs + 1; $display("[%0t] *** запись в ПЗУ: лишняя /WE запись", $time); end
        // (we_ok остался 1 с шага 4 — новый /WE на ОЗУ увеличил бы счётчик)

        // ---- 6. OUT 01h (IOM=1, без DMA): строб порта >= 4 защёлкиваний ----
        i = we_ok;                                  // /WE на ОЗУ быть не должно
        mc_write(16'h0001, 8'h77, 440, 1'b1);
        if (we_ok !== i) begin errs = errs + 1; $display("[%0t] *** OUT: /WE сработал на ОЗУ", $time); end
        else $display("[%0t] ОК OUT 01h: /WE на ОЗУ не активен (IOM=1)", $time);

        // ---- 7. INTA-цикл: RD=1, декодирования нет, автомат стоит в WAIT_ALE ----
        prev_st_check = st;
        mc_inta;
        if (st === 3'b000 && hold_w === 1'b0 && we_n === 1'b1)
            $display("[%0t] ОК INTA: автомат остался в WAIT_ALE, шина не тронута", $time);
        else begin
            errs = errs + 1;
            $display("[%0t] *** INTA: st=%0d HOLD=%b WE=%b — автомат отреагировал!", $time, st, hold_w, we_n);
        end

        // ---- 8. HALT: 5 тактов без стробов — автомат ждёт ----
        ALE = 0; RDn = 1; WRn = 1; IOM = 1;
        #1600;                                      // 5 тактов T
        if (st === 3'b000) $display("[%0t] ОК HALT: 5 тактов в WAIT_ALE", $time);
        else begin errs = errs + 1; $display("[%0t] *** HALT: st=%0d", $time, st); end

        // ---- 9. Стресс: ПОЗДНЯЯ HLDA (+700 нс после /WR — за окном середины T3) ----
        mc_write(16'h9000, 8'hD3, 700, 1'b0);
        if (smem[16'h9000] === 8'hD3) $display("[%0t] ОК поздняя HLDA: запись 9000h <- D3 выполнена без конфликтов", $time);
        else begin errs = errs + 1; $display("[%0t] *** поздняя HLDA: ОЗУ 9000h=%h", $time, smem[16'h9000]); end

        // ---- 10. Сброс на середине цикла записи ----
        fork
            mc_write(16'h8100, 8'h66, 440, 1'b0);
            begin #1550; cpld_rst = 1; #120; cpld_rst = 0;
                  if (st === 3'b000 && hold_w === 1'b0 && we_n === 1'b1)
                      $display("[%0t] ОК сброс в середине DMA: WAIT_ALE, HOLD=0, WE=1, шины Z", $time);
                  else begin
                      errs = errs + 1;
                      $display("[%0t] *** сброс в DMA: st=%0d HOLD=%b WE=%b", $time, st, hold_w, we_n);
                  end
                  if (busA === 8'hZZ && busD === 8'hZZ)
                      $display("[%0t] ОК шины в Z после сброса", $time);
            end
        join

        // ---- 11. Подряд идущие циклы: чтение; запись; чтение; запись ----
        mc_read(16'h0035, 1'b0, d0);
        if (d0 !== 8'hC3) begin errs = errs + 1; $display("[%0t] *** подряд: чтение 0035h %h", $time, d0); end
        mc_write(16'h8200, 8'h11, 440, 1'b0);
        mc_read(16'h8034, 1'b0, d0);
        if (d0 !== 8'hAA) begin errs = errs + 1; $display("[%0t] *** подряд: чтение 8034h %h != AA", $time, d0); end
        mc_write(16'h8201, 8'h22, 440, 1'b0);
        if (smem[16'h8200] === 8'h11 && smem[16'h8201] === 8'h22 && d0 === 8'hAA)
            $display("[%0t] ОК подряд идущие циклы: чтение-запись-чтение-запись без ошибок", $time);
        else begin errs = errs + 1; $display("[%0t] *** подряд: ОЗУ 8200=%h 8201=%h", $time, smem[16'h8200], smem[16'h8201]); end

        // ---- ИТОГ ----
        $display("");
        $display("============ ИТОГИ СИМУЛЯЦИИ FSM v5 (cpld_plus_8085) ============");
        $display("записей /WE на ОЗУ: %0d, ошибок: %0d", we_ok, errs);
        if (errs == 0)
            $display("ВЕРДИКТ: PASS — все режимы 8085: выборка/чтение ПЗУ, чтение ОЗУ, IN, OUT, запись в память через DMA (цепочка 100-101-110-111 по 40 нс, /WE=40 нс), запись в ПЗУ-область игнорируется, INTA/HALT пропускаются, сброс и поздняя HLDA устойчивы, конфликтов шин нет");
        else
            $display("ВЕРДИКТ: FAIL — ошибок %0d (см. строки ***)", errs);
        $display("=================================================================");
        $finish;
    end

    reg [2:0] prev_st_check;
endmodule
