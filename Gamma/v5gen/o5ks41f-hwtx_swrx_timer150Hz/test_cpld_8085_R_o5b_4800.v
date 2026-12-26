`timescale 1ns / 1ps
// =====================================================================
// test_cpld_8085_R_o5b_4800.v — вариант stage_5_rx_4800 на базе
// test_cpld_8085_R_o5b_v1.v (stage_5_rx).
// Отличия от stage_5_rx:
//   - аппаратный UART TX переделан с 1 Мбод на 4800 бод (uart_tx_4800,
//     делитель 5208 от 25 МГц, порт OUT 08h, TXRDY = IN 04h D5);
//   - таймер RST75 больше не привязан к 1 МГц: он тактируется самой
//     медленной регулярной меткой дизайна baud_tick (4800 Гц) от UART TX,
//     делитель на 32 -> меандр ≈150 Гц (timer_rst75_div32, 5 триггеров);
//   - отдельный генератор 1 МГц удалён: UART TX 4800 и одновибратор RST65
//     (hold_cnt) используют общую метку tick_4 = t0_q & ~x1_q (6.25 МГц,
//     1 такт на 4 такта 25 МГц) от существующего делителя X1;
//   - RX по-прежнему программный 4800 через SID/RIM, SID = RX.
// Остальное (арбитр шины, дисплей, клавиатура, RST65 по спаду RX,
// SOD не используется как TX) — без изменений.
// =====================================================================

module retro_pcld_top(
    input  wire       cpld_clk,
    input  wire       cpld_rst,
    input  wire       ALE,
    input  wire       WRn,
    input  wire       RDn,
    input  wire       IOM,
    inout  wire       A15,
    inout  wire [7:0] A,
    inout  wire [7:0] D,
    output wire       CSr_n,
    output wire       OEr_n,
    output wire       CS_n,
    output wire       OE_n,
    output wire       WE_n,
    output wire       CS1,
    output wire       X1,
    output wire       READY,
    output wire       RESET_IN,
    output wire       RST75,
    output wire       RST65,
    output wire       SID,
    output wire       TX,
    output wire [7:0] seg,
    output wire [3:0] dig,
    output wire       SND,
    (* keep = "TRUE" *) output wire X2,
    input  wire       RSTOUT,
    input  wire       SOD,
    input  wire       INTAn,
    input  wire       HLDA,
    output wire       HOLD,
    input  wire       CLKOUT,
    input  wire       S0,
    input  wire       S1,
    inout  wire       AH8,
    inout  wire       AH9,
    inout  wire       AH10,
    inout  wire       AH11,
    inout  wire       AH12,
    inout  wire       AH13,
    inout  wire       AH14,
    input  wire       RX,
    output wire       col0,
    output wire       col1,
    output wire       col2,
    output wire       col3,
    input  wire       row0,
    input  wire       row1,
    input  wire       row2,
    input  wire       row3,
    input  wire       row4
);

  //=============================================================
  // 0. Глобальные сети: асинхронный сброс, тактирование 25МГц
  //=============================================================
  wire RST;
  wire clk;

  BUFGSR u_bufgsr_rst (.I(cpld_rst), .O(RST));
  BUFG   u_bufg_clk   (.I(cpld_clk), .O(clk));

  //=============================================================
  // 1. Делитель тактовой частоты для X1 / X2 (25 МГц -> 6.25 МГц)
  //=============================================================
  reg t0_q = 1'b0;
  (* keep = "TRUE" *) reg x1_q = 1'b0;
  (* keep = "TRUE" *) reg x2_q = 1'b1;

  always @(posedge clk or posedge RST) begin
     if (RST) begin
         t0_q <= 1'b0;
          x1_q <= 1'b0;
          x2_q <= 1'b1;
      end else begin
        t0_q <= ~t0_q;
        if (t0_q) begin
           x1_q <= ~x1_q;
           x2_q <= ~x2_q;
        end
      end
  end

  assign X1 = x1_q;
  assign X2 = x2_q;

  // Shared 6.25 MHz enable from existing X1 divider: one clk every 4.
  // Used by hardware TX 4800 baud divider and RST65 one-shot timer.
  wire tick_4 = t0_q & ~x1_q;

  //=============================================================
  // 2. Модуль сброса процессора (по CLKOUT)
  //=============================================================
  RESET_CPU u_reset_cpu (
      .clkout_in (CLKOUT),
      .gsr       (RST),
      .reset_in  (RESET_IN)
  );

  //=============================================================
  // 3-7. АРБИТР ШИНЫ v5 (cpld_plus_8085) — автомат по спецификации
  // Gamma/v5gen с исправлениями (см. Gamma/v5gen/ANALIZ_v5gen.md):
  // декод цикла в середине T2 по защёлканным уровням {WR,IOM} (XY=
  // {WR,!(WR^IOM)}, валидация RD^WR=1); непрерывная фиксация данных
  // записи в окне CLK_OUT=1; цепочка DMA 100->101->110->111->000 по
  // 40 нс (WE=40 нс); выход в SET_ADDR только после границы T3/T4
  // (защита от «войны токов» при раннем HLDA); кодирование без
  // хазарда на cpu_ad_oe; INTA/HALT пропускаются. Периферия,
  // делитель частоты, сброс и UART — как в R_o4b_v1.
  //=============================================================
  wire [15:0] cpld_a;
  wire [7:0]  cpld_d;
  wire [2:0]  state;
  wire        cpu_ad_oe;
  wire        in_mem_wr;
  wire        port_wr_stb;

  // мультиплексор данных портов В/В (вход арбитра; kb_sel = CPLD_A[2])
  // IN 04h: D4..D0 = row4..row0, D5 = TXRDY (1 = аппаратный UART TX готов), D6..D7 = 0
  wire tx_ready;
  wire [7:0] io_rd_data = cpld_a[2] ? {2'b00, tx_ready, row4, row3, row2, row1, row0} : 8'h00;

  cpld_plus_8085 u_arb (
      .clk      (clk),      // 25 МГц
      .rst      (RST),      // глобальный сброс (GSR)
      .CLKOUT   (CLKOUT),
      .ALE      (ALE),
      .RDn      (RDn),
      .WRn      (WRn),
      .IOM      (IOM),
      .HLDA     (HLDA),
      .A        (A),
      .AH       ({A15, AH14, AH13, AH12, AH11, AH10, AH9, AH8}),
      .A15x     (A15),
      .Dm       (D),
      .io_rd_data (io_rd_data),
      .CSr_n    (CSr_n),
      .OEr_n    (OEr_n),
      .CS_n     (CS_n),
      .OE_n     (OE_n),
      .WE_n     (WE_n),
      .HOLD     (HOLD),
      .port_wr_stb (port_wr_stb),
      .cpld_a   (cpld_a),
      .cpld_d   (cpld_d),
      .state_o  (state),
      .cpu_ad_oe (cpu_ad_oe),
      .in_mem_wr (in_mem_wr)
  );

  assign CS1   = 1'b1;             // постоянное разрешение CS2 ОЗУ

  //=============================================================
  // 6. Периферия портов В/В:
  //    OUT 01h: SEG[7:0] (активный 0) - унарно A0
  //    OUT 02h: DIG[3:0] (активный 0) - унарно A1; разряд = колонка скана
  //    OUT 04h: D7 = SND (зуммер P67) - унарно A2
  //    IN  04h: D4..D0 = KBROW[4:0] ('1' = нажата, колонка = горящий разряд)
  //=============================================================
  // ОПТИМИЗАЦИЯ o4a (унарное декодирование портов одной линией адреса,
  // принцип 01/02/04 как в v4gen): широкое уравнение port_base =
  // (cpld_a[7:3]==5'b00000) - 5-входовое NOR - удалено из трёх
  // дешифраторов, из строба записи 13 регистров и из селектора чтения
  // io_rd_data. ПО использует только порты 00h-07h (монитор v3.1
  // совместим: 01h/02h/04h); чтение неописанных портов возвращает 00h.
  // port_wr_stb — выход арбитра ((state==S_WRITE_IO) && CLK_OUT=1)
  wire seg_sel     = cpld_a[0:0]; // 01h, 03h, 05h, 07h (унарно A0)
  wire dig_sel     = cpld_a[1:1]; // 02h, 03h, 06h, 07h (унарно A1)
  wire kb_sel      = cpld_a[2:2]; // 04h, 05h, 06h, 07h (унарно A2)
  wire tx_sel      = cpld_a[3:3]; // 08h, 10h, 18h, 20h (унарно A3) — порт ЗАПИСИ байта UART TX


  cpld_display_7seg u_display (
      .CLK          (clk),
      .RESET_N      (~RST),
      .SEG_SEL      (seg_sel),
      .DIG_SEL      (dig_sel),
      .PORT_WR_DATA (A),
      .PORT_WR_STB  (port_wr_stb),
      .seg          (seg),
      .dig          (dig)
  );

  // ОПТИМИЗАЦИЯ o4b: колонки клавиатуры совмещены с разрядами дисплея
  // (принцип v4gen): активный разряд dig[i]=0 -> col[i]='1' (строка
  // скана), остальные колонки в Z (строки тянутся R21-R25 к GND,
  // призрачных замыканий нет). reg_kbcol УДАЛЁН (-4 МЦ), порт OUT 04h
  // больше не пишет KBCOL; запись D7 в 04h сохранена (SND, зуммер).
  // ПРОТОКОЛ СКАНА ИЗМЕНИЛСЯ: зажечь разряд d (OUT 02h, один '0' в
  // позиции d) и читать IN 04h в окне горения этого разряда.
  reg reg_snd;

  always @(posedge clk or posedge RST) begin
      if (RST)                        reg_snd <= 1'b0;
      else if (port_wr_stb && kb_sel) reg_snd <= A[7:7];
  end

  assign col0 = ~dig[0] ? 1'b1 : 1'bZ;
  assign col1 = ~dig[1] ? 1'b1 : 1'bZ;
  assign col2 = ~dig[2] ? 1'b1 : 1'bZ;
  assign col3 = ~dig[3] ? 1'b1 : 1'bZ;
  assign SND  = reg_snd;

  // ОПТИМИЗАЦИЯ o4a: FF -> 00 для неописанных портов: биты 5-7 шины A
  // в цикле IN-порта становятся КОНСТАНТАМИ (0) - из их уравнений
  // исчезает kb_sel; у битов 0-4 данные = kb_sel&row_x.
  // io_rd_data определён выше (нужен как вход арбитра)

  //=============================================================
  // 8. Служебные выводы и аппаратный UART 4800 8N1
  //    Приём: SID = RX (монитор читает RIM, программные 4800).
  //    Передача: аппаратный uart_tx_4800, порт OUT 08h, TXRDY IN 04h D5.
  //=============================================================
  assign READY = 1'b1;
  assign SID   = RX;

  //=============================================================
  // 7. Аппаратный UART TX 4800 бод (делитель 5208 от 25 МГц).
  //    Его метка baud_tick (4800 Гц) — самый медленный регулярный сигнал
  //    в дизайне; от неё работает таймер RST75 (делитель на 32, ≈150 Гц).
  //=============================================================
  wire baud_tick;
  uart_tx_4800 u_tx (
      .clk       (clk),
      .rst       (RST),
      .tick_4    (tick_4),
      .load      (port_wr_stb && tx_sel),
      .din       (A),
      .tx        (TX),
      .ready     (tx_ready),
      .baud_tick (baud_tick)
  );

  timer_rst75_div32 u_timer (
      .clk       (clk),
      .rst       (RST),
      .tick_slow (baud_tick),
      .rst75     (RST75)
  );

  //=============================================================
  // 10. Общая метка tick_4 (6.25 МГц, 1 такт 25 МГц на 4 такта) от
  //     делителя X1: используется UART TX 4800 и одновибратором RST65
  //     (длительность импульса 6.28..6.40 мкс). Отдельного делителя 1 МГц нет.
  //=============================================================

  //=============================================================
  // 9. RST 6.5 по спаду UART RX (одновибратор ~6..7 мкс)
  //    RST 6.5 у 8085 уровневый, поэтому сырой RX/~RX давал бы
  //    повторные входы в ISR. Модуль формирует ровно один импульс
  //    на каждый спад RX (старт-бит) длительностью 6..7 мкс:
  //    достаточно для опроса на самой длинной команде (18 T =
  //    5.76 мкс) и мало, чтобы снять запрос до EI в ISR.
  //=============================================================
  rx_edge_irq65 u_rx_irq (
      .clk       (clk),
      .rst       (RST),
      .rx        (RX),
      .tick_4    (tick_4),
      .irq_rst65 (RST65)
  );

endmodule

module RESET_CPU(
    input  wire clkout_in,
    input  wire gsr,
    output wire reset_in
);
    reg [1:0] tt = 2'b00;
    always @(posedge clkout_in or posedge gsr) begin
        if (gsr)
            tt <= 2'b00;
        else if (tt != 2'b11)
            tt <= tt + 2'b01;
    end
    assign reset_in = (tt == 2'b11);
endmodule

`include "display.v"
`include "fsm_cpld_plus_8085_o5ks41f.v"
`include "uart_tx_4800.v"
`include "timer_rst75_div32.v"
`include "rx_edge_irq65.v"
