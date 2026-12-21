`timescale 1ns / 1ps
// =====================================================================
// tb_io_read_uni.v — стенд цикла ЧТЕНИЯ (IN порта / чтения памяти, S_READ)
// для арбитра cpld_plus_8085 (серия o5e..o5ks41f). ДО ЭТОЙ РЕВИЗИИ в серии
// были стенды записи (tb_io_uni), DMA-записи (tb_i8085_dma_write_v2/v4) и
// поллинга (tb_uart_poll с IN 04h «вслепую», без проверки данных на AD);
// ОТДЕЛЬНОГО стенда цикла чтения со строгой ДШ-геометрией RD# и потоковой
// проверкой выдаваемых данных НЕ БЫЛО.
//
// Модель памяти (электрика платы, MEMORY_MAP §4 / SCHEMATIC §7):
//   SRAM UM61512AK-15: /CE = CS_n (по A15), /OE = #OE (от CPLD);
//   A-сети идут от ЦП на память напрямую (медь). Для наблюдаемости
//   спекулятивной предвыборки модель ОЗУ держит /OE постоянно активным
//   (перемычка платы): данные появляются через t_AA после смены A15x
//   (A15 живой с ЦП), снятие через t_OH после смены CS. t_AA = 15 нс.
//
// ПРОВЕРЯЕТСЯ (уровни как у tb_io_uni):
//   1) IN порта (IOM=1): в S_READ арбитр выдаёт io_rd_data на AD всё окно
//      RD#=0 по тактам cpld_clk: tickOk/tickBad/tickX (счётчик тиков);
//   2) чтение памяти (IOM=0): арбитр выдаёт cpld_d_r — предвыборку с ALE↓
//      (захват Dm «спекулятивный прогноз», parse_wavedrom п.9 серии);
//      проверяем: значение захваченного байта (capOk/capWrong/capX отн.
//      эталона ОЗУ по текущему A15x) и его смену при бэк-ту-бэк циклах;
//   3) конфликт драйверов ЦП/арбитра на AD (cont);
//   4) отпускаение AD после RD#↑ (relLate — арбитр ещё держит шину,
//      когда ЦП начал новый адрес);
//   5) ширина окна выдачи арбитра (onMin/onMax+RD#↓).
//
// ДШ-геометрия цикла чтения (сетка tb_io_uni):
//   T1: ALE↑ (t_LL низко), адрес валиден t_AL до ALE↓, держится t_LA;
//   RD#↓ = ALE↓ + t_LC (плюсарг LC, 130 стенд / 40..300 стресс);
//   RD# низко RRL нс (плюсарг: 440 стенд / 600 — у конца T3);
//   RD#↑, шина ЦП Z через t_CA.
//   GAP между циклами: 640 (полный ритм) / 0 — бэк-ту-бэк стресс.
// =====================================================================
module tb_io_read_uni;

    // ---- ДШ-тайминги ----
    localparam real T_CPLD_HALF = 20.0;
    localparam real T_CLK       = 320.0;
    localparam real t_X1C       = 15.0;
    localparam real t_LL   = T_CLK/2 - 20.0;
    localparam real t_AL   = 115.0;
    localparam real t_LCK  = T_CLK/2 - 60.0;
    localparam real t_LA   = T_CLK/2 - 60.0;
    localparam real t_CA   = 120.0;
    localparam real tr = 30.0, tf = 30.0;
    localparam real T_AA  = 15.0;   // t_AA SRAM (данные после смены адреса)
    localparam real T_OH  = 10.0;   // t_OH SRAM (данные держатся после CS)

    // ---- тактирование + фазовый сдвиг ----
    reg cpld_clk = 1'b0;
    reg [1:0] x1_div = 2'b00;
    reg X1 = 1'b0;
    reg CLK_OUT = 1'b0;
    reg reset_in = 1'b1;

    real ph0 = 0.0;
    initial begin
        forever #(T_CPLD_HALF) cpld_clk = ~cpld_clk;
    end
    initial begin
        forever #40.0 begin
            x1_div = x1_div + 1;
            X1 <= #5.0 x1_div[1];
        end
    end
    initial forever @(negedge X1) CLK_OUT <= #t_X1C ~CLK_OUT;

    // ---- плюсарги ----
    real lc  = 130.0;
    real rrl = 440.0;
    real gap = 640.0;
    integer vcdon = 0;
    integer nbyte = 8;
    integer b2b  = 0;
    initial begin
        if ($value$plusargs("PHASE=%f", ph0)) ;
        if ($value$plusargs("LC=%f", lc)) ;
        if ($value$plusargs("RRL=%f", rrl)) ;
        if ($value$plusargs("GAP=%f", gap)) ;
        if ($value$plusargs("VCD=%d", vcdon)) ;
        if ($value$plusargs("NBYTE=%d", nbyte)) ;
        if ($value$plusargs("B2B=%d", b2b)) ;
        #(ph0);
        X1 = 1'b0; CLK_OUT = 1'b0; x1_div = 0;
    end

    // ---- интерфейс ЦП ----
    reg  ALE = 1'b0, RDn = 1'b1, WRn = 1'b1, IOM = 1'b0, HLDA = 1'b0;
    reg  [7:0] cpu_ad_reg = 8'h00;
    reg  [7:0] cpu_ah_reg = 8'h00;
    reg  cpu_ad_oe = 1'b0, cpu_ah_oe = 1'b0;
    wire [7:0] AD = cpu_ad_oe ? cpu_ad_reg : 8'hZZ;
    wire [7:0] AH = cpu_ah_oe ? cpu_ah_reg : 8'hZZ;
    wire A15x = AH[7];

    // ---- DUT ----
    wire CSr_n, OEr_n, CS_n, OE_n, WE_n, HOLD, port_wr_stb, cpu_ad_oe_a, in_mem_wr;
    wire [7:0] cpld_d;
    wire [15:0] cpld_a;
    wire [2:0] state_o;
    wire [7:0] io_rd_data = 8'hA5;

    cpld_plus_8085 u_dut (
        .clk(cpld_clk), .rst(reset_in), .CLKOUT(CLK_OUT), .ALE(ALE),
        .RDn(RDn), .WRn(WRn), .IOM(IOM), .HLDA(HLDA),
        .A(AD), .AH(AH), .A15x(A15x), .Dm(Dm),
        .io_rd_data(io_rd_data),
        .CSr_n(CSr_n), .OEr_n(OEr_n), .CS_n(CS_n), .OE_n(OE_n), .WE_n(WE_n),
        .HOLD(HOLD), .port_wr_stb(port_wr_stb),
        .cpld_a(cpld_a), .cpld_d(cpld_d),
        .state_o(state_o), .cpu_ad_oe(cpu_ad_oe_a), .in_mem_wr(in_mem_wr)
    );

    // ---- модель ОЗУ: /CE по A15x (живой), /OE постоянно активен (перемычка) ----
    // Медь: адрес ОЗУ = {AH, AD}; валидна, пока ЦП держит драйверы (cpu_oe=1).
    // Данные появляются через t_AA после валидного адреса, держатся t_OH после CS↑.
    reg [7:0] ram_q [0:15];
    reg [7:0] ram_out = 8'hZZ;
    integer ai;
    initial begin
        for (ai = 0; ai < 16; ai = ai + 1) ram_q[ai] = ai * 17 + 3; // шаблон 03/14/25/...
    end
    reg cpu_oe_q = 1'b0;
    always @(cpu_ad_oe or cpu_ah_oe) cpu_oe_q <= cpu_ad_oe && cpu_ah_oe;
    wire [15:0] ram_addr = {AH, AD};
    always @(posedge cpu_oe_q) begin
        if (A15x === 1'b1) begin
            #(T_AA); ram_out <= ram_q[ram_addr[3:0]];
        end
    end
    always @(negedge cpu_oe_q) begin
        #(T_OH); ram_out <= 8'hZZ;
    end
    wire [7:0] Dm = ram_out;

    // ---- счётчики ----
    integer tick_io_ok = 0, tick_io_bad = 0, tick_io_x = 0;   // IN: AD против io_rd_data
    integer tick_mem_ok = 0, tick_mem_bad = 0, tick_mem_x = 0; // MEM: AD против cap-эталона
    integer cont = 0, rel_late = 0;
    integer cycles = 0, io_cycles = 0, mem_cycles = 0;
    real t_rd_fall = 0.0;
    real on_min = 1e9, on_max = 0.0;
    real t_first_on = 0.0;
    integer cap_ok = 0, cap_wrong = 0, cap_x = 0;
    reg [7:0] cap_ref = 8'h00;      // что ДОЛЖЕН захватить арбитр (Dm на ALE↓)
    reg [7:0] cap_seen = 8'h00;     // что реально на Dm в ALE↓ (сэмпл DUT)

    // захват арбитра: Dm в момент ALE↓ (ale_fall в DUT срабатывает на след. clk)
    always @(negedge ALE) begin
        cap_seen = Dm;
        cap_ref  = A15x ? ram_q[ram_addr[3:0]] : 8'hZZ;
        if (Dm === 8'hZZ || ^Dm === 1'bx) cap_x = cap_x + 1;
        else if (Dm === cap_ref) cap_ok = cap_ok + 1;
        else cap_wrong = cap_wrong + 1;
    end

    // конфликты драйверов AD: ЦП-модель включена, и арбитр держит шину
    always @(cpu_ad_oe or cpu_ad_oe_a) begin
        if (cpu_ad_oe && cpu_ad_oe_a) cont = cont + 1;
    end

    // тики валидности AD в окне RD#=0 (posedge cpld_clk — семантика ЦП-выборки)
    always @(posedge cpld_clk) begin
        if (!RDn && !reset_in) begin
            if (AD === 8'hZZ || ^AD === 1'bx) begin
                if (IOM) tick_io_x = tick_io_x + 1; else tick_mem_x = tick_mem_x + 1;
            end else if (IOM) begin
                if (AD === io_rd_data) tick_io_ok = tick_io_ok + 1;
                else tick_io_bad = tick_io_bad + 1;
            end else begin
                if (AD === cap_ref) tick_mem_ok = tick_mem_ok + 1;
                else tick_mem_bad = tick_mem_bad + 1;
            end
        end
    end

    // ---- цикл чтения (Memory/IO Read по ДШ) ----
    // Драйверы ЦП включаются ДО ALE↑ (медь адреса валидна t_AL=115 до ALE↓),
    // как на реальной плате; снимаются после RD#↑ + t_CA.
    task cpu_read(input [7:0] port, input is_io);
        begin
            IOM <= is_io;
            WRn <= 1'b1;
            RDn <= 1'b1;
            // адрес на меди: старший байт задаём заранее (A15 определяет CS)
            cpu_ah_reg <= is_io ? {1'b0, port} : 8'h80;
            cpu_ad_reg <= port;
            cpu_ad_oe  <= 1'b1;
            cpu_ah_oe  <= 1'b1;
            @(negedge CLK_OUT);
            fork
                begin
                    #(T_CLK - ((tr + t_LL + tf) + t_LCK));
                    ALE <= 1'b1;
                    #(t_LL + tf);
                    ALE <= 1'b0;
                    #(t_LCK - 20.0);              // t_LA после ALE↓: ЦП отпускает AD
                    cpu_ad_oe <= 1'b0;             // (медь разделена буфером CPLD)
                    #(lc - (t_LCK - 20.0));
                    RDn <= 1'b0;
                    #(rrl);
                    RDn <= 1'b1;
                    #(t_CA);
                    cpu_ah_reg <= 8'hxx;
                    #1.0;
                    cpu_ah_oe <= 1'b0;
                    IOM <= 1'b0;
                end
                begin
                    // переходный X на драйвере, затем стабильный адрес (медь)
                    #((T_CLK - tr - t_LCK) + t_LA);
                    cpu_ad_reg <= 8'hxx;
                    #(t_LL + 40.0);
                    cpu_ad_reg <= port;   // стабильный адрес до конца T1
                end
            join
        end
    endtask

    // ---- сценарий: nbyte чтений памяти + nbyte IN; B2B=1 убирает паузы ----
    // PIPE=1: жёсткий конвейер — ALE↓ следующего цикла приходит ДО RD#↑
    // предыдущего (state ещё S_READ) — накрывает снятый в o5ks41f гейт
    // S_IDLE на захвате cpld_d_r <= Dm по ale_fall.
    integer i;
    integer pipe = 0;
    initial begin
        if ($value$plusargs("PIPE=%d", pipe)) ;
        if (vcdon) begin
            $dumpfile("tb_io_read_uni.vcd");
            $dumpvars(0, tb_io_read_uni);
        end
        repeat (10) @(posedge cpld_clk);
        reset_in <= 1'b0;
        repeat (4) @(posedge CLK_OUT);

        for (i = 0; i < nbyte; i = i + 1) begin
            if (pipe) begin
                // Конвейер: доп. ALE инжектится ПАРАЛЛЕЛЬНО читающему циклу —
                // ALE↓ приходится на открытый S_READ (RD# ещё низок). Захват
                // cpld_d_r <= Dm по этому ale_fall и есть различие e/f:
                // e гейтит state==S_IDLE (пропускает захват), f хватает всегда.
                fork
                    cpu_read(8'h04, 1'b0);          // цикл чтения SRAM
                    begin
                        #(T_CLK * 0.55);               // середина T2: RD#=0, state=S_READ
                        cpu_ah_reg <= 8'h80; cpu_ah_oe <= 1'b1;
                        cpu_ad_reg <= 8'h11; cpu_ad_oe <= 1'b1;
                        ALE <= 1'b1;
                        #(t_LL + tf);
                        ALE <= 1'b0;                 // ale_fall вне IDLE!
                        #(300.0);
                        cpu_ad_oe <= 1'b0; cpu_ah_oe <= 1'b0;
                    end
                join
            end else begin
                cpu_read(8'h04, 1'b0);         // чтение SRAM (IOM=0, A15=1)
            end
            #(b2b ? 0.0 : gap);
            cpu_read(8'h04, 1'b1);         // IN порта (IOM=1)
            #(b2b ? 0.0 : gap);
        end

        repeat (5) @(posedge CLK_OUT);
        #2000.0;
        $display("RD-RESULT cycles=%0d io=%0d mem=%0d capOk=%0d capWrong=%0d capX=%0d ioTickOk=%0d ioTickBad=%0d ioTickX=%0d memTickOk=%0d memTickBad=%0d memTickX=%0d cont=%0d relLate=%0d onMin+RD=%0.0f onMax+RD=%0.0f PH=%0.1f RRL=%0.0f LC=%0.0f GAP=%0.0f b2b=%0d pipe=%0d",
                 cycles, io_cycles, mem_cycles, cap_ok, cap_wrong, cap_x,
                 tick_io_ok, tick_io_bad, tick_io_x,
                 tick_mem_ok, tick_mem_bad, tick_mem_x,
                 cont, rel_late, on_min, on_max, ph0, rrl, lc, gap, b2b, pipe);
        $finish;
    end

    // учёт циклов и окна выдачи
    always @(negedge RDn) begin
        cycles = cycles + 1;
        t_rd_fall = $realtime;
        if (IOM) io_cycles = io_cycles + 1; else mem_cycles = mem_cycles + 1;
    end
    always @(posedge cpu_ad_oe_a) begin
        if (!reset_in) begin
            if (t_first_on == 0.0) t_first_on = $realtime;
            if (($realtime - t_rd_fall) < on_min) on_min = $realtime - t_rd_fall;
            if (($realtime - t_rd_fall) > on_max) on_max = $realtime - t_rd_fall;
        end
    end
    // позднее отпускание: арбитр держит AD, а ЦП уже выставил новый адрес
    always @(posedge cpu_ad_oe) begin
        if (!reset_in && cpu_ad_oe_a && RDn) rel_late = rel_late + 1;
    end
endmodule
