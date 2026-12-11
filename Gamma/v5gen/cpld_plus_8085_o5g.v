// =====================================================================
// cpld_plus_8085_o5g.v — арбитр v5, ревизия g = o5f с ПОЛНОЙ экономией
// ресурсов (запрос пользователя: «выжимай всё»). Логика шины o5f/o6
// сохранена полностью (HOLD↑@+420, HLDA↑@+820 середина T3, выход в шину
// по факту флотации); сняты лишние триггеры.
//
//  Экономия против o5f (арбитр: 25 узлов -> 22, топ XC95108: 89 -> ~86 МЦ):
//   g1) Таймер флотации 3 -> 2 бита: MSB переиспользует СУЩЕСТВУЮЩИЙ
//       триггер ale_t (в S_WRITE_MEM флаг ale_t свободен — сброшен при
//       декоде). Значение таймера = {ale_t, flot_cnt[1:0]}: раунд 1
//       fc=1..3 (ale_t=0), перенос fc 3->0 выставляет ale_t=1 (значение
//       4), раунд 2 fc=1..2 (5, 6). Терминал ale_t && fc==2'b10 —
//       ТА ЖЕ цена 6 тактов 25 МГц = 240 нс >= t_HABF 210 MAX.
//       Экономия: −1 МЦ (flot_cnt<2>).
//   g2) hlda_s: 2 каскада -> 1 (hlda_s[0]): старт таймера на 40 нс
//       раньше; выход в шину на 40 нс раньше o5f (oe@~+1140 — запас до
//       флотации HLDA+210 остаётся >= 70 нс, худший фазовый случай
//       >= 30 нс против СПЕЦИФИКАЦИИ MAX; 1-каскадная выборка —
//       компромисс экономии, отмечен в анализе).
//       Экономия: −1 МЦ (hlda_s<1>).
//   g3) ale_s: 2 каскада -> 1: детектор спада ALE = ale_s[0] & ~ALE
//       (классический приём CPLD: регистр 40 нс + прямой вход в терме;
//       срабатывание на ТОМ ЖЕ такте, что ловит ALE=0 — на 40 нс раньше
//       двухкаскадного o5f, окно ровно один такт). Ложный ale_t от
//       глитча безопасен: старт декода требует one_strobe — вне цикла
//       RD#=WR#=1, декод заблокирован.
//       Экономия: −1 МЦ (ale_s<1>).
//   g4) Мёртвый код удалён: clk_fall/(clkout_s[1]... объявлены 1-битными
//       (XST и так триммировал их в o5f — RTL теперь честный).
//
//  ЧТО НЕ пожертвовано (границы «выжимания»):
//   - HOLD остался КОМБИНАЦИОННЫМ (state[2]): регистровый HOLD сдвинул бы
//     его на +40 нс, возраст к спаду T2/T3 = 180 >= t_HDS 170 — впритык,
//     без запаса. Не рискуем.
//   - Счёт таймера 6 (не 5): 5 тактов = 200 нс < t_HABF 210 MAX —
//     нарушение ДШ. 6 = минимум, compliant.
//   - cpld_a_r 16 бит — точная карта по фиту 5g (ANALIZ_DISCUSS_cpld_a.md):
//     <0..7> — 8 пиновых FF (A0..A7), <8> слит с пином AH8, <9> живёт как
//     OE шины AH (cpld_a_r<9>_TRST = in_dma_bus), <15> = A15.PIN (селектор
//     банка). [10:14] триммированы. Это НЕ выход на периферию: cpld_a_r[9:0]
//     — внутренняя шина DMA (cpu_ad_out/AH в SET_ADDR..STOP_WR), периферия
//     же питается декодерами от ПИНОВ (A0/A1/A2.PIN) — урезать порт до
//     [2:0] port_addr бессмысленно и хуже (LFBK вместо бесплатных пинов).
//   - Запас на железе: если флотация реального 8085 окажется медленнее
//     модели, терминал на 7 тактов (280 нс) — правка ОДНОЙ строки:
//     fc==2'd2 -> fc==2'd3 в раунде 2 (ветка if (flot_cnt < 2'd2)).
//
//  Тайминг против o5f (VCD-модель tb, HLDA↑@+820 середина T3):
//   HOLD↑@+420, HLDA↑@+820 — без изменений (путь декода не тронут);
//   старт таймера ~+880 (o5f: ~+920); oe↑ ~+1140 (o5f: +1180);
//   WE# ~+1300 (o5f: +1340); конец DMA/HOLD↓ ~+1380 (o5f: +1420).
//  Ожидание по фит-прогнозу (без cpldfit в песочнице — по RTL+отчёту):
//   арбитр 25 -> 22 узла; топ 89 -> 86 МЦ (гарантированные −3);
//   BUF0194/TRST-узлы НЕ затрагиваются (FB1-давление от них — отдельно).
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
    // 1. Синхронизаторы асинхронных входов — ПО ОДНОМУ КАСКАДУ (g2/g3):
    //    уровневые условия читают [0] напрямую (окно 160 нс >> 40 нс);
    //    ale_fall = ale_s & ~ALE (g3, классика CPLD); hlda_s — 1 бит
    //    (g2, старт таймера; отмеченный компромисс — см. шапку).
    // ---------------------------------------------------------------
    reg clkout_s, ale_s, rdn_s, wrn_s, iom_s, hlda_s;

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            clkout_s <= 1'b0;
            ale_s    <= 1'b0;
            rdn_s    <= 1'b1;
            wrn_s    <= 1'b1;
            iom_s    <= 1'b0;
            hlda_s   <= 1'b0;
        end else begin
            clkout_s <= CLKOUT;
            ale_s    <= ALE;
            rdn_s    <= RDn;
            wrn_s    <= WRn;
            iom_s    <= IOM;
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

    // декод в ПЕРВОЙ ПОЛОВИНЕ T2 (уровень CLK низкий), как в o5f:
    // WR#↓ виден сэмплером с ~+390, вход в S_WRITE_MEM ~@+420 от T1,
    // HOLD↑@+420: к спаду T2/T3 (+640) возраст 220 >= t_HDS 170 — ЦП
    // принимает HOLD тем же спадом => HLDA↑ в середине T3 (+820).
    wire start_decode = (!clkout_s) && ale_t && one_strobe;

    // ---------------------------------------------------------------
    // g1: ТАЙМЕР ФЛОТАЦИИ 2 бита + MSB в ale_t. Значение {ale_t,fc}:
    //   старт (fc==0, hlda_s) -> 1 -> 2 -> 3 -> [wrap fc 3->0, ale_t->1]
    //   = 4 -> 5 -> 6(терминал, ale_t && fc==10). 6 тактов = 240 нс
    //   >= t_HABF 210 MAX. Раунд 1 ведёт flot_cnt-блок, выставление
    //   ale_t — FSM-блок (тот же фронт: fc 3->0 и ale_t 0->1 одним
    //   тактом = значение 4). Сброс вне S_WRITE_MEM.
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
                // Фиксация данных записи в первой половине T2 (CLK=0, WR=0)
                if ((clkout_s == 1'b0) && (wrn_s == 1'b0)) begin
                    cpld_d_r <= A;
                end
                if (start_decode) begin
                    ale_t <= 1'b0;
                    case ({wrn_s, ~(wrn_s ^ iom_s)})
                        2'b00: state <= S_WRITE_IO;  // WR=0, IOM=1
                        2'b01: state <= S_WRITE_MEM; // WR=0, IOM=0
                        2'b10: state <= S_READ_MEM;  // WR=1, IOM=0
                        2'b11: state <= S_READ_IO;   // WR=1, IOM=1
                    endcase
                end
            end

            S_READ_MEM, S_READ_IO:
                if (rdn_s) state <= S_WAIT_ALE;   // уровень RD=1

            S_WRITE_IO:
                if (wrn_s) state <= S_WAIT_ALE;   // уровень WR=1

            S_WRITE_MEM: begin
                // продолжение защёлкивания данных (как o5f) с ограничителем
                // «таймер не стартовал» (!ale_t && fc==0): после старта до
                // latch дело не доходит — защита от перезаписи XX.
                if ((clkout_s == 1'b0) && (wrn_s == 1'b0) && !ale_t && (flot_cnt == 2'd0))
                    cpld_d_r <= A;
                // g1: перенос раунда 1 -> 2: ale_t<-1 тем же тактом, что fc 3->0
                if (!ale_t && (flot_cnt == 2'd3))
                    ale_t <= 1'b1;
                // g1/g2: выход в шину ПО ФАКТУ ФЛОТАЦИИ (240 нс от старта
                // на 1-каскадном hlda_s — на 40 нс раньше o5f; гарантия
                // >= HLDA+240 против t_HABF 210 MAX)
                if (ale_t && (flot_cnt == 2'd2)) begin
                    state <= S_SET_ADDR;
                    ale_t <= 1'b0;     // очистка MSB по выходу (не тащим в WAIT_ALE)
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
    assign HOLD      = state[2];
    assign port_wr_stb = (state == S_WRITE_IO) && clkout_s;

    wire active_a15 = (state == S_WAIT_ALE) ? A15x : cpld_a_r[15];
    assign CSr_n = active_a15;   // 0 = ПЗУ (0000h..7FFFh)
    assign CS_n  = ~active_a15;  // 0 = ОЗУ (8000h..FFFFh)

    assign cpu_ad_oe = (state[2] & (state[1] | state[0])) | (~state[2] & state[0]);

    // Выходной мультиплексор на AD[7:0]
    wire [7:0] cpu_ad_out = in_dma_bus ? cpld_a_r[7:0] : (state[1] ? io_rd_data : cpld_d_r);

    assign A  = cpu_ad_oe ? cpu_ad_out : 8'hZZ;
    assign AH = in_dma_bus ? cpld_a_r[15:8] : 8'hZZ;
    assign Dm = in_mem_wr  ? cpld_d_r      : 8'hZZ;

endmodule
