`timescale 1ns / 1ps
// =====================================================================
// test_cpld_8085_R_o5c_v1.v Ч арбитр шины v5 (cpld_plus_8085) в составе
// рабочего дизайна. Ѕаза: test_cpld_8085_R_o4b_v1.v (перифери€ 01h/02h/04h,
// колонки = инверси€ разр€дов, UART сквозной, таймер/прерывани€ Ч без
// изменений). «амены: синхронизаторы/защЄлки/FSM/управление шинами ->
// модуль cpld_plus_8085 Ч ќѕ“»ћ»«»–ќ¬јЌЌјя верси€ cpld_plus_8085_opt.v
// (o5c: compact-FSM атрибутом fsm_encoding, 8 FF синхронизаторов вместо 9,
// t3_cnt в домене CLK_OUT, регистровый строб портов stb_q без $OpTx-хелперов,
// выходы циклов по синхронным rd_s0/wr_s0 Ч анализ фита ANALIZ_FIT_O5.md).
// »мена state/cpld_a/cpld_d/cpu_ad_oe/in_mem_wr сохранены на верхнем уровне
// дл€ совместимости с тестовой средой (tb_o4/tb_exec_v4).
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
  // 1. ƒелитель тактовой частоты дл€ X1 / X2 (25 ћ√ц -> 6.25 ћ√ц)
  //=============================================================
  reg t0_q;
  (* keep = "TRUE" *) reg x1_q;
  (* keep = "TRUE" *) reg x2_q;

  always @(posedge clk) begin
     t0_q <= ~t0_q;
     if (t0_q) begin
         x1_q <= ~x1_q;
         x2_q <= ~x2_q;
     end
  end

  assign X1 = x1_q;
  assign X2 = x2_q;

  //=============================================================
  // 2. ћодуль сброса процессора (по CLKOUT)
  //=============================================================
  RESET_CPU u_reset_cpu (
      .clkout_in (CLKOUT),
      .gsr       (RST),
      .reset_in  (RESET_IN)
  );

  // мультиплексор данных портов ¬/¬ (вход арбитра; kb_sel = CPLD_A[2])
  wire [7:0] io_rd_data = cpld_a[2] ? {3'b000, row4, row3, row2, row1, row0} : 8'h00;

  wire RST;
  wire clk;

  BUFGSR u_bufgsr_rst (.I(cpld_rst), .O(RST));
  BUFG   u_bufg_clk   (.I(cpld_clk), .O(clk));

  //=============================================================
  // 3-7. ј–Ѕ»“– Ў»Ќџ v5 (cpld_plus_8085) Ч автомат по спецификации
  // Gamma/v5gen с исправлени€ми (см. Gamma/v5gen/ANALIZ_v5gen.md):
  // декод цикла в середине T2 по защЄлканным уровн€м {WR,IOM} (XY=
  // {WR,!(WR^IOM)}, валидаци€ RD^WR=1); непрерывна€ фиксаци€ данных
  // записи в окне CLK_OUT=1; цепочка DMA 100->101->110->111->000 по
  // 40 нс (WE=40 нс); выход в SET_ADDR только после границы T3/T4
  // (защита от Ђвойны токовї при раннем HLDA); кодирование без
  // хазарда на cpu_ad_oe; INTA/HALT пропускаютс€. ѕерифери€,
  // делитель частоты, сброс и UART Ч как в R_o4b_v1.
  //=============================================================
  wire [15:0] cpld_a;
  wire [7:0]  cpld_d;
  wire [2:0]  state;
  wire        cpu_ad_oe;
  wire        in_mem_wr;
  wire        port_wr_stb;

  cpld_plus_8085 u_arb (
      .clk      (clk),      // 25 ћ√ц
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

  assign CS1   = 1'b1;             // посто€нное разрешение CS2 ќ«”

  //=============================================================
  // 6. ѕерифери€ портов ¬/¬:
  //    OUT 01h: SEG[7:0] (активный 0) - унарно A0
  //    OUT 02h: DIG[3:0] (активный 0) - унарно A1; разр€д = колонка скана
  //    OUT 04h: D7 = SND (зуммер P67) - унарно A2
  //    IN  04h: D4..D0 = KBROW[4:0] ('1' = нажата, колонка = гор€щий разр€д)
  //=============================================================
  // ќѕ“»ћ»«ј÷»я o4a (унарное декодирование портов одной линией адреса,
  // принцип 01/02/04 как в v4gen): широкое уравнение port_base =
  // (cpld_a[7:3]==5'b00000) - 5-входовое NOR - удалено из трЄх
  // дешифраторов, из строба записи 13 регистров и из селектора чтени€
  // io_rd_data. ѕќ использует только порты 00h-07h (монитор v3.1
  // совместим: 01h/02h/04h); чтение неописанных портов возвращает 00h.
  // port_wr_stb Ч выход арбитра ((state==S_WRITE_IO) && CLK_OUT=1)
  wire seg_sel     = cpld_a[0:0]; // 01h, 03h, 05h, 07h (унарно A0)
  wire dig_sel     = cpld_a[1:1]; // 02h, 03h, 06h, 07h (унарно A1)
  wire kb_sel      = cpld_a[2:2]; // 04h, 05h, 06h, 07h (унарно A2)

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

  // ќѕ“»ћ»«ј÷»я o4b: колонки клавиатуры совмещены с разр€дами диспле€
  // (принцип v4gen): активный разр€д dig[i]=0 -> col[i]='1' (строка
  // скана), остальные колонки в Z (строки т€нутс€ R21-R25 к GND,
  // призрачных замыканий нет). reg_kbcol ”ƒјЋ®Ќ (-4 ћ÷), порт OUT 04h
  // больше не пишет KBCOL; запись D7 в 04h сохранена (SND, зуммер).
  // ѕ–ќ“ќ ќЋ — јЌј »«ћ≈Ќ»Ћ—я: зажечь разр€д d (OUT 02h, один '0' в
  // позиции d) и читать IN 04h в окне горени€ этого разр€да.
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

  // ќѕ“»ћ»«ј÷»я o4a: FF -> 00 дл€ неописанных портов: биты 5-7 шины A
  // в цикле IN-порта станов€тс€  ќЌ—“јЌ“јћ» (0) - из их уравнений
  // исчезает kb_sel; у битов 0-4 данные = kb_sel&row_x.
  // io_rd_data определЄн выше (нужен как вход арбитра)

  //=============================================================
  // 8. —лужебные выводы и сквозной UART (RX/TX <-> SID/SOD)
  //=============================================================
  assign READY = 1'b1;
  //assign RST75 = 1'b0;
  
  assign SID   = RX;
  // инверси€ RX даЄт нарастающий фронт (0 -> 1) в начале старт-бита
  assign RST75 = ~RX;
  
  assign TX    = SOD;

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
