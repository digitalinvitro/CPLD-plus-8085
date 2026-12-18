// cpld_plus_8085_o5m4v2.v — o5k + ПОЛНОЕ ИСПРАВЛЕНИЕ IO-записи:
//   (a) T3-захват: cpld_d_r <= A при (CLKOUT==1 && wrn_s==0) — и в
//       S_WAIT_ALE, и повторно в S_WRITE_IO (окно живёт весь полутакт
//       T3/T4: данные по ДШ уже на шине, X-захват невозможен);
//   (b) ОДНОКРАТНЫЙ строб порта: port_wr_stb = S_WRITE_IO && clkout_s
//       && !stb_fired — по ЗАРЕГИСТРИРОВАННОМУ уровню (задержка 1 такт
//       25МГц от сырого CLKOUT=1): в момент строба cpld_d_r уже
//       обновлён предыдущим тактом => din порта валиден даже при
//       коротком t_WD чипа; T4-двойной строб устранён (stb_fired).
//   Ресурсы: +1 МЦ (stb_fired), clkout_s уже есть в k-базисе... НЕТ:
//   в o5k синхронизатор CLKOUT демонтирован (h1) => +1 МЦ на clkout_s
//   возвращается. Итого +2 МЦ к o5k: stb_fired + clkout_s.
//
// =====================================================================
// cpld_plus_8085_o5k.v — арбитр v5, ревизия k = o5j + РАННЕЕ СНЯТИЕ HOLD:
//   РЕВИЗИЯ k (k1): HOLD снимается не по завершении цепочки арбитра
//   (state[2] → 0 в S_STOP_WR→S_WAIT_ALE), а ПО ФАКТУ hlda_s — выхода
//   синхронизатора HLDA. Гвард самозамыкающийся: hlda_s=1 доказывает, что
//   ЦП УЖЕ защёлкал HOLD по спаду CLK (t_HDS выдержан) и выдал HLDA —
//   значит шина у арбитра по всем правилам ДШ, и запрос HOLD больше не нужен.
//   ЦП видит HOLD↓ на СВОЕЙ сетке (выборка по спаду CLK с t_HDS=170),
//   снимает HLDA и на 2 такта раньше готовит следующий цикл.
//   Экономия в p-терме: HOLD = state[2] & ~hlda_s — вместо одного входа
//   state[2] терм получает второй вход (~hlda_s): +1 вход FB, +0 МЦ, +0 рег.
//   ДШ-контроль: HOLD↓ не раньше hlda_s↑ (= HLDA + 1 такт 25 МГц);
//   t_HDS для следующей выборки не зависит от этого плеча.
//   ВНИМАНИЕ: цепочка WE# арбитра НЕ меняется — HOLD снимается только как
//   запрос; состояния S_SET_ADDR..S_STOP_WR проходят как раньше.
//
// cpld_plus_8085_o5j.v — арбитр v5, ревизия j = o5g + вариант «h» из
// анализа уровневого использования входов:
//   РЕВИЗИЯ j = i + (j1): ДЕКОД читает СЫРОЙ IOM ногу (iom_s демонтирован):
//   case ({wrn_s, ~(wrn_s ^ IOM)}). Защёлка данных осталась гейтовой
//   по уровню CLK_OUT и СЫРОМУ WRn (не wrn_s).
//   СИНХРОНИЗАТОР CLKOUT ДЕМОНТИРОВАН. clkout_s не существует; там, где
//   автомат читал сэмпл CLK_OUT (окна «первая половина T2/T3»), он читает
//   СЫРОЙ УРОВЕНЬ ноги CLK_OUT (вход CPLD, без регистра):
//     - start_decode = !CLKOUT & ale_t & one_strobe        (гейт такта ЦП)
//     - защёлка данных записи: !CLKOUT & !WRn             (уровень)
//     - port_wr_stb: уровень CLKOUT=1 в S_WRITE_IO
//   Обоснование (фазовый свип PHASE 0..35, tb_i8085_dma_write_v2):
//   полтакта CLK_OUT = 160 нс = 4 такта CPLD; глушина сигнала не
//   короче 4 тактов, «сырой уровень в терме + вход в CLB-терм» меняет
//   момент срабатывания максимум на 1 такт 25 МГц (40 нс) и НЕ создаёт
//   новых глитчей, потому что глитч на входе ЦП длится нс — а term
//   защищён ale_t (гвард: ALE уже был, декод ещё не сделан).
//   Экономия: −1 МЦ (узел clkout_s) и −1 вход из уравнений start_decode
//   и защёлки данных (FB-давление).
//
//   ВАЖНО: это ИССЛЕДОВАТЕЛЬСКИЙ вариант — проверка гипотезы «уровень
//   вместо среза» на точном BFM. Ревизия для прошивки выбирается по
//   таблице свипа.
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
    // 1. Синхронизаторы асинхронных входов — БЕЗ CLKOUT (h1).
    //    CLKOUT используется ТОЛЬКО уровнем в термах (см. ниже).
    // ---------------------------------------------------------------
    reg clkout_s, ale_s, rdn_s, wrn_s, hlda_s;

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            clkout_s <= 1'b0;
            ale_s    <= 1'b0;
            rdn_s    <= 1'b1;
            wrn_s    <= 1'b1;
            hlda_s   <= 1'b0;
        end else begin
            clkout_s <= CLKOUT;
            ale_s    <= ALE;
            rdn_s    <= RDn;
            wrn_s    <= WRn;
            hlda_s   <= HLDA;
        end
    end

    wire ale_fall   = ale_s & ~ALE;     // g3: спад ALE (1 регистр + прямой вход)
    wire one_strobe = rdn_s ^ wrn_s;    // ровно один строб активен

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

    // h1: декод в ПЕРВОЙ ПОЛОВИНЕ T2 — по СЫРОМУ уровню CLK_OUT (не clkout_s).
    // Полтакта ЦП = 160 нс = 4 такта CPLD: уровень стабилен в момент
    // сэмплирования тактом 25 МГц; ale_t — гвард (декод один раз за цикл).
    wire start_decode = ale_t && one_strobe;   // i1: без CLK-гейта

    // ---------------------------------------------------------------
    // g1: ТАЙМЕР ФЛОТАЦИИ 2 бита + MSB в ale_t (без изменений от o5g)
    // ---------------------------------------------------------------
    reg [1:0] flot_cnt;
    always @(posedge clk or posedge rst) begin
        if (rst)                       flot_cnt <= 2'd0;
        else if (state != S_WRITE_MEM)  flot_cnt <= 2'd0;
        else if (ale_t) begin           // раунд 2: 4 -> 5 -> 6
            if (flot_cnt < 2'd2)        flot_cnt <= flot_cnt + 2'd1;
        end else begin                 // раунд 1: 1 -> 2 -> 3 (+wrap)
            if (flot_cnt == 2'd0) begin
                if (hlda_s) flot_cnt <= 2'd1;        // старт: HLDA увиден (g2, 1 каскад)
            end else if (flot_cnt < 2'd3)
                flot_cnt <= flot_cnt + 2'd1;
            else
                flot_cnt <= 2'd0;                    // перенос 3->0 (ale_t<=1 тем же тактом в FSM)
        end
    end

    (* fsm_encoding = "compact" *) reg [2:0] state;
    reg       ale_t;        // WAIT_ALE: «адрес защёлкнут, не декодирован»;
                            // S_WRITE_MEM: MSB таймера (g1) — роли не пересекаются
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
                // m4v2(a): фиксация данных записи В T3 (CLK_OUT=1, WR=0) —
                // в T2 шина плавает (адрес снят, данные ещё не пришли)
                if ((CLKOUT == 1'b1) && (wrn_s == 1'b0)) begin
                    cpld_d_r <= A;
                end
                if (start_decode) begin
                    ale_t <= 1'b0;
                    case ({wrn_s, ~(wrn_s ^ IOM)})
                        2'b00: state <= S_WRITE_IO;  // WR=0, IOM=1
                        2'b01: state <= S_WRITE_MEM; // WR=0, IOM=0
                        2'b10: state <= S_READ_MEM;  // WR=1, IOM=0
                        2'b11: state <= S_READ_IO;   // WR=1, IOM=1
                    endcase
                end
            end

            S_READ_MEM, S_READ_IO:
                if (rdn_s) state <= S_WAIT_ALE;   // уровень RD=1

            S_WRITE_IO: begin
                // m4v2(a): повторный захват в T3/T4 (CLK_OUT=1, WR=0) —
                // то же окно, что в S_WAIT_ALE: X-захват перезаписывается
                if ((CLKOUT == 1'b1) && (wrn_s == 1'b0)) begin
                    cpld_d_r <= A;
                end
                if (wrn_s) state <= S_WAIT_ALE;   // уровень WR=1
            end

            S_WRITE_MEM: begin
                if ((CLKOUT == 1'b0) && (wrn_s == 1'b0) && !ale_t && (flot_cnt == 2'd0))
                    cpld_d_r <= A;
                if (!ale_t && (flot_cnt == 2'd3))
                    ale_t <= 1'b1;
                if (ale_t && (flot_cnt == 2'd2)) begin
                    state <= S_SET_ADDR;
                    ale_t <= 1'b0;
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
    wire in_dma_bus = state[2] & (state[1] | state[0]);    // 101,110,111

    assign in_mem_wr = state[2];                         // 100..111
    assign OEr_n     = in_mem_wr;
    assign OE_n      = in_mem_wr;
    assign WE_n      = ~(state[2] & state[1] & ~state[0]); // 0 только в 110
    // k1: раннее снятие HOLD — по факту защёлки HLDA синхронизатором.
    // Гвард: hlda_s=1 => ЦП принял HOLD и выдал HLDA; запрос выполен — снимаем.
    // Цепочка записи арбитра (S_SET_ADDR..S_STOP_WR) продолжается автономно.
    assign HOLD      = state[2] & ~hlda_s;

    // h1: строб записи порта — СЫРОЙ уровень CLK_OUT (было clkout_s)
    // m4v2(b): однократный строб по ЗАРЕГИСТРИРОВАННОМУ clkout_s:
    // 1 такт после сырого CLKOUT=1 => cpld_d_r уже обновлён
    reg stb_fired;
    always @(posedge clk or posedge rst) begin
        if (rst)                            stb_fired <= 1'b0;
        else if (state != S_WRITE_IO)       stb_fired <= 1'b0;
        else if (clkout_s && !stb_fired)    stb_fired <= 1'b1;
    end
    assign port_wr_stb = (state == S_WRITE_IO) && clkout_s && !stb_fired;

    wire active_a15 = (state == S_WAIT_ALE) ? A15x : cpld_a_r[15];
    assign CSr_n = active_a15;   // 0 = ПЗУ (0000h..7FFFh)
    assign CS_n  = ~active_a15;  // 0 = ОЗУ (8000h..FFFFh)

    assign cpu_ad_oe = (state[2] & (state[1] | state[0])) | (~state[2] & state[0]);

    wire [7:0] cpu_ad_out = in_dma_bus ? cpld_a_r[7:0] : (state[1] ? io_rd_data : cpld_d_r);

    assign A  = cpu_ad_oe ? cpu_ad_out : 8'hZZ;
    assign AH = in_dma_bus ? cpld_a_r[15:8] : 8'hZZ;
    assign Dm = in_mem_wr  ? cpld_d_r      : 8'hZZ;

endmodule
