//=====================================================================
// top_dmaram_por6.v v4.0-dmaram v1 - retro_pcld_top + DMA-ЗАПИСЬ В ОЗУ
// (HOLD/HLDA, спека Gamma "Арбитр шин CPLD для Intel 8085A") - 2026-11-30
//=====================================================================
// ПОЧЕМУ ПЕРЕРАБОТАНА ЗАПИСЬ (глубина проблемы, см. Gamma/ и
// Gamma/intel_8085_cpld_bus_arbiter.pdf):
//  1) ТОПОЛОГИЯ ПЛАТЫ (блок-схема Gamma): шина AD0-7 ЦП идет НАПРЯМУЮ
//     на младшие адреса A[7:0] ПЗУ И ОЗУ (внешней защелки НЕТ); шина
//     данных MEM_D[7:0] памяти ИЗОЛИРОВАНА от ЦП (D-пины CPLD);
//     старшие адреса A8-A14 идут с ЦП на память напрямую.
//  2) СЛЕДСТВИЕ: в момент импульса /WE адрес ячейки ОЗУ складывается из
//     AD0-7 (мультиплексированы! в T2 там ДАННЫЕ записи) и A8-A14 ЦП.
//     Память может увидеть полный адрес записи только если КТО-ТО
//     ведет обе части адреса ПОСЛЕ окончания цикла ЦП - а это можно
//     сделать лишь когда ЦП ОТПУСТИЛ шины, т.е. в режиме захвата
//     (DMA): RQM(HOLD)=1 -> AKRQM(HLDA)=1 <=> (ДШ ВМ85А, прим. к
//     выводу 38) AD0-7, A8-15, RD, WR, EI0 в третьем состоянии; возврат
//     шины - только после RQM сниж..
//  3) Дизайны v37G01/v391/v5 делали "writeback" БЕЗ захвата: CPLD вела
//     addr_latch на AD-сетях 40..160 нс после WR#. По ДШ tH(WR-D)=
//     60..100 нс ЦП ЕЩЕ ДЕРЖИТ данные записи на AD0-7 -> бой двух
//     толкателей на шине адреса ОЗУ (сим d1..d4: "AD-КОНФЛИКТ" +
//     "АДРЕС НЕСТАБИЛЕН В ОКНЕ /WE" - реальная ОЗУ декодирует ячейку
//     весь импульс /WE и пишет мусор в случайные ячейки); вторым боем
//     WB4 наезжал на T1 СЛЕДУЮЩЕГО цикла (адрес выборки). Т.е. запись
//     в ОЗУ в v37G01/v391 работала "перетягом" на пределе и по сути
//     была недетерминированной.
//  4) РЕШЕНИЕ (спека Gamma, цикл 4): запись в ОЗУ через DMA-автомат
//     (2 триггера, 4 состояния):
//       WR# (данные стабильны по tSU(WR-D)>=230/420 нс ДШ) -> захват
//       байта, HOLD=1 -> ждать HLDA=1 и спада CLKOUT (шины ЦП в Z
//       гарантированно) -> DMA_WRITE: CPLD ведет ПОЛНЫЙ адрес
//       {AH8-14 = A14-8, AD0-7 = A7-0} (ЦП в Z - боя НЕТ), данные на
//       MEM_D, CS#CS=0, WE=0 на ОДИН период CLKOUT (160 нс >= t_WP) ->
//       WE=1, шины в Z, HOLD=0 -> ждать HLDA=0 -> IDLE. Реакция на ALE
//       блокирована до полного выхода из DMA.
//  5) ЧТЕНИЕ/ПОРТЫ: как в v391 (схема "честного" T1-чтения, она же
//     шаг 0 спеки): ПОКА ALE=1 - полный адрес защелкивается
//     (addr_latch/addr_h/sel15), память ПРЕДОТКРЫВАЕТСЯ на чтение по
//     A15 (успевает выставить байт на MEM_D к спаду ALE), на спаде ALE
//     байт защелкивается в bus_reg и память ЗАКРЫВАЕТСЯ; строб RD -
//     выдача bus_reg на AD-сети, снятие по RD#. Запись в порт -
//     ресэмплинг до WR# (усиление против сэмпла WR# спеки:
//     последнее значение = значение на фронте, но живо к глюкам WR#).
//  6) ПИНЫ: AH8-AH14 (P10/P12/P18/P14/P4/P8/P3) стали INOUT (в обычных
//     циклах входы-Hi-Z, в DMA_WRITE - выходы полного адреса);
//     НОВЫЙ выход HOLD на P81 (CPU нога 39 RQM; раньше пин заземлялся
//     фиттером как unused - в UCF добавить NET "HOLD" LOC="P81").
//  7) ЦЕНА: каждая запись в ОЗУ стоит ЦП ~2-3 машинных цикла (захват
//     шины) - для монитора/тестов несущественно; чтение НЕ замедлено.
//     Ресурс: ~+10 МЦ к v391 (addr_h 7, sel15 1, dma 2, clkout_q 1).
//=====================================================================

module retro_pcld_top #(parameter POR_W = 6,    // не используется (POR - сдвиговый 8 бит); совместимость тестбенча
                        parameter CLK_DIV = 2,  // v3.6: 2+HALF=1 -> 7,14 МГц (CPU 3,57); 4 -> 6,25 (CPU 3,125 - ТУ спеки Gamma)
                        parameter CLK_HALF = 1) (
    input  wire       clk,          // 25 МГц, U1.29 (P29)
    input  wire       RST,          // SW20, U1.1 (P1, GSTR): покой 0, нажатие 1
    input  wire       ALE,          // cpu1 U1.93 (P93), нога 30
    input  wire       WRn,          // cpu2 U1.92 (P92), нога 31
    input  wire       RDn,          // cpu3 U1.91 (P91), нога 32
    input  wire       IOM,          // cpu5 U1.88 (P88), нога 34: 1=IO, 0=память
    input  wire       A15,          // U1.97 (P97) - селектор ПЗУ/ОЗУ
    inout  wire [7:0] A,            // A0=P26 A1=P21 A2=P19 A3=P17 A4=P15 A5=P13 A6=P11 A7=P9 - ШИНА AD0-7 ЦП = A[7:0] ПЗУ/ОЗУ
    inout  wire [7:0] D,            // D0=P30 D1=P32 D2=P35 D3=P36 D4=P34 D5=P31 D6=P27 D7=P22 - ИЗОЛИРОВАННАЯ MEM_D
    output wire       CSr_n,        // P20 /CE_ROM -> U10.22 (flash /CE)
    output wire       OEr_n,        // P16 /OE_ROM -> U10.24
    output wire       CS_n,         // P25 /CE_RAM -> U4.22  (RAM /CE = #CS спеки)
    output wire       OE_n,         // P37 /OE_RAM -> U4.24
    output wire       WE_n,         // P24 /WE_RAM -> U4.29
    output wire       CS1,          // P99 CS(CE2) -> U4.30, константа '1' (=CS спеки)
    output wire       X1,           // P68 cpu21, нога 1: клок ЦП (по CLK_DIV)
    output wire       READY,        // P87 cpu6, нога 35: константа '1'
    output wire       RESET_IN,     // P84 cpu7, нога 36: ~(RST|POR)
    output wire       SID,          // P73 cpu17, нога 5: транзит RX (RIM 20h)
    output wire       TX,           // P39 CH340G.RXD: регистровый транзит SOD (SIM 30h)
    output wire [7:0] seg,          // {dp56,g,f,e,d,c,b,a} = P60/5/66/58/57/61/62/45
    output wire [3:0] dig,          // dig0..3 = P6/63/65/48
    output wire       SND,          // P67 -> BUZZER1.1
    (* keep = "TRUE" *) output wire X2,   // P69 cpu20, нога 2: противофаза X1
    (* keep = "TRUE" *) input wire RSTOUT,    // P70 cpu19, нога 3
    input  wire       SOD,          // P72 cpu18, нога 4 - транзит в TX
    (* keep = "TRUE" *) input wire INTAn,     // P80 cpu11, нога 11
    (* keep = "TRUE" *) input wire HLDA,      // P82 cpu9, нога 38 (AKRQM): 1 <=> шины ЦП в Z
    (* keep = "TRUE" *) input wire CLKOUT,    // P83 cpu8, нога 37: фазировка DMA-записи
    (* keep = "TRUE" *) input wire S0,        // P94 cpu0, нога 29
    (* keep = "TRUE" *) input wire S1,        // P89 cpu4, нога 33
    output wire       HOLD,         // P81 cpu10, нога 39 (RQM): запрос захвата шины для записи в ОЗУ
    (* keep = "TRUE" *) inout wire AH8,       // P10 цепь A8, нога 21: в циклах - вход, в DMA_WRITE - выход A8
    (* keep = "TRUE" *) inout wire AH9,       // P12 цепь A9, нога 22
    (* keep = "TRUE" *) inout wire AH10,      // P18 цепь A10, нога 23
    (* keep = "TRUE" *) inout wire AH11,      // P14 цепь A11, нога 24
    (* keep = "TRUE" *) inout wire AH12,      // P4  цепь A12, нога 25
    (* keep = "TRUE" *) inout wire AH13,      // P8  цепь A13, нога 26
    (* keep = "TRUE" *) inout wire AH14,      // P3  цепь A14, нога 27
    input  wire       RX,           // P38 CH340G.TXD -> SID
    output wire       col0,         // P44 клавиатура KBCOL.0
    output wire       col1,         // P43 KBCOL.1
    output wire       col2,         // P42 KBCOL.2
    output wire       col3,         // P41 KBCOL.3
    input  wire       row0,         // P56 SW1
    input  wire       row1,         // P55 SW5
    input  wire       row2,         // P54 SW9
    input  wire       row3,         // P52 SW13
    input  wire       row4          // P51 SW17
);

  //=============================================================
  // Делитель 25 МГц (наследие v3.9; без изменений).
  // ЦЕЛЕВАЯ ветка g_div2p5: кольцо N=7, X1=7,143 МГц, CPU 3,571 МГц.
  // Ветка CLK_DIV=4 - 6,25 МГц / CPU 3,125 МГц (такт 320 нс = ТУ спеки).
  //=============================================================
  reg [3:0] cnt = 4'd0;
  wire por_ce;
  localparam [3:0] MEV   = CLK_DIV / 2 - 1;
  localparam [3:0] NMOD  = CLK_DIV - 1;
  localparam [3:0] NHALF = (CLK_DIV + 1) / 2;
  reg  x1_q = 1'b1;
  reg  t0_q = 1'b0;
  reg  x1_p = 1'b1;
  reg  x1_n = 1'b0;
  reg  x2_q = 1'b0;
  reg  x2_p = 1'b0;
  reg  r0 = 1'b1;
  reg  r1 = 1'b0;
  reg  r2 = 1'b0;
  reg  r3 = 1'b0;
  reg  r4 = 1'b0;
  reg  r5 = 1'b0;
  reg  r6 = 1'b0;

  generate
    if (CLK_DIV == 2 && CLK_HALF == 1) begin : g_div2p5
      always @(posedge clk) begin
        r0 <= (r6 & ~r0 & ~r1 & ~r2) | (~r0 & ~r1 & ~r2 & ~r3 & ~r4 & ~r5 & ~r6);
        r1 <= r0 & ~r1 & ~r2 & ~r3;
        r2 <= r1 & ~r2 & ~r3 & ~r4;
        r3 <= r2 & ~r3 & ~r4 & ~r5;
        r4 <= r3 & ~r4 & ~r5 & ~r6;
        r5 <= r4 & ~r5 & ~r6 & ~r0;
        r6 <= r5 & ~r6 & ~r0 & ~r1;
      end
      always @(negedge clk)
        if (r3)      x1_n <= 1'b1;
        else if (r4) x1_n <= 1'b0;
      assign X1 = (~r0) ^ x1_n;
      assign X2 = r0 ^ x1_n;
      assign por_ce = r1 | r6;
    end else if (CLK_DIV == 2) begin : g_div2
      always @(posedge clk)
        x1_q <= ~x1_q;
      always @(posedge clk)
        x2_q <= x1_q;
      assign X1 = x1_q;
      assign X2 = x2_q;
      assign por_ce = ~x1_q;
    end else if (CLK_DIV == 4) begin : g_div4
      always @(posedge clk)
        t0_q <= ~t0_q;
      always @(posedge clk)
        if (t0_q) x1_q <= ~x1_q;
      always @(posedge clk)
        x2_q <= ~(x1_q ^ t0_q);
      assign X1 = x1_q;
      assign X2 = x2_q;
      assign por_ce = ~t0_q & ~x1_q;
    end else if (CLK_DIV % 2 == 0) begin : g_div_even
      always @(posedge clk)
        cnt <= (cnt == MEV) ? 4'd0 : cnt + 4'd1;
      always @(posedge clk)
        if (cnt == MEV) x1_q <= ~x1_q;
      always @(posedge clk)
        if (cnt == MEV) x2_q <= ~x2_q;
      assign X1 = x1_q;
      assign X2 = x2_q;
      assign por_ce = (cnt == 4'd0) && !x1_q;
    end else begin : g_div_odd
      always @(posedge clk)
        cnt <= (cnt == NMOD) ? 4'd0 : cnt + 4'd1;
      always @(posedge clk)
        if (cnt == 4'd0) x1_p <= ~x1_p;
      always @(negedge clk)
        if (cnt == NHALF) x1_n <= ~x1_n;
      always @(posedge clk)
        if (cnt == 4'd0) x2_p <= ~x2_p;
      assign X1 = x1_p ^ x1_n;
      assign X2 = x2_p ^ x1_n;
      assign por_ce = (cnt == 4'd0);
    end
  endgenerate

  //=============================================================
  // POR (наследие v3.4): 8-битный сдвиговый регистр, декодов нет.
  //=============================================================
  reg [7:0] por_sh = 8'hFF;
  reg  por_run = 1'b1;
  wire cpu_rst = RST | por_run;
  always @(posedge clk) begin
    por_run <= por_sh[0];
    if (por_ce) por_sh <= {1'b0, por_sh[7:1]};
  end

  //=============================================================
  // TX-транзит с захватом (наследие v3.7): в сбросе TX='1', после
  // первого SOD='1' от прошивки - бит-в-бит транзит SOD -> TX.
  //=============================================================
  reg sod_q   = 1'b0;
  reg tx_pass = 1'b0;
  reg tx_q    = 1'b1;
  always @(posedge clk)
    sod_q <= SOD;
  always @(posedge clk or posedge cpu_rst)
    if (cpu_rst)    tx_pass <= 1'b0;
    else if (sod_q) tx_pass <= 1'b1;
  always @(posedge clk or posedge cpu_rst)
    if (cpu_rst) tx_q <= 1'b1;
    else         tx_q <= tx_pass ? sod_q : 1'b1;

  //=============================================================
  // Автомат шины: 3 состояния (чтение/захваты) + DMA-автомат записи.
  // S_IDLE : A/D в Hi-Z; память закрыта (предоткрытие только ПОД ALE)
  // S_T1H  : ПОКА ALE=1 - полный адрес {A15,A14-8,A7-0} защелкивается,
  //          память предоткрыта на чтение по A15 (шаг 0 спеки)
  // S_T2   : строб; чтение - выдача bus_reg на AD-сети до RD#;
  //          запись - ресэмплинг данных до WR#, на WR# (ОЗУ) - DMA
  //=============================================================
  localparam S_IDLE = 3'd0,
             S_T1H  = 3'd1,
             S_T2   = 3'd2;
  reg  [2:0] state  = S_IDLE;
  reg        rd_seen = 1'b0;    // строб чтения замечен в T2
  reg        wr_seen = 1'b0;    // строб записи замечен в T2

  // Захваченные шинные регистры (CPLD_A[15:0] спеки = 3 регистра ниже)
  reg [7:0] addr_latch = 8'h00;  // A7-0 с AD-сетей (T1, под ALE) - вывод в DMA_WRITE на AD
  reg [6:0] addr_h     = 7'h00;  // A14-8 с A-сетей ЦП (T1)     - вывод в DMA_WRITE на AH
  reg       sel15      = 1'b0;   // A15 с сети A15 (T1)         - вывод в DMA_WRITE на A15
  reg [7:0] bus_reg    = 8'h00;  // чтение: байт памяти с MEM_D (T1); запись: данные с AD (T2)

  // Порты индикации/звука (§5, как в v391): захват по записи в порт при IO/M=1
  reg [7:0] seg_q = 8'hFF;       // 1 в регистре = сегмент горит; выход инвертируется
  reg [3:0] dig_q = 4'hF;
  reg       snd_q = 1'b0;
  reg [3:0] kbcol_q = 4'h0;      // колонки (порт 02h)
  wire io_rd_kb = IOM & ~addr_latch[2] & addr_latch[1] & addr_latch[0]; // чтение 03h (KBROW)

  // Фазы (спека Gamma):
  wire wr_phase = (state == S_T2);                        // строб: память закрыта, данные уже в bus_reg
  wire rd_drive = (state == S_T2) && rd_seen && !RDn && !ALE; // AD-сети отдают байт до RD#

  //=============================================================
  // DMA-автомат записи в ОЗУ (2 триггера, 4 состояния - спека, цикл 4):
  //   W_WAIT : HOLD(RQM)=1; ждем HLDA(AKRQM)=1 И спада CLKOUT - по ДШ
  //            AKRQM=1 <=> AD0-7, A8-15, RD, WR, EI0 в Z;
  //   W_WRITE: ведем ПОЛНЫЙ адрес (AH8-14=A14-8, AD0-7=A7-0, A15=sel15),
  //            данные на MEM_D, CS=0, WE=0 - РОВНО 1 период CLKOUT (160нс)
  //   W_EXIT : WE=1, все шины в Z, HOLD=0; ждем HLDA=0 - шина возвращена
  //            ЦП; реакция на ALE блокирована до W_IDLE
  //=============================================================
  localparam W_IDLE  = 3'd0, W_WAIT = 3'd1, W_WRITE = 3'd2,
             W_REL   = 3'd3, W_EXIT = 3'd4;      // 5 состояний (спека: 4) - W_REL
  reg [2:0] dma_state = W_IDLE;                  // добавлен: 1 такт удержания адреса/данных/CS после WE# (t_AH/t_CS ОЗУ)
  reg  clkout_q = 1'b0;                 // синхронизация CLKOUT для детекторов фронтов
  always @(posedge clk) clkout_q <= CLKOUT;
  wire clk_fall =  clkout_q & ~CLKOUT;
  wire clk_rise = ~clkout_q &  CLKOUT;
  wire dma_act   = (dma_state != W_IDLE);
  wire dma_write = (dma_state == W_WRITE);          // /WE=0 + выбор ОЗУ
  wire dma_drv   = (dma_state == W_WRITE) || (dma_state == W_REL); // адрес/данные/CS: до +40 нс после WE#
  // запрос DMA: фронт WR# цикла ЗАПИСИ В ОЗУ (IOM=0, A15=1 - по защелкнутому T1)
  wire dma_req = (state == S_T2) && wr_seen && WRn && !IOM && sel15;

  //=============================================================
  // Шинный движок (синхронный сброс по RST|POR - как в v391, Task 25)
  //=============================================================
  always @(posedge clk) begin
    if (cpu_rst) begin
      state <= S_IDLE; rd_seen <= 1'b0; wr_seen <= 1'b0;
      addr_latch <= 8'h00; addr_h <= 7'h00; sel15 <= 1'b0; bus_reg <= 8'h00;
      seg_q <= 8'hFF; dig_q <= 4'hF; snd_q <= 1'b0; kbcol_q <= 4'h0;
    end else begin
      // --- T1-захват ПОД ALE (шаг 0 спеки): полный адрес + предвыборка байта ---
      // память предоткрыта (декод под ALE) - байт на MEM_D валиден к спаду ALE
      if (state == S_T1H && ALE) begin
        addr_latch <= A;
        addr_h     <= {AH14, AH13, AH12, AH11, AH10, AH9, AH8};
        sel15      <= A15;
        if (!IOM) bus_reg <= D;
      end
      // --- захват данных записи: ресэмплинг до WR# (последний сэмпл =
      //     значение на фронте WR#, как в спеке, но жив к глюкам WR#) ---
      if (state == S_T2 && !WRn) begin
        bus_reg <= A;
        if (IOM) begin                         // запись в порт: декод A2,A1,A0 (Task 34)
          case (addr_latch[2:0])
            3'b000: seg_q <= A;                // 00h: сегменты
            3'b001: begin                      // 01h: разряды + SND
              dig_q <= A[3:0];
              snd_q <= A[4];
            end
            3'b010: kbcol_q <= A[3:0];         // 02h: колонки клавиатуры
            default: ;                         // 03h чтение; 04h-07h резерв
          endcase
        end
      end
      // --- трекинг стробов ---
      if (state == S_T2 && !RDn) rd_seen <= 1'b1;
      if (state == S_T2 && !WRn) wr_seen <= 1'b1;
      // --- переходы: ALE обрывает только T2 (защита от глюка); WRITEBACK
      //     НЕТ - на WR# в ОЗУ взводится DMA (отдельный автомат) ---
      if (ALE && state == S_T2 && !((wr_seen && WRn) || (rd_seen && RDn))) begin
        state <= S_IDLE; rd_seen <= 1'b0; wr_seen <= 1'b0;
      end else begin
        case (state)
          S_IDLE: if (ALE && !dma_act) state <= S_T1H;  // ALE блокирована до выхода из DMA
          S_T1H:  if (!ALE) state <= S_T2;
          S_T2: begin
            // приоритет записи; запись в ОЗУ/ПЗУ/порт - все в IDLE:
            // ОЗУ уходит в DMA, ПЗУ игнорируется (спека), порт уже захвачен
            if (wr_seen && WRn) begin
              wr_seen <= 1'b0;
              state <= S_IDLE;
            end else if (rd_seen && RDn) begin
              rd_seen <= 1'b0;
              state <= S_IDLE;      // отпускание AD-сетей через 1 тик после RD#
            end
          end
          default: state <= S_IDLE;
        endcase
      end
    end
  end

  // DMA-автомат: тактирование от 25 МГц, ФАЗИРОВКА импульса записи - от
  // CLKOUT (спека: спад CLKOUT после HLDA -> шины ЦП в Z; следующий
  // фронт CLKOUT через 160 нс -> конец /WE)
  always @(posedge clk) begin
    if (cpu_rst) dma_state <= W_IDLE;
    else case (dma_state)
      W_IDLE:  if (dma_req)          dma_state <= W_WAIT;  // HOLD=1
      W_WAIT:  if (HLDA && clk_fall) dma_state <= W_WRITE; // шины ЦП в Z (ДШ)
      W_WRITE: if (clk_rise)         dma_state <= W_REL;   // /WE = 1 период CLKOUT; WE# вверх при ещё ведомых шинах
      W_REL:                         dma_state <= W_EXIT;  // 1 такт (40 нс) удержания адреса/данных/CS -> отпуск шин
      W_EXIT:  if (!HLDA)            dma_state <= W_IDLE;  // HOLD еще 1; шина возвращена ЦП
      default: dma_state <= W_IDLE;
    endcase
  end

  //=============================================================
  // Тристейт-драйверы шин. В ЦИКЛАХ ЦП CPLD ведет AD-сети только на
  // чтение (bus_reg до RD#); В DMA_WRITE - ПОЛНЫЙ адрес записи:
  // AD0-7=A7-0 (ЦП в Z по ДШ - боя НЕТ), AH8-14=A14-8, A15=sel15.
  //=============================================================
  assign A = dma_act  ? (dma_drv ? addr_latch : 8'bZZZZZZZZ)
           : rd_drive ? (io_rd_kb ? {3'b000, row4, row3, row2, row1, row0}
                                  : bus_reg)
           : 8'bZZZZZZZZ;
  assign D = dma_drv ? bus_reg : 8'bZZZZZZZZ;   // данные записи -> MEM_D (+1 тик после WE#)
  assign AH8  = dma_drv ? addr_h[0] : 1'bZ;
  assign AH9  = dma_write ? addr_h[1] : 1'bZ;
  assign AH10 = dma_drv ? addr_h[2] : 1'bZ;
  assign AH11 = dma_drv ? addr_h[3] : 1'bZ;
  assign AH12 = dma_drv ? addr_h[4] : 1'bZ;
  assign AH13 = dma_drv ? addr_h[5] : 1'bZ;
  assign AH14 = dma_drv ? addr_h[6] : 1'bZ;
  assign A15  = dma_drv ? sel15     : 1'bz;     // старший бит адреса ОЗУ UM61512 (64K)
  assign HOLD = dma_act;                          // RQM: от WR# до ПОЛНОГО отпускания шин (сброс в W_IDLE)

  //=============================================================
  // Декод памяти (спека, шаг 0): память предоткрыта ТОЛЬКО ПОКА ALE=1
  // (к моменту спада ALE байт на MEM_D валиден и защелкнут в bus_reg),
  // на спаде ALE - закрыта. В DMA: ПЗУ закрыт всегда, ОЗУ выбран и
  // пишет только в W_WRITE. CS_n/CS1 = #CS/CS спеки, WE - только DMA.
  //=============================================================
  assign CSr_n = dma_act ? 1'b1 : (ALE ? (A15 | IOM) : 1'b1); // /CE_ROM = !(!A15 & !IOM & ALE)
  assign OEr_n = dma_act ? 1'b1 : (CSr_n | wr_phase);
  assign CS_n  = dma_act ? (dma_drv ? 1'b0 : 1'b1)
                         : (ALE ? (!A15 | IOM) : 1'b1);      // /CE_RAM
  assign OE_n  = dma_act ? 1'b1 : (CS_n | wr_phase);
  assign WE_n  = dma_write ? 1'b0 : 1'b1;                    // /WE только в DMA_WRITE
  assign CS1   = 1'b1;                                       // CE2 ОЗУ = константа '1'

  //=============================================================
  // Поддержка CPU (§3) + soft-UART транзиты (Task 70-a) - как в v391
  //=============================================================
  assign RESET_IN = ~(RST | por_run); // активный 0: SW20 или POR
  assign READY = 1'b1;                // без wait-state
  assign SID = RX;                    // приём: CH340G.TXD -> CPU.SID (RIM 20h)
  assign TX  = tx_q;                  // передача: CPU.SOD -> CH340G.RXD (SIM 30h)

  //=============================================================
  // Индикация и звук: выходы инвертированы (общий анод, активный 0)
  //=============================================================
  assign seg = ~seg_q;
  assign dig = ~dig_q;
  assign SND = snd_q;
  assign col0 = kbcol_q[0];           // колонки клавиатуры: 1 = активна
  assign col1 = kbcol_q[1];
  assign col2 = kbcol_q[2];
  assign col3 = kbcol_q[3];

endmodule
