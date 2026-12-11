// =====================================================================
// cpld_plus_8085_o5f.v — арбитр шины v5, ревизия f = ПЕРЕРАБОТКА HOLD
// (фит o6 от 12-10-2026: XC95108 89/108 МЦ — как у o5e; +4 регистра
// (flot_cnt, hlda_s<1>), −5 упаковочных узлов; см. retro_pcld_top_o5f.rpt).
// Прошла железо: тест памяти OK. Это переименованный cpld_plus_8085_o6
// (та же логика; имя o5f — по нумерации v5gen, для публикации в v5gen).
//
// Изменения против o5e (запрос пользователя: HOLD ближе к началу T2,
// чтобы HLDA появлялся уже в T3):
//  f1) Декод WRITE_MEM — в ПЕРВОЙ ПОЛОВИНЕ T2 (уровень CLK низкий,
//      WR# виден сэмплером с ~+390) вместо окна CLK=1: вход в
//      S_WRITE_MEM@+420, HOLD↑@+420 (o5e: +540). Возраст HOLD к спаду
//      T2/T3 = 220 >= t_HDS 170 ⇒ ЦП принимает HOLD ТЕМ ЖЕ спадом ⇒
//      HLDA↑@+820 = СЕРЕДИНА T3 (o5e: середина T4) — такт выигран.
//  f2) Выход в шину — ПО ФАКТУ ФЛОТАЦИИ, а не по «первому окну»:
//      таймер flot_cnt[2:0] от первого сэмпла hlda_s[1], 6 тактов
//      25 МГц = 240 нс >= t_HABF 210 MAX ⇒ oe↑@+1180 = флотация(+1030)
//      + 150 нс. Конфликт AD УСТРАНЁН: 0 вместо 10 нс×4 у o5e —
//      впервые «ШИНА OK» в tb v5. WE# +1220..+1260 (−160 нс), конец
//      DMA/HOLD↓ +1300 (−160 нс), период циклов 1.92 мкс против 2.24
//      (−14%), тест 13.00 мс против 14.28.
//  f3) Защёлка данных продлена в S_WRITE_MEM с ограничителем
//      flot_cnt==0 — защита от фиксации XX при раннем декоде.
//  Ресурсы: +3 МЦ счётчика флотации — НЕ освободил, а отобрал; но
//  освобождает пропускную способность шины (−320 нс/цикл записи).
// =====================================================================

module cpld_plus_8085 (
    input  wire       clk,        // 25 МГц CPLD
    input  wire       rst,        // глобальный сброс (GSR)
    input  wire       CLKOUT,     // 3,125 МГц от ЦП (асинхронный вход)
    input  wire       ALE,
    input  wire       RDn,
    input  wire       WRn,
    input  wire       IOM,
    input  wire       HLDA,
    inout  wire [7:0] A,          // CPU_AD[7:0] == A0-7 памяти (общая цепь)
    inout  wire [7:0] AH,         // MEM_A[15:8]; AH[7] == A15 (одна цепь)
    inout  wire       A15x,       // селектор ПЗУ/ОЗУ (только чтение)
    inout  wire [7:0] Dm,         // изолированная ШД памяти
    input  wire [7:0] io_rd_data, // данные портов В/В (мультиплексор периферии)
    output wire       CSr_n,
    output wire       OEr_n,
    output wire       CS_n,
    output wire       OE_n,
    output wire       WE_n,
    output wire       HOLD,
    output wire       port_wr_stb,
    output wire [15:0] cpld_a,    // защёлкнутый адрес (периферия портов)
    output wire [7:0]  cpld_d,    // регистр данных (диагностика)
    output wire [2:0]  state_o,   // текущее состояние (диагностика)
    output wire        cpu_ad_oe, // CPLD ведёт CPU_AD (контроль конфликтов)
    output wire        in_mem_wr  // фаза записи (модель заряда ШД)
);

    // ---------------------------------------------------------------
    // 1. Синхронизаторы асинхронных входов (2 каскада, домен 25 МГц).
    //    Уровневые условия используют первый каскад [0] (окно условия
    //    160 нс >> 40 нс такта — пропущенный такт повторяется,
    //    самовыздоровление); HLDA — второй каскад [1] (переход рядом с
    //    моментом решения).
    // ---------------------------------------------------------------
    reg [1:0] clkout_s, ale_s, rdn_s, wrn_s, iom_s, hlda_s;

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            clkout_s <= 2'b00;
            ale_s    <= 2'b00;
            rdn_s    <= 2'b11;
            wrn_s    <= 2'b11;
            iom_s    <= 2'b00;
            hlda_s   <= 2'b00;
        end else begin
            clkout_s <= {clkout_s[0], CLKOUT};
            ale_s    <= {ale_s[0],    ALE};
            rdn_s    <= {rdn_s[0],    RDn};
            wrn_s    <= {wrn_s[0],    WRn};
            iom_s    <= {iom_s[0],    IOM};
            hlda_s   <= {hlda_s[0],   HLDA};
        end
    end

    wire clk_high   =  clkout_s[0];        // уровень CLK_OUT (2-я половина такта)
    wire clk_fall   = (clkout_s == 2'b10); // детекция границы такта (1->0)
    wire ale_fall   = (ale_s    == 2'b10); // детекция спада ALE
    wire one_strobe =  rdn_s[0] ^ wrn_s[0];// ровно один строб активен

    // ---------------------------------------------------------------
    // 2. Защёлка адреса CPLD_A[15:0] — прямо по спаду ALE (без латентности)
    // ---------------------------------------------------------------
    reg [15:0] cpld_a_r;
    always @(negedge ALE or posedge rst) begin
        if (rst) cpld_a_r <= 16'h0000;
        else     cpld_a_r <= {AH, A};      // {MEM_A[15:8], CPU_AD[7:0]}
    end
    assign cpld_a = cpld_a_r;

    // ---------------------------------------------------------------
    // 3. Автомат шины: 8 состояний = 3 триггера
    // ---------------------------------------------------------------
    localparam [2:0]
        S_WAIT_ALE  = 3'b000,  // прогноз чтения, всё Hi-Z, память открыта
        S_READ_MEM  = 3'b001,  // выдача CPLD_D на CPU_AD
        S_WRITE_IO  = 3'b010,  // строб портов в окне CLK_OUT=1
        S_READ_IO   = 3'b011,  // выдача io_rd_data на CPU_AD
        S_WRITE_MEM = 3'b100,  // фиксация данных, HOLD=1, ША ещё у ЦП
        S_SET_ADDR  = 3'b101,  // ША на вывод = CPLD_A[15:0]
        S_START_WR  = 3'b110,  // WE=0 (40 нс)
        S_STOP_WR   = 3'b111;  // WE=1, адрес удерживается

    // o6: декод в ПЕРВОЙ ПОЛОВИНЕ T2 (уровень CLK низкий), а не в окне
    // CLK=1 (вторая половина, как в o5e): WR#↓ виден сэмплером с ~+390
    // (каскад 40 нс от +350), уровень CLK низкий до +480 — первый такт
    // 25 МГц с обоими условиями даёт вход в S_WRITE_MEM ~@+420 от T1.
    // HOLD↑@+420 (o5e: +540): к спаду T2/T3 (+640) HOLD возраст 220 >=
    // t_HDS 170 — ЦП принимает HOLD ТЕМ ЖЕ спадом, HLDA↑ в середине T3
    // (+820): на такт раньше o5e (серед T4, +1140).
    wire start_decode = (!clkout_s[0]) && ale_t && one_strobe;

    // ---------------------------------------------------------------
    // o6: ТАЙМЕР ФЛОТАЦИИ — выход в шину ПО ФАКТУ, а не по «первому окну».
    // От первого сэмпла HLDA (2-й каскад hlda_s[1]) отсчитываем 6 тактов
    // 25 МГц (240 нс >= t_HABF 210 MAX по ДШ). При HLDA↑ в середине T3:
    // сэмплер увидит к ~+900 от T1, счётчик дойдёт до 6 к ~+1100, FSM
    // выйдет в SET_ADDR на ~+1140 — на 200 нс РАНЬШЕ o5e (у того выход
    // на гр.T4/T5, +1340) и при этом ГАРАНТИРОВАННО ПОЗЖЕ флотации ЦП
    // (HLDA+210 = +1030): перекрытие драйверов исключено.
    // Цена: 3 триггера (счётчик 3 бита; терминал cnt==6 — комбинационно).
    // Сброс вне S_WRITE_MEM: таймер активен только в фазе ожидания шины.
    // ---------------------------------------------------------------
    reg [2:0] flot_cnt;
    always @(posedge clk or posedge rst) begin
        if (rst)                      flot_cnt <= 3'd0;
        else if (state != S_WRITE_MEM) flot_cnt <= 3'd0;
        else if (flot_cnt == 3'd0) begin
            if (hlda_s[1]) flot_cnt <= 3'd1;      // старт: HLDA увиден (2-й каскад)
        end else if (flot_cnt < 3'd6)
            flot_cnt <= flot_cnt + 3'd1;          // 6 тактов 25 МГц = 240 нс
    end

    (* fsm_encoding = "compact" *) reg [2:0] state;
    reg       ale_t;        // «адрес защёлкнут, цикл не декодирован»
    reg [7:0] cpld_d_r;

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            state    <= S_WAIT_ALE;
            ale_t    <= 1'b0;
            cpld_d_r <= 8'h00;
        end else begin
            case (state)
            S_WAIT_ALE: begin
                if (ale_fall) begin
                    cpld_d_r <= Dm;   // спекулятивный прогноз чтения
                    ale_t    <= 1'b1;
                end
                // Фиксация данных записи в первой половине T2 (CLK_OUT=0, WR=0),
                // пока шина AD стабильна и автомат ещё не перешёл в S_WRITE_MEM
                if ((clkout_s[0] == 1'b0) && (wrn_s[0] == 1'b0)) begin
                    cpld_d_r <= A;
                end					 
                if (start_decode) begin
                    ale_t <= 1'b0;
                    case ({wrn_s[0], ~(wrn_s[0] ^ iom_s[0])})
                        2'b00: state <= S_WRITE_IO;  // WR=0, IOM=1
                        2'b01: state <= S_WRITE_MEM; // WR=0, IOM=0
                        2'b10: state <= S_READ_MEM;  // WR=1, IOM=0
                        2'b11: state <= S_READ_IO;   // WR=1, IOM=1
                    endcase
                end
            end

            S_READ_MEM, S_READ_IO:
                if (rdn_s[0]) state <= S_WAIT_ALE;   // уровень RD=1

            S_WRITE_IO:
                if (wrn_s[0]) state <= S_WAIT_ALE;   // уровень WR=1

            S_WRITE_MEM: begin
                // o6a: продолжение защёлкивания данных — в o5e окно
                // (CLK=0 && WR=0, первая половина T2) обрывалось уходом из
                // WAIT_ALE при декоде; при раннем декоде (+420, до данных
                // на шине +420..+460) арбитр запомнил бы XX. Ограничитель
                // flot_cnt==0: после старта таймера (~+900) до latch дело
                // не доходит — защита от перезаписи XX на +1020 (ЦП снял
                // данные в +970, oe держит до флотации +1030).
                if ((clkout_s[0] == 1'b0) && (wrn_s[0] == 1'b0) && (flot_cnt == 3'd0))
                    cpld_d_r <= A;
                // o6b: выход в шину — ПО ФАКТУ ФЛОТАЦИИ (240 нс от первого
                // сэмпла HLDA >= t_HABF 210 MAX): устраняет конфликт 10..30 нс
                // o5e (включение драйверов до отпускания ЦП). Выход на ~+1140
                // — на 200 нс раньше o5e (+1340), перекрытие исключено.
                if (flot_cnt == 3'd6)
                    state <= S_SET_ADDR;
            end

            S_SET_ADDR: state <= state + 2'd1;       // 101 -> 110 (40 нс ША)
            S_START_WR: state <= state + 2'd1;       // 110 -> 111 (WE=0 40 нс)
            S_STOP_WR:  state <= state + 2'd1;       // 111 -> 000 (+40 нс адрес)
            default:    state <= S_WAIT_ALE;
            endcase
        end
    end

    assign cpld_d  = cpld_d_r;
    assign state_o = state;

    // ---------------------------------------------------------------
    // 4. Управление шинами и памятью (дешёвые термы кодирования)
    // ---------------------------------------------------------------
    //wire in_dma_bus = state[2] & state[1];               // 101,110,111
	 wire in_dma_bus = state[2] & (state[1] | state[0]);    // (включает ША в S_SET_ADDR=101, S_START_WR=110 и S_STOP_WR=111)

    assign in_mem_wr = state[2];                         // 101,100,110,111
    assign OEr_n     = in_mem_wr;
    assign OE_n      = in_mem_wr;
    assign WE_n      = ~(state[2] & state[1] & ~state[0]); // 0 только в 110
    assign HOLD      = state[2];
    assign port_wr_stb = (state == S_WRITE_IO) && clk_high;

    wire active_a15 = (state == S_WAIT_ALE) ? A15x : cpld_a_r[15];
    assign CSr_n = active_a15;   // 0 = ПЗУ (0000h..7FFFh)
    assign CS_n  = ~active_a15;  // 0 = ОЗУ (8000h..FFFFh)

    assign cpu_ad_oe = (state[2] & (state[1] | state[0])) | (~state[2] & state[0]);
	 
    // Выходной мудьтиплексор на AD[7:0]
	 wire [7:0] cpu_ad_out = in_dma_bus ? cpld_a_r[7:0] : (state[1] ? io_rd_data : cpld_d_r);
								  
    assign A  = cpu_ad_oe ? cpu_ad_out : 8'hZZ;
    assign AH = in_dma_bus ? cpld_a_r[15:8] : 8'hZZ;
    assign Dm = in_mem_wr  ? cpld_d_r      : 8'hZZ;

endmodule
