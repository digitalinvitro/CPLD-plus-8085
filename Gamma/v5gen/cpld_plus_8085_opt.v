// =====================================================================
// cpld_plus_8085_opt.v — арбитр шины v5, ОПТИМИЗИРОВАННАЯ версия (o5c).
// Drop-in замена cpld_plus_8085.v (то же имя модуля и те же порты).
//
// Причины оптимизации — фит o5b (retro_pcld_top.rpt, XC95108): 96 МЦ.
// Главные находки разбора фита (см. Gamma/v5gen/ANALIZ_FIT_O5.md):
//  1) XST ПЕРЕКОДИРОВАЛ автомат в one-hot: в фите видны 8 триггеров
//     state_FSM_FFd1..FFd8 + буфер BUF_FF3 = 9 МЦ на автомат, хотя в RTL
//     двоичное кодирование (3 бита). Причина — отсутствовал атрибут
//     fsm_encoding="compact" (в базовых R-дизайнах он был). Помимо +6 МЦ
//     это РАЗРЫВ между симуляцией (RTL, двоичный код) и кремнием
//     (one-hot: все выходные уравнения пересобраны из 8 FF, иной профиль
//     глюков при многофазных переходах). Здесь атрибут возвращён.
//  2) 9 FF синхронизаторов при фактически нужных 8: детекции фронтов
//     RD/WR больше нет (декод по уровням), clkout_s[1] нужен был только
//     детектору clk_fall для t3_cnt — теперь t3_cnt тактируется СПАДОМ
//     CLK_OUT (CLK_OUT = выход триггера делителя ЦП, тактируемого от
//     X1/X2 CPLD: это часть синхронного дизайна с большим временем
//     переключения; спад T2/T3 и T3/T4 считает сам домен CLK_OUT).
//  3) Выходы из циклов — по СИНХРОНИЗИРОВАННЫМ rd_s0/wr_s0 (1-я ступень,
//     самовыравнивание: ошибка сэмпла лишь сдвигает выход на 40 нс),
//     а не по «сырым» пинам: в уравнениях состояний нет ни одного
//     асинхронного входа. Декод — по rd_s0/wr_s0/iom_s0 (все устойчивы
//     с T1/T2, окно в середине T2 через 160 нс).
//  4) Строб портов — РЕГИСТРОВЫЙ stb_q (задержка 1 такт 25 МГц от
//     декода WRITE_IO): в o5b комбинационный port_wr_stb = WRITE_IO &
//     clkout_s[0] порождал три хелпера $OpTx$FX_DC$69/70/76 (3 МЦ),
//     таскавших (state & clkout_s[0]) в 12 уравнениях seg/dig и 8 — D.
//     Теперь уравнения периферии = (stb_q & sel & A[i]) | (~... & Q) —
//     2 терма, 4 входа, без хелперов.
//  5) A15 в дешифраторе ПЗУ/ОЗУ — прямой пин (как в o4b: активен только
//     в WAIT_ALE, когда CPLD шину не ведёт; в DMA выбор уже по cpld_a_r).
//
// Кодирование состояний — двоичное с безошибочными переходами:
//   WAIT_ALE=000 -> READ_MEM=001 / WRITE_IO=010 (1 бит); READ_IO=011
//   (2 бита, но в цикле чтения ЦП уже ОТДАЛ шину AD в T2 — короткий
//   глюк cpu_ad_oe без конфликта токов); WRITE_MEM=100 (1 бит —
//   критично: ЦП ведёт AD данными до конца T3); цепочка DMA
//   100->101->110->111->000 (101->110 двухбитный, но /WE ещё не активен
//   и память изолирована — мигание OE адреса безвредно).
//   HOLD = state[2]; in_mem_wr = state[2]; in_dma_bus = state[2]&state[1];
//   WE_n = ~(state[2]&state[1]&~state[0]); cpu_ad_oe как в o5b.
// =====================================================================
`timescale 1ns / 1ps

module cpld_plus_8085 (
    input  wire       clk,        // 25 МГц CPLD
    input  wire       rst,        // глобальный сброс (GSR)
    input  wire       CLKOUT,     // 3,125 МГц от ЦП (квазисинхронный домен)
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
    // 1. Синхронизаторы — 8 FF (было 9): скаляры, чтобы XST не тащил
    //    неиспользуемые ступени векторов. rd_s0/wr_s0/iom_s0 — 1-я
    //    ступень (участвуют в декоде середины T2: стробы стабильны
    //    с границы T1/T2, за 160 нс до окна; одиночный сбой сэмпла
    //    самоисцеляется следующим тактом). ale_s/hlda_s — 2 ступени
    //    (детектор спада ALE / решение о выходе в DMA — события рядом
    //    с моментом защёлки). clk_s0 — окно CLK_OUT=1.
    // ---------------------------------------------------------------
    reg clk_s0, ale_s0, ale_s1, hlda_s0, hlda_s1, rd_s0, wr_s0, iom_s0;

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            clk_s0  <= 1'b0;
            ale_s0  <= 1'b0;  ale_s1  <= 1'b0;
            hlda_s0 <= 1'b0;  hlda_s1 <= 1'b0;
            rd_s0   <= 1'b1;  wr_s0   <= 1'b1;  iom_s0 <= 1'b0;
        end else begin
            clk_s0  <= CLKOUT;
            ale_s0  <= ALE;    ale_s1  <= ale_s0;
            hlda_s0 <= HLDA;   hlda_s1 <= hlda_s0;
            rd_s0   <= RDn;    wr_s0   <= WRn;  iom_s0 <= IOM;
        end
    end

    wire clk_high = clk_s0;                 // окно CLK_OUT=1 (середина такта)
    wire ale_det  = ale_s1 & ~ale_s0;       // детекция спада ALE (2 ступени)

    // ---------------------------------------------------------------
    // 2. Защёлка адреса CPLD_A[15:0] — прямо по спаду ALE (без латентности)
    // ---------------------------------------------------------------
    reg [15:0] cpld_a_r;
    always @(negedge ALE or posedge rst) begin
        if (rst) cpld_a_r <= 16'h0000;
        else     cpld_a_r <= {AH, A};       // {MEM_A[15:8], CPU_AD[7:0]}
    end
    assign cpld_a = cpld_a_r;

    // ---------------------------------------------------------------
    // 3. Автомат: 8 состояний, 3 триггера, ДВОИЧНОЕ кодирование
    //    (атрибут обязателен — иначе XST делает one-hot, см. шапку)
    // ---------------------------------------------------------------
    (* fsm_encoding = "compact" *) reg [2:0] state;

    localparam [2:0]
        S_WAIT_ALE  = 3'b000,  // прогноз чтения, всё Hi-Z, память открыта
        S_READ_MEM  = 3'b001,  // выдача CPLD_D на CPU_AD
        S_WRITE_IO  = 3'b010,  // (строб портов — stb_q в периферии)
        S_READ_IO   = 3'b011,  // выдача io_rd_data на CPU_AD
        S_WRITE_MEM = 3'b100,  // фиксация данных, HOLD=1, ША ещё у ЦП
        S_SET_ADDR  = 3'b101,  // ША на вывод = CPLD_A[15:0]
        S_START_WR  = 3'b110,  // WE=0 (40 нс)
        S_STOP_WR   = 3'b111;  // WE=1, адрес удерживается

    reg       ale_t;      // «адрес защёлкнут, цикл не декодирован»
    reg [7:0] cpld_d_r;
    reg       stb_q;      // строб портов В/В (регистр, +1 такт от декода)

    // Декод середины T2: все входы — регистры. RD/WR активны НИЗКИМ и
    // падают на границе T1/T2, за 160 нс до окна декода, поэтому в окне
    // r_act=~rd_s0 / w_act=~wr_s0 уже установлены. Валидация RD^WR
    // отсекает INTA (оба неактивны) и паузу HALT.
    // Целевое состояние кодируется ВХОДАМИ НАПРЯМУЮ (почти без логики):
    //   READ_MEM=001 (r=1,iom=0), READ_IO=011 (r=1,iom=1),
    //   WRITE_MEM=100 (w=1,iom=0); WRITE_IO=010 выбран унарным битом
    //   state[1] (не {w,iom,r}=110) ради дешёвых термов выходов.
    wire r_act = ~rd_s0;                    // RD активен (низкий)
    wire w_act = ~wr_s0;                    // WR активен (низкий)
    wire dec   = (state == S_WAIT_ALE) && clk_high && ale_t && (r_act ^ w_act);
    wire [2:0] dec_target = w_act ? (iom_s0 ? S_WRITE_IO : S_WRITE_MEM)
                                  : (iom_s0 ? S_READ_IO  : S_READ_MEM);

    // t3_cnt — в домене CLK_OUT, тактируется ПОДЪЁМОМ (середина такта):
    // внутри WRITE_MEM считает середины T2 и T3 и насыщает в 2. Выход в
    // SET_ADDR разрешён только при t3_cnt[1] (прошла середина T3) И в
    // окне CLK_OUT=1 — т.е. не раньше СЕРЕДИНЫ T4, когда ЦП уже отдал
    // шину (защита от «войны токов» при раннем HLDA, исправление v5).
    // Счётчик принадлежит домену CLK_OUT (квазисинхронному: CLK_OUT —
    // триггер делителя ЦП, тактируемого от X1/X2 CPLD), поэтому границ
    // тактов детектировать не нужно — домен считает свои собственные
    // фронты; сброс по state (домен clk) квазисинхронен: state стабилен
    // за 160+ нс до любого фронта CLK_OUT внутри WRITE_MEM.
    reg [1:0] t3_cnt;
    always @(posedge CLKOUT or posedge rst) begin
        if (rst)                                  t3_cnt <= 2'b00;
        else if (state != S_WRITE_MEM)            t3_cnt <= 2'b00;
        else if (!t3_cnt[1])                      t3_cnt <= t3_cnt + 2'b01;
    end

    wire dma_go = (state == S_WRITE_MEM) && clk_high && hlda_s1 && t3_cnt[1];

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            state    <= S_WAIT_ALE;
            ale_t    <= 1'b0;
            cpld_d_r <= 8'h00;
            stb_q    <= 1'b0;
        end else begin
            stb_q <= dec && w_act && iom_s0;      // импульс 40 нс (4 раза за окно)
            case (state)
            S_WAIT_ALE: begin
                if (ale_det) begin
                    cpld_d_r <= Dm;               // спекулятивный прогноз чтения
                    ale_t    <= 1'b1;
                end
                if (dec) begin
                    ale_t <= 1'b0;
                    state  <= dec_target;          // {w,iom,r} почти без логики
                end
            end

            S_READ_MEM, S_READ_IO:
                if (rd_s0) state <= S_WAIT_ALE;   // уровень RD=1 (синхр.)

            S_WRITE_IO:
                if (wr_s0) state <= S_WAIT_ALE;   // уровень WR=1 (синхр.)

            S_WRITE_MEM: begin
                if (clk_high) cpld_d_r <= A;      // фиксация данных в окне
                if (dma_go)   state <= S_SET_ADDR;
            end

            S_SET_ADDR: state <= state + 2'd1;    // 101 -> 110 (40 нс ША)
            S_START_WR: state <= state + 2'd1;    // 110 -> 111 (WE=0 40 нс)
            S_STOP_WR:  state <= state + 2'd1;    // 111 -> 000 (+40 нс адрес)
            default:    state <= S_WAIT_ALE;
            endcase
        end
    end

    assign cpld_d      = cpld_d_r;
    assign state_o     = state;
    assign port_wr_stb = stb_q;

    // ---------------------------------------------------------------
    // 4. Управление шинами и памятью (дешёвые термы кодирования)
    // ---------------------------------------------------------------
    wire in_dma_bus = state[2] & state[1];             // 101,110,111

    assign in_mem_wr = state[2];                       // 100..111
    assign OEr_n     = in_mem_wr;
    assign OE_n      = in_mem_wr;
    assign WE_n      = ~(state[2] & state[1] & ~state[0]); // 0 только в 110
    assign HOLD      = state[2];

    wire active_a15 = (state == S_WAIT_ALE) ? A15x : cpld_a_r[15];
    assign CSr_n = active_a15;   // 0 = ПЗУ (0000h..7FFFh)
    assign CS_n  = ~active_a15;  // 0 = ОЗУ (8000h..FFFFh)

    assign cpu_ad_oe = (state[2] & (state[1] | state[0])) | (~state[2] & state[0]);
    wire [7:0] cpu_ad_out = in_dma_bus ? cpld_a_r[7:0]
                          : (state[1] ? io_rd_data : cpld_d_r);
    assign A  = cpu_ad_oe ? cpu_ad_out : 8'hZZ;
    assign AH = in_dma_bus ? cpld_a_r[15:8] : 8'hZZ;
    assign Dm = in_mem_wr  ? cpld_d_r      : 8'hZZ;

endmodule
