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
  wire clk_high =  clkout_s[1:1];           // высокий уровень CLK_OUT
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
  // 5. Конечный автомат шины (ОПТИМИЗАЦИЯ o3: 8 состояний = 3 триггера + кодирование под
  //    cpu_ad_oe=state[2]). Чтение ПЗУ и чтение порта слиты
  //    в S_READ: выдача мультиплексируется по IOM (стабилен весь цикл).
  //    Импульс /WE и hold-фаза ОСТАВЛЕНЫ раздельными состояниями:
  //    слияние с фазовым гейтом /WE&&CLK_OUT=1 в 320-нс состоянии ОТВЕРГНУТО
  //    симуляцией (расщепление импульса 120+40 нс вместо 160).
  //    Кодирование: HOLD = state[2]; in_dma_bus = state[2]&(state[1]|state[0]);
  //    in_mem_wr = state[2] | (state[1]&state[0]).
  //=============================================================
  reg [2:0] state;

  // Кодирование o3: группа 1xx = "CPLD ведёт CPU_AD" (чтение + DMA-ША),
  // группа 0xx = "CPU_AD в Hi-Z" -> cpu_ad_oe = state[2] (один терм).
  localparam [2:0]
      S_WAIT_ALE   = 3'd0,
      S_WRITE_IO   = 3'd1,
      S_WRITE_MEM  = 3'd2,
      S_START_DMA  = 3'd3,
      S_READ       = 3'd4,      // чтение памяти ИЛИ порта (выдача по IOM)
      S_START_WRITE_MEM = 3'd5, // ША на вывод, #WE = 1 (160 нс)
      S_DO_WRITE_MEM    = 3'd6, // ША на вывод, #WE = 0 (160 нс)
      S_STOP_WRITE_MEM  = 3'd7; // ША на вывод, #WE = 1 (160 нс)

  always @(posedge clk or posedge RST) begin
      if (RST) begin
          state  <= S_WAIT_ALE;
          cpld_d <= 8'h00;
      end else begin
          case (state)
              S_WAIT_ALE: begin
                  if (ale_fall)
                      cpld_d <= D; // спекулятивное чтение с изолированной ШД

                  if (rd_fall)
                      state <= S_READ;             // ПЗУ или порт: выдача по IOM
                  else if (wr_fall)
                      state <= IOM ? S_WRITE_IO : S_WRITE_MEM;
              end

              S_READ: begin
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
  // 6. Периферия портов В/В:
  //    OUT 01h: SEG[7:0] (активный 0)
  //    OUT 02h: DIG[3:0] (активный 0)
  //    OUT 04h: D3..D0 = KBCOL[3:0], D7 = SND (зуммер P67)
  //    IN  04h: D4..D0 = KBROW[4:0] ('1' = нажата)
  //=============================================================
  wire port_wr_stb = (state == S_WRITE_IO) && clk_high;
  wire port_base   = (cpld_a[7:3] == 5'b00000);
  wire seg_sel     = port_base && cpld_a[0:0]; // 01h
  wire dig_sel     = port_base && cpld_a[1:1]; // 02h
  wire kb_sel      = port_base && cpld_a[2:2]; // 04h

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

  reg [3:0] reg_kbcol;
  reg       reg_snd;

  always @(posedge clk or posedge RST) begin
      if (RST) begin
          reg_kbcol <= 4'h0;
          reg_snd   <= 1'b0;
      end else if (port_wr_stb && kb_sel) begin
          reg_kbcol <= A[3:0];
          reg_snd   <= A[7:7];
      end
  end

  assign col0 = reg_kbcol[0:0] ? 1'b1 : 1'bZ;
  assign col1 = reg_kbcol[1:1] ? 1'b1 : 1'bZ;
  assign col2 = reg_kbcol[2:2] ? 1'b1 : 1'bZ;
  assign col3 = reg_kbcol[3:3] ? 1'b1 : 1'bZ;
  assign SND  = reg_snd;

  wire [7:0] io_rd_data = kb_sel ? {3'b000, row4, row3, row2, row1, row0} : 8'hFF;

  //=============================================================
  // 7. Управление шинами и сигналами памяти
  //=============================================================
  // декод фаз (o3): ключевой - cpu_ad_oe одним термом state[2]
  wire in_dma_bus  = state[2] & (state[1] | state[0]);   // 5,6,7 (S_READ=100 исключён)

  wire in_mem_wr   = (state == S_WRITE_MEM) ||
                     (state == S_START_DMA) ||
                     in_dma_bus;

  wire active_a15  = (state == S_WAIT_ALE) ? A15 : cpld_a[15:15];

  assign CSr_n = active_a15;       // 0 = ПЗУ (0000h..7FFFh)
  assign CS_n  = ~active_a15;      // 0 = ОЗУ (8000h..FFFFh)
  assign CS1   = 1'b1;

  assign OEr_n = in_mem_wr;
  assign OE_n  = in_mem_wr;
  assign WE_n  = (state != S_DO_WRITE_MEM);  // /WE=0 только в S_DO_WRITE_MEM
  assign HOLD  = (state == S_START_DMA) || in_dma_bus;

  wire [7:0] cpu_ad_out = (state == S_READ) ? (IOM ? io_rd_data : cpld_d) :
                                                  cpld_a[7:0];

  wire cpu_ad_oe = state[2];   // 4..7: чтение + ведение ША - ОДИН терм (PTOE)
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

`include "display.v"
