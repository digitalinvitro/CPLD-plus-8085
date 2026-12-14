`timescale 1ns / 1ps

// ==============================================================================
// Поведенческий тестбенч (Bus Functional Model) процессора Intel 8085A / КР1821ВМ85А
// Версия 2.0:
//   - Генерация cpld_clk (25 МГц) для ведомого арбитра cpld_plus_8085
//   - Делители X1 (6.25 МГц) и CLK_OUT (3.125 МГц, T = 320 нс)
//   - Временная диаграмма цикла записи в память строго по ДШ Intel 8085A
//   - Выборка входа HOLD строго по ЗАДНЕМУ ФРОНТУ (спаду 1->0) CLK_OUT с учетом t_HDS
//   - Раздельное моделирование задержки подтверждения (t_HACK) и Hi-Z шин (t_HABF)
//   - Интерактивное удержание T_HOLD до снятия HOLD арбитром + модель ОЗУ 15 нс
// ==============================================================================

module tb_i8085_dma_write_v2;

    // --------------------------------------------------------------------------
    // 1. Временные параметры из даташита Intel 8085A (T = 320 нс @ 3.125 МГц)
    // --------------------------------------------------------------------------
    localparam real T_CPLD_HALF = 20.0;   // 25 МГц (период 40 нс)
    localparam real t_X1C       = 15.0;   // Задержка CLK_OUT от спада X1
    localparam real t_LL        = 140.0;  // Ширина импульса ALE >= 140 нс
    localparam real t_AL        = 120.0;  // Предустановка адреса до спада ALE >= 115 нс
    localparam real t_LCK       = 100.0;  // От 0->1 CLK_OUT (T1) до спада ALE
    localparam real t_LA        = 60.0;   // Удержание младшего адреса после спада ALE >= 50 нс
    localparam real t_LC        = 130.0;  // От спада ALE до спада WRn >= 130 нс
    localparam real t_WDL       = 45.0;   // Предустановка данных до спада WRn >= 40 нс
    localparam real t_CC        = 400.0;  // Ширина активного строба WRn = 0
    localparam real t_WD        = 65.0;   // Удержание данных после подъема WRn >= 60 нс
    localparam real t_CA        = 120.0;  // Удержание старшего адреса после подъема WRn
	 localparam real tr          = 30.0;   // Длительность подьема импульсов 
	 localparam real tf          = 30.0;   // Длительность спада импульсов 
	 localparam real T_CLK       = 320.0;  // Длительность периода сигнала синхронизации процессора
	 localparam real t_AC        = T_CLK-50;
	 localparam real t_AFR       = 0;
	 localparam real t_LDW       = 200;

    // Параметры арбитража HOLD / HLDA (по осциллограмме Intel 8085A):
    localparam real t_HDS       = 170.0;  // Setup time HOLD до СПАДА (1->0) CLK_OUT
    localparam real t_HDH       = 0.0;    // Hold time HOLD после спада CLK_OUT
    localparam real t_HACK      = 110.0;  // Задержка 0->1 HLDA после спада CLK_OUT
    localparam real t_HABF      = 210.0;  // Задержка перехода шин в Hi-Z после спада CLK_OUT

    // --------------------------------------------------------------------------
    // 2. Тактирование и сброс (формируются в BFM процессора и отдаются арбитру)
    // --------------------------------------------------------------------------
    reg cpld_clk = 1'b0;
    reg [1:0] x1_div = 2'b00;
    reg X1 = 1'b0;
    reg CLK_OUT = 1'b0;
    reg reset_in = 1'b1;

    always #T_CPLD_HALF cpld_clk = ~cpld_clk;

    // Делитель 25 МГц -> 6.25 МГц (X1)
    real ph0 = 0.0;   // PHASE: сдвиг X1/CLK_OUT отн. cpld_clk (фазовый свип, 0..35 нс)
    initial begin if ($value$plusargs("PHASE=%f", ph0)) ; end
    always @(posedge cpld_clk) begin
        x1_div <= x1_div + 2'b01;
        X1     <= #(5.0 + ph0) x1_div[1];
    end

    // Делитель 6.25 МГц -> 3.125 МГц (CLK_OUT)
    always @(negedge X1) begin
        CLK_OUT <= #t_X1C ~CLK_OUT;
    end

    // --------------------------------------------------------------------------
    // 3. Сигналы интерфейса Процессор (ведущий) <-> Арбитр CPLD (ведомый)
    // --------------------------------------------------------------------------
    reg         ALE  = 1'b0;
    reg         RDn  = 1'b1;
    reg         WRn  = 1'b1;
    reg         IOM  = 1'b0;
    reg         HLDA = 1'b0;

    reg  [7:0]  cpu_ad_reg = 8'h00;
    reg         cpu_ad_oe  = 1'b0;
    reg  [7:0]  cpu_ah_reg = 8'h00;
    reg         cpu_ah_oe  = 1'b0;

    wire [7:0]  AD;
    wire [7:0]  AH;
    wire        A15x = AH[7];

    assign AD = cpu_ad_oe ? cpu_ad_reg : 8'hZZ;
    assign AH = cpu_ah_oe ? cpu_ah_reg : 8'hZZ;

    // Выходы арбитра CPLD
    wire        HOLD;
    wire        CSr_n, OEr_n;
    wire        CS_n, OE_n, WE_n;
    wire        port_wr_stb;
    wire [7:0]  Dm;
    wire [7:0]  cpld_a;
    wire [7:0]  cpld_d;
    wire [2:0]  state_o;
    wire        arb_ad_oe;
    wire        in_mem_wr;

    // --------------------------------------------------------------------------
    // 4. Экземпляр тестируемого арбитра (cpld_plus_8085)
    // --------------------------------------------------------------------------
    cpld_plus_8085 u_dut (
        .clk         (cpld_clk),
        .rst         (reset_in),
        .CLKOUT      (CLK_OUT),
        .ALE         (ALE),
        .RDn         (RDn),
        .WRn         (WRn),
        .IOM         (IOM),
        .HLDA        (HLDA),
        .A           (AD),
        .AH          (AH),
        .A15x        (A15x),
        .Dm          (Dm),
        .io_rd_data  (8'hFF),
        .CSr_n       (CSr_n),
        .OEr_n       (OEr_n),
        .CS_n        (CS_n),
        .OE_n        (OE_n),
        .WE_n        (WE_n),
        .HOLD        (HOLD),
        .port_wr_stb (port_wr_stb),
        .cpld_a      (cpld_a),
        .cpld_d      (cpld_d),
        .state_o     (state_o),
        .cpu_ad_oe   (arb_ad_oe),
        .in_mem_wr   (in_mem_wr)
    );

    // --------------------------------------------------------------------------
    // 5. Поведенческая модель 15-нс ОЗУ (32 КБ: 8000H - FFFFH) и контроль таймингов
    // --------------------------------------------------------------------------
    reg [7:0] sram_mem [0:32767];
    wire [15:0] phys_addr = {AH, AD};
    reg [15:0] latched_wr_addr;
    reg [7:0]  latched_wr_data;
    real t_we_fall, t_addr_valid;

    assign Dm = (!CS_n && !OE_n && WE_n) ? sram_mem[phys_addr[14:0]] : 8'hZZ;

    always @(phys_addr) begin
        t_addr_valid = $realtime;
    end

    always @(negedge WE_n) begin
        if (!CS_n) begin
            t_we_fall = $realtime;
            latched_wr_addr = phys_addr;
            latched_wr_data = Dm;
            if ((t_we_fall - t_addr_valid) < 10.0) begin
                $display("[ERROR %0t ns] Нарушение предустановки адреса (t_AS = %0.1f нс) перед спадом WE_n!",
                         $realtime, (t_we_fall - t_addr_valid));
            end
        end
    end

    always @(posedge WE_n) begin
        if (!CS_n) begin
            if (($realtime - t_we_fall) < 15.0) begin
                $display("[ERROR %0t ns] Слишком узкий импульс WE_n (%0.1f нс < 15 нс)!",
                         $realtime, ($realtime - t_we_fall));
            end
            if (^phys_addr === 1'bx || ^Dm === 1'bx) begin
                $display("[FATAL %0t ns] Конфликт или X на шинах при записи! ADDR=%h DATA=%h",
                         $realtime, phys_addr, Dm);
            end else begin
                sram_mem[phys_addr[14:0]] = Dm;
                $display("[SRAM WRITE %0t ns] ADDR = %04h <= DATA = %02h (ширина WE_n = %0.1f нс)",
                         $realtime, phys_addr, Dm, ($realtime - t_we_fall));
            end
        end
    end

    // --------------------------------------------------------------------------
    // 6. Аппаратный детектор конфликта драйверов на общей шине AD[7:0]
    // --------------------------------------------------------------------------
    always @(posedge cpld_clk) begin
        if (cpu_ad_oe && arb_ad_oe) begin
            $display("[BUS CONTENTION %0t ns] ВСТРЕЧНОЕ ВКЛЮЧЕНИЕ ДРАЙВЕРОВ на AD[7:0]! CPU=%02h, CPLD=%02h",
                     $realtime, cpu_ad_reg, cpld_a);
        end
    end

    // --------------------------------------------------------------------------
    // 7. Монитор времени предустановки HOLD относительно спада CLK_OUT (t_HDS)
    // --------------------------------------------------------------------------
    real t_hold_rise = -1000.0;
    always @(HOLD) begin
        t_hold_rise = $realtime;
    end

    // --------------------------------------------------------------------------
    // 8. Задача цикла записи в память (Memory Write) по диаграмме Intel 8085A
    // --------------------------------------------------------------------------
    task cpu_mem_write(input [15:0] addr, input [7:0] data);
        reg hold_accepted_t2;
        reg hold_accepted_t3;
        real setup_margin;
        begin
            hold_accepted_t2 = 1'b0;
            hold_accepted_t3 = 1'b0;

            // --- T1: формирование ALE и выставление адреса ---
            @(negedge CLK_OUT); // Граница перед T1

            // Параллельная ветка: смена адреса на данные и строб WRn
            fork
                // Ветка 1: Только управляющие стробы (ALE, IOM, RDn, WRn)
                begin
                    #(T_CLK - (tr + t_LL + tf + t_LCK)); // начало подъема ALE 
                    ALE <= 1'b1;
                    IOM <= 1'b0;
                    RDn <= 1'b1;
                    WRn <= 1'b1;

                    #(tf + t_LL + tr);
                    ALE <= 1'b0; // Спад ALE (1 -> 0) в точке t = 220 нс

                    #t_LC;
                    WRn <= 1'b0; // Спад строба WRn в точке t = 350 нс (через t_LC после ALE)
                end

                // Ветка 2: Только шины адреса и данных (ША и ШАД)
                begin
                    // 1) При подъёме ALE включаем драйверы в состоянии неопределённости 8'hxx:
                    #(T_CLK - (t_LL + tf + t_LCK));
                    cpu_ah_reg <= 8'hxx;
                    cpu_ah_oe  <= 1'b1;
                    cpu_ad_reg <= 8'hxx;
                    cpu_ad_oe  <= 1'b1;

                    // 2) За t_AC до спада WRn снимаем 8'hxx -> выставляем стабильный 16-бит адрес:
                    #((t_LL + tf + t_LC)-t_AC);          // t = 80 нс (ровно за t_AC = 270 нс до WRn)
                    cpu_ah_reg <= addr[15:8];
                    cpu_ad_reg <= addr[7:0];           // Младший адрес держится при спаде ALE (220 нс)!

                    // 3) Через t_LA после спада ALE (t = 270 нс) снимаем младший адрес (переходный процесс):
                    #(t_AL + tf + t_LA); 
                    cpu_ad_reg <= 8'hxx;               // Переходный процесс на ШАД перед данными

                    // 4) За t_WDL до спада WRn (t = 310 нс) устанавливаем стабильные данные:
                    #(t_LDW - t_LA);
                    cpu_ad_reg <= data;                // Данные стабильны за 40 нс до спада WRn!
                end
            join

            //@(posedge CLK_OUT); // Граница перед T2
            // --- T2: выборка входа HOLD по ЗАДНЕМУ ФРОНТУ (спаду 1->0) CLK_OUT ---
            @(negedge CLK_OUT); // Спад CLK_OUT в середине T2
            if (HOLD === 1'b1) begin
                setup_margin = $realtime - t_hold_rise;
                if (setup_margin >= t_HDS) begin
                    hold_accepted_t2 = 1'b1;
                    $display("[CPU %0t ns] HOLD принят на спаде T2 (запас t_HDS = %0.1f нс >= %0.1f нс)",
                             $realtime, setup_margin, t_HDS);
                end else begin
                    $display("[CPU %0t ns] HOLD на спаде T2 не уложился в t_HDS (%0.1f нс < %0.1f нс) -> перенос на спад T3",
                             $realtime, setup_margin, t_HDS);
                end
            end

            // --- T3: завершение WRn и повторная выборка HOLD на спаде T3 ---
            @(negedge CLK_OUT); // Спад CLK_OUT в середине T3
            WRn <= #(t_CC - 320.0 > 0 ? t_CC - 320.0 : 25.0) 1'b1;

            if (!hold_accepted_t2 && (HOLD === 1'b1)) begin
                setup_margin = $realtime - t_hold_rise;
                hold_accepted_t3 = 1'b1;
                $display("[CPU %0t ns] HOLD принят на спаде T3 (запас = %0.1f нс)",
                         $realtime, setup_margin);
            end

            // --- Вход в состояние DMA (T_HOLD), если HOLD был принят ---
                        // --- Вход в состояние DMA (T_HOLD), если HOLD был принят ---
            if (hold_accepted_t2 || hold_accepted_t3) begin : dma_hold_phase
                reg hold_released;
                hold_released = 1'b0;

                // Подтверждение HLDA и отключение шин в Hi-Z от спада T3
                HLDA      <= #t_HACK 1'b1;
                cpu_ad_oe <= #t_HABF 1'b0;
                cpu_ah_oe <= #t_HABF 1'b0;
                IOM       <= #t_HABF 1'bZ;
                RDn       <= #t_HABF 1'bZ;
                WRn       <= #t_HABF 1'bZ;

                // Интерактивное удержание T_HOLD: опрашиваем HOLD на каждом спаде CLK_OUT.
                // Процессор примет снятие HOLD=0 только если HOLD=0 продержался не менее t_HDS до спада CLK_OUT!
                while (!hold_released) begin
                    @(negedge CLK_OUT);
                    if ((HOLD === 1'b0) && (($realtime - t_hold_rise) >= t_HDS)) begin
                        hold_released = 1'b1;
                    end
                end

                // Выход из DMA: снятие HLDA через t_HACK после принятого спада CLK_OUT
                $display("[CPU %0t ns] Арбитр снял HOLD=0 (запас = %0.1f нс), выход из T_HOLD",
                         $realtime, $realtime - t_hold_rise);
                HLDA <= #t_HACK 1'b0;
                IOM  <= #t_HACK 1'b0;
                RDn  <= #t_HACK 1'b1;
                WRn  <= #t_HACK 1'b1;
                #t_HACK;
            end else begin
                // Обычный выход без DMA
                #t_WD;
                cpu_ad_oe <= 1'b0;
                #(t_CA - t_WD);
                cpu_ah_oe <= 1'b0;
            end
        end
    endtask

    // --------------------------------------------------------------------------
    // 9. Сценарий тестирования
    // --------------------------------------------------------------------------
	 integer i;
    initial begin
        $dumpfile("tb_i8085_dma_write_v2.vcd");
        $dumpvars(0, tb_i8085_dma_write_v2);

        // Инициализация ОЗУ нулями
        for (i = 0; i < 32768; i = i + 1) begin
            sram_mem[i] = 8'h00;
        end

        // Сброс
        reset_in = 1'b1;
        repeat (10) @(posedge cpld_clk);
        reset_in = 1'b0;
        repeat (4) @(posedge CLK_OUT);

        $display("=== СТАРТ ТЕСТА 1: Одиночная запись 55H и AAH по адресу 8000H ===");
        cpu_mem_write(16'h8000, 8'h55);
        if (sram_mem[15'h0000] !== 8'h55) $display("[FAIL] Ожидалось 55H, в ОЗУ: %02h", sram_mem[15'h0000]);

        cpu_mem_write(16'h8000, 8'hAA);
        if (sram_mem[15'h0000] !== 8'hAA) $display("[FAIL] Ожидалось AAH, в ОЗУ: %02h", sram_mem[15'h0000]);

        $display("=== СТАРТ ТЕСТА 2: Подряд идущие записи двухбайтного слова (FFFEH, FFFFH) ===");
        cpu_mem_write(16'hFFFE, 8'h01);
        cpu_mem_write(16'hFFFF, 8'h00);

        if (sram_mem[15'h7FFE] === 8'h01 && sram_mem[15'h7FFF] === 8'h00)
            $display("=== УСПЕХ: Все циклы записи с DMA выполнены без ошибок и конфликтов! ===");
        else
            $display("=== ОШИБКА: FFFEH=%02h, FFFFH=%02h ===", sram_mem[15'h7FFE], sram_mem[15'h7FFF]);

        repeat (10) @(posedge CLK_OUT);
        $finish;
    end

endmodule
