// =====================================================================
// cpld_plus_8085.v — автомат арбитра шины v5 (по спецификации Gamma/v5gen
// «Спецификация автомата шины (арбитр cpld_plus_8085)» + схема состояний
// + осциллограмма цикла записи, с исправлениями; см. ANALIZ_v5gen.md).
//
// Отличия от R_o4b_v1 (автомат v4):
//  1) Вход в рабочий режим — в середине T2 по ЗАЩЁЛКАННЫМ уровням
//     (WR,IOM) в окне CLK_OUT=1 при признаке ALE_T: декодирование
//     XY = {WR, !(WR^IOM)} и валидация цикла (RD^WR=1 — ровно один
//     строб). Детекторы фронтов RD/WR (спад+подъём) больше не нужны:
//     выходы из циклов — по УРОВНЮ (RD=1 / WR=1) на такте 25 МГц.
//  2) Цепочка DMA короче и детерминированнее (по 1 такту 25 МГц = 40 нс):
//     CPU_WRITE_MEM -> CPLD_SET_ADDR -> CPLD_START_WRITE_MEM (WE=0, 40 нс)
//     -> CPLD_STOP_WRITE_MEM -> CPLD_WAIT_ALE. WE=40 нс (по спеке v5gen,
//     для быстрого SRAM t_AA=15 нс; параметр не вынесен — см. ANALIZ).
//  3) Данные записи защёлкиваются НЕПРЕРЫВНО в окне CLK_OUT=1
//     (4 защёлкивания за полупериод) — самовыравнивание.
//  4) HLDA семплируется 2-каскадно, выход в SET_ADDR — по 0->1 CLK_OUT
//     (первый срез 0->1 ПОСЛЕ детектированной границы такта T3/T4 —
//     ИСПРАВЛЕНИЕ v5gen: без этого при раннем HLDA (модель v3: середина T3)
//     автомат выходил в окне середины T3, когда ЦП ещё вёл ШД до конца T3
//     (+t_HABF до ~210 нс) — перекрытие шин до ~170 нс «войны токов»;
//     спека v3 допускает <= 50 нс. С исправлением выход всегда в середине
//     T4 (или позже — при позднем HLDA автомат ждёт следующее окно
//     CLK_OUT=1), перекрытие шин отсутствует.
//  5) cpu_ad_oe в CPU_WRITE_MEM = 0 (ЦП ведёт AD данными до конца T3) —
//     по снимку схемы v5gen; ША {A, AH, A15} CPLD ведёт с CPLD_SET_ADDR.
//  6) HOLD=1 с входа в CPU_WRITE_MEM (раньше, чем в v4 — на такт) и до
//     конца цепочки DMA (снимок схемы v5gen: 1 в START/STOP); сброс при
//     возврате в WAIT_ALE. ЦП регистрирует HOLD=0 в T5, шину возвращает
//     в середине T6 (модель спеки) — конфликтов нет ни в одной модели
//     сэмплирования HOLD.
//  7) INTA-циклы (RD=WR=1) декодирование блокируют (RD^WR=0) и
//     пропускаются безопасно; ALE_T переносится на следующий цикл.
//     На плате INTA не используется (RST7.5/RST6.5 — внутренний вектор).
//
// Кодирование состояний (8 состояний = 3 триггера), дешёвые термы:
//   HOLD       = state[2]                      (101,100,110,111)
//   in_dma_bus = state[2] & state[1]           (101,110,111 — ША на выводе)
//   in_mem_wr  = state[2]                      (ШД на выводе, память закрыта)
//   WE_n       = ~(state[2]&state[1]&~state[0]) (0 только в 110)
//   cpu_ad_oe  = state[2]&(state[1]|state[0]) | ~state[2]&state[0]
//              (001,011 — данные; 101,110,111 — адрес)
//   Цепочка DMA: 100 -> 101 -> 110 -> 111 -> 000 = state + 1.
//   КОДИРОВАНИЕ БЕЗ ХАЗАРДА: переход WAIT_ALE(000) -> WRITE_MEM(100)
//   меняет ОДИН бит (state[2]); при прежнем кодировании (101=WRITE_MEM)
//   промежуточные коды 100/001 давали статическую 1 на cpu_ad_oe
//   (кратковременное включение драйвера AD против данных ЦП — обнаружено
//   симуляцией, исправление №8 в ANALIZ_v5gen.md).
// Конвенции фаз: CLK_OUT 1->0 = граница такта Tn, 0->1 = середина такта;
// CLK_OUT высокий во второй половине такта (как в v3.0/v4).
// =====================================================================
`timescale 1ns / 1ps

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

    (* fsm_encoding = "compact" *) reg [2:0] state;
    reg       ale_t;        // «адрес защёлкнут, цикл не декодирован»
    reg [7:0] cpld_d_r;

    wire start_decode = clk_high && ale_t && one_strobe;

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
                // Переход в S_SET_ADDR сразу в первой половине T4 (!clk_high) и HLDA активен
                if (!clk_high && hlda_s[0]) begin
                    state   <= S_SET_ADDR;
                end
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
