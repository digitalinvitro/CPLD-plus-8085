`timescale 1ns / 1ps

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

  wire RST;
  wire clk;

  BUFGSR u_bufgsr_rst (.I(cpld_rst), .O(RST));
  BUFG   u_bufg_clk   (.I(cpld_clk), .O(clk));

  //=============================================================
  // 1. Делитель тактовой частоты для X1 / X2 (25 МГц -> 6.25 МГц)
  //=============================================================
  reg t0_q;
  (* keep = "TRUE" *) reg x1_q;
  (* keep = "TRUE" *) reg x2_q;

  always @(posedge clk or posedge RST) begin
      if (RST) begin
          t0_q <= 1'b0;
          x1_q <= 1'b1;
          x2_q <= 1'b0;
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

  //=============================================================
  // 2. Модуль сброса процессора (по CLKOUT)
  //=============================================================
  RESET_CPU u_reset_cpu (
      .clkout_in (CLKOUT),
      .gsr       (RST),
      .reset_in  (RESET_IN)
  );

  //=============================================================
  // 3. Синхронизаторы стробов в домен 25 МГц и детекторы срезов
  //=============================================================
  reg [2:0] clkout_s;
  reg [2:0] ale_s;
  reg [2:0] rdn_s;
  reg [2:0] wrn_s;

  always @(posedge clk or posedge RST) begin
      if (RST) begin
          clkout_s <= 3'b000;
          ale_s    <= 3'b000;
          rdn_s    <= 3'b111;
          wrn_s    <= 3'b111;
      end else begin
          clkout_s <= {clkout_s[1:0], CLKOUT};
          ale_s    <= {ale_s[1:0],    ALE};
          rdn_s    <= {rdn_s[1:0],    RDn};
          wrn_s    <= {wrn_s[1:0],    WRn};
      end
  end

  wire clk_rise = (clkout_s[2:1] == 2'b01); // 0 -> 1 (середина такта Tn)
  wire clk_fall = (clkout_s[2:1] == 2'b10); // 1 -> 0 (граница тактов)
  wire clk_high =  clkout_s[1:1];           // высокий уровень CLKOUT
  wire ale_fall = (ale_s[2:1]    == 2'b10); // 1 -> 0 (конец импульса ALE)
  wire rd_fall  = (rdn_s[2:1]    == 2'b10); // 1 -> 0 (начало чтения)
  wire rd_rise  = (rdn_s[2:1]    == 2'b01); // 0 -> 1 (конец чтения)
  wire wr_fall  = (wrn_s[2:1]    == 2'b10); // 1 -> 0 (начало записи)
  wire wr_rise  = (wrn_s[2:1]    == 2'b01); // 0 -> 1 (конец записи)

  //=============================================================
  // 4. Защёлка адреса CPLD_A[15:0] (прямо по спаду ALE) и данных CPLD_D
  //=============================================================
  reg  [15:0] cpld_a;
  reg  [7:0]  cpld_d;
  wire [7:0]  mem_a_hi_in = {A15, AH14, AH13, AH12, AH11, AH10, AH9, AH8};

  always @(negedge ALE or posedge RST) begin
      if (RST)
          cpld_a <= 16'h0000;
      else
          cpld_a <= {mem_a_hi_in, A};
  end

  //=============================================================
  // 5. Конечный автомат шины (компактное кодирование = 4 триггера)
  //=============================================================
  (* fsm_encoding = "compact" *) reg [3:0] state;

  localparam [3:0]
      S_WAIT_ALE        = 4'd0,
      S_READ_MEM        = 4'd1,
      S_READ_IO         = 4'd2,
      S_WRITE_IO        = 4'd3,
      S_WRITE_MEM       = 4'd4,
      S_START_DMA       = 4'd5,
      S_START_WRITE_MEM = 4'd6, // ША на вывод, #WE = 1 (160 нс)
      S_DO_WRITE_MEM    = 4'd7, // ША на вывод, #WE = 0 (160 нс)
      S_STOP_WRITE_MEM  = 4'd8; // ША на вывод, #WE = 1 (160 нс)

  always @(posedge clk or posedge RST) begin
      if (RST) begin
          state  <= S_WAIT_ALE;
          cpld_d <= 8'h00;
      end else begin
          case (state)
              S_WAIT_ALE: begin
                  if (ale_fall)
                      cpld_d <= D; // спекулятивное чтение с изолированной ШД

                  if (rd_fall) begin
                      state <= IOM ? S_READ_IO : S_READ_MEM;
                  end else if (wr_fall) begin
                      state <= IOM ? S_WRITE_IO : S_WRITE_MEM;
                  end
              end

              S_READ_MEM: begin
                  if (rd_rise) state <= S_WAIT_ALE;
              end

              S_READ_IO: begin
                  if (rd_rise) state <= S_WAIT_ALE;
              end

              S_WRITE_IO: begin
                  if (wr_rise) state <= S_WAIT_ALE;
              end

              S_WRITE_MEM: begin
                  if (clk_rise) begin
                      cpld_d <= A; // защёлкиваем данные с CPU_AD в середине T2
                      state  <= S_START_DMA;
                  end
              end

              S_START_DMA: begin
                  if (clk_fall && HLDA)
                      state <= S_START_WRITE_MEM;
              end

              S_START_WRITE_MEM: begin
                  if (clk_rise) state <= S_DO_WRITE_MEM;
              end

              S_DO_WRITE_MEM: begin
                  if (clk_fall) state <= S_STOP_WRITE_MEM;
              end

              S_STOP_WRITE_MEM: begin
                  if (clk_rise) state <= S_WAIT_ALE;
              end

              default: state <= S_WAIT_ALE;
          endcase
      end
  end

  //=============================================================
  // 6. Периферия портов В/В (унарная адресация по A0, A1, A2):
  //    OUT 01h (A0=1): сдвиг 1 бита (D7) в 13-бит цепочку дисплея
  //    OUT 02h (A1=1): сброс цепочки дисплея в '1' (гашение)
  //    IN  04h (A2=1): D4..D0 = KBROW[4:0] ('1' = нажата)
  //    Колонки клавиатуры col[3:0] объединены с ~dig[3:0] и гасятся при сдвиге
  //    Звук SND перенесён на SOD (управление командой SIM)
  //=============================================================
  // FIX B (ANALYSIS_V4_STAGE1.md, ошибка N1): исходный строб
  // (state==S_WRITE_IO)&&clk_rise срабатывает ДВАЖДЫ за один OUT, т.к. /WR
  // ВМ85А низок ~1.5 такта (480 нс: от начала T2 до середины T3), и окно
  // S_WRITE_IO накрывает два фронта CLKOUT (середина T2 и середина T3).
  // Исправление: флаг io_wr_pend "израсходован" после ПЕРВОГО clk_rise в
  // состоянии и снова готов после выхода. Цена: 1 триггер (1 МЦ).
  reg io_wr_pend;
  always @(posedge clk or posedge RST) begin
      if (RST)                          io_wr_pend <= 1'b0;
      else if (state != S_WRITE_IO)     io_wr_pend <= 1'b0; // готов к следующей записи
      else if (clk_rise && !io_wr_pend) io_wr_pend <= 1'b1; // первый фронт израсходован
  end
  wire port_wr_stb = (state == S_WRITE_IO) && clk_rise && !io_wr_pend;

  wire shift_sel = cpld_a[0]; // A0 = 1 (порт 01h)
  wire blank_sel = cpld_a[1]; // A1 = 1 (порт 02h)
  wire kb_rd_sel = cpld_a[2]; // A2 = 1 (порт 04h)

  wire disp_active;

  cpld_display_7seg u_display (
      .CLK          (clk),
      .RESET_N      (~RST),
      .SHIFT_SEL    (shift_sel),
      .BLANK_SEL    (blank_sel),
      .DATA_BIT     (A[7]),
      .PORT_WR_STB  (port_wr_stb),
      .seg          (seg),
      .dig          (dig),
      .disp_active  (disp_active)
  );

  // Колонки клавиатуры: активный '1' при активном разряде (~dig[i]) и завершённом сдвиге
  assign col0 = (disp_active && ~dig[0]) ? 1'b1 : 1'bZ;
  assign col1 = (disp_active && ~dig[1]) ? 1'b1 : 1'bZ;
  assign col2 = (disp_active && ~dig[2]) ? 1'b1 : 1'bZ;
  assign col3 = (disp_active && ~dig[3]) ? 1'b1 : 1'bZ;

  // Звук выведен на SOD процессора 8085 (на ногу SND подаём константу 0)
  assign SND = 1'b0;

  // Чтение строк клавиатуры по унарному адресу A2=1 (порт 04h)
  wire [7:0] io_rd_data = kb_rd_sel ? {3'b000, row4, row3, row2, row1, row0} : 8'hFF;

  //=============================================================
  // 7. Управление шинами и сигналами памяти
  //=============================================================
  wire in_dma_bus  = (state == S_START_WRITE_MEM) ||
                     (state == S_DO_WRITE_MEM)    ||
                     (state == S_STOP_WRITE_MEM);

  wire in_mem_wr   = (state == S_WRITE_MEM) ||
                     (state == S_START_DMA) ||
                     in_dma_bus;

  wire active_a15  = (state == S_WAIT_ALE) ? A15 : cpld_a[15:15];

  assign CSr_n = active_a15;       // 0 = ПЗУ (0000h..7FFFh)
  assign CS_n  = ~active_a15;      // 0 = ОЗУ (8000h..FFFFh)
  assign CS1   = 1'b1;

  assign OEr_n = in_mem_wr;
  assign OE_n  = in_mem_wr;
  assign WE_n  = (state != S_DO_WRITE_MEM);
  assign HOLD  = (state == S_START_DMA) || in_dma_bus;

  wire [7:0] cpu_ad_out = (state == S_READ_MEM) ? cpld_d :
                          (state == S_READ_IO)  ? io_rd_data :
                                                  cpld_a[7:0];

  wire cpu_ad_oe = (state == S_READ_MEM) || (state == S_READ_IO) || in_dma_bus;
  assign A = cpu_ad_oe ? cpu_ad_out : 8'hZZ;

  assign {A15, AH14, AH13, AH12, AH11, AH10, AH9, AH8} =
      in_dma_bus ? cpld_a[15:8] : 8'hZZ;

  assign D = in_mem_wr ? cpld_d : 8'hZZ;

  //=============================================================
  // 8. Служебные выводы и сквозной UART (RX/TX <-> SID/SOD)
  //=============================================================
  assign READY = 1'b1;
  assign RST75 = 1'b0;
  assign SID   = RX;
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

`include "display_v4_stage1.v"
