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
    (* keep = "TRUE" *) input  wire SND,
    (* keep = "TRUE" *) output wire X2,
    (* keep = "TRUE" *) input  wire RSTOUT,
    (* keep = "TRUE" *) input  wire SOD,
    (* keep = "TRUE" *) input  wire INTAn,
    (* keep = "TRUE" *) input  wire HLDA,
    output wire       HOLD,
    (* keep = "TRUE" *) input  wire CLKOUT,
    (* keep = "TRUE" *) input  wire S0,
    (* keep = "TRUE" *) input  wire S1,
    (* keep = "TRUE" *) inout  wire AH8,
    (* keep = "TRUE" *) inout  wire AH9,
    (* keep = "TRUE" *) inout  wire AH10,
    (* keep = "TRUE" *) inout  wire AH11,
    (* keep = "TRUE" *) inout  wire AH12,
    (* keep = "TRUE" *) inout  wire AH13,
    (* keep = "TRUE" *) inout  wire AH14,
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

  BUFGSR u_bufgsr_rst (
      .I (cpld_rst),
      .O (RST)
  );

  BUFG u_bufg_clk (
      .I (cpld_clk),
      .O (clk)
  );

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
  // 3. Синхронизаторы входных сигналов в домен 25 МГц и детекторы срезов
  //=============================================================
  reg [2:0] clkout_s;
  reg [2:0] ale_s;
  reg [2:0] rdn_s;
  reg [2:0] wrn_s;
  reg [1:0] hlda_s;
  reg [1:0] iom_s;

  always @(posedge clk or posedge RST) begin
      if (RST) begin
          clkout_s <= 3'b000;
          ale_s    <= 3'b000;
          rdn_s    <= 3'b111;
          wrn_s    <= 3'b111;
          hlda_s   <= 2'b00;
          iom_s    <= 2'b00;
      end else begin
          clkout_s <= {clkout_s[1:0], CLKOUT};
          ale_s    <= {ale_s[1:0],    ALE};
          rdn_s    <= {rdn_s[1:0],    RDn};
          wrn_s    <= {wrn_s[1:0],    WRn};
          hlda_s   <= {hlda_s[0],     HLDA};
          iom_s    <= {iom_s[0],      IOM};
      end
  end

  wire clk_rise = (clkout_s[2:1] == 2'b01); // 0 -> 1 (середина такта Tn)
  wire clk_fall = (clkout_s[2:1] == 2'b10); // 1 -> 0 (граница тактов)
  wire clk_high =  clkout_s[1];             // высокий уровень CLK_OUT
  wire ale_fall = (ale_s[2:1]    == 2'b10); // 1 -> 0 (конец импульса ALE)
  wire rd_fall  = (rdn_s[2:1]    == 2'b10); // 1 -> 0 (начало чтения)
  wire rd_rise  = (rdn_s[2:1]    == 2'b01); // 0 -> 1 (конец чтения)
  wire wr_fall  = (wrn_s[2:1]    == 2'b10); // 1 -> 0 (начало записи)
  wire wr_rise  = (wrn_s[2:1]    == 2'b01); // 0 -> 1 (конец записи)
  wire hlda_in  =  hlda_s[1];
  wire iom_in   =  iom_s[1];

  //=============================================================
  // 4. Внутренние регистры адреса и данных CPLD
  //=============================================================
  reg [15:0] cpld_a;
  reg [7:0]  cpld_d;
  wire [7:0] mem_a_hi_in = {A15, AH14, AH13, AH12, AH11, AH10, AH9, AH8};

  //=============================================================
  // 5. Конечный автомат шины (по спецификации v3.1)
  //=============================================================
  reg [3:0] state;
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
          cpld_a <= 16'h0000;
          cpld_d <= 8'h00;
      end else begin
          case (state)
              // Шаг 1-2: Ожидание ALE и спекулятивный захват по 1->0 ALE
              S_WAIT_ALE: begin
                  if (ale_fall) begin
                      cpld_a <= {mem_a_hi_in, A};
                      cpld_d <= D; // спекулятивное чтение с изолированной ШД
                  end

                  if (rd_fall) begin
                      state <= iom_in ? S_READ_IO : S_READ_MEM;
                  end else if (wr_fall) begin
                      state <= iom_in ? S_WRITE_IO : S_WRITE_MEM;
                  end
              end

              // Цикл чтения памяти (§3.2)
              S_READ_MEM: begin
                  if (rd_rise)
                      state <= S_WAIT_ALE;
              end

              // Цикл ввода из портов В/В (§3.3)
              S_READ_IO: begin
                  if (rd_rise)
                      state <= S_WAIT_ALE;
              end

              // Цикл вывода в порты В/В (§3.4)
              S_WRITE_IO: begin
                  if (wr_rise)
                      state <= S_WAIT_ALE;
              end

              // Цикл записи в память (§3.1, Шаги 3..8)
              S_WRITE_MEM: begin
                  if (clk_rise) begin
                      cpld_d <= A; // защёлкиваем данные с CPU_AD в середине T2
                      state  <= S_START_DMA;
                  end
              end

              S_START_DMA: begin
                  if (clk_fall && hlda_in)
                      state <= S_START_WRITE_MEM;
              end

              S_START_WRITE_MEM: begin
                  if (clk_rise)
                      state <= S_DO_WRITE_MEM;
              end

              S_DO_WRITE_MEM: begin
                  if (clk_fall)
                      state <= S_STOP_WRITE_MEM;
              end

              S_STOP_WRITE_MEM: begin
                  if (clk_rise)
                      state <= S_WAIT_ALE;
              end

              default: state <= S_WAIT_ALE;
          endcase
      end
  end

  //=============================================================
  // 6. Периферия портов В/В (индикатор 01H/02H)
  //=============================================================
  wire port_wr_stb = (state == S_WRITE_IO) && clk_high;
  wire seg_sel     = (cpld_a[7:0] == 8'h01);
  wire dig_sel     = (cpld_a[7:0] == 8'h02);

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


  wire kb_sel = (cpld_a[7:0] == 8'h04);

  reg [3:0] reg_kbcol;
  always @(posedge clk or posedge RST) begin
     if (RST)
         reg_kbcol[3:0] <= 4'h0;
     else if (port_wr_stb && kb_sel)
         reg_kbcol[3:0] <= A[3:0];
  end

  // Активная колонка = '1', неактивные = Hi-Z (защита от КЗ при нажатии 2 кнопок)
  assign col0 = reg_kbcol[0] ? 1'b1 : 1'bZ;
  assign col1 = reg_kbcol[1] ? 1'b1 : 1'bZ;
  assign col2 = reg_kbcol[2] ? 1'b1 : 1'bZ;
  assign col3 = reg_kbcol[3] ? 1'b1 : 1'bZ;

  // Чтение рядов по IN 04h (D4..D0 = row4..row0)
  wire [7:0] io_rd_data = kb_sel ? {3'b000, row4, row3, row2, row1, row0} : 8'hFF;


  //=============================================================
  // 7. Управление шинами и сигналами памяти (§4 Сводная таблица)
  //=============================================================
  wire in_dma_bus  = (state == S_START_WRITE_MEM) ||
                     (state == S_DO_WRITE_MEM)    ||
                     (state == S_STOP_WRITE_MEM);

  wire in_mem_wr   = (state == S_WRITE_MEM) ||
                     (state == S_START_DMA) ||
                     in_dma_bus;

  // Селекция чипа: в S_WAIT_ALE от живой A15, в остальных — от защёлкнутой cpld_a[15]
  wire active_a15  = (state == S_WAIT_ALE) ? A15 : cpld_a[15];

  assign CSr_n = active_a15;       // 0 = ПЗУ (0000h..7FFFh)
  assign CS_n  = ~active_a15;      // 0 = ОЗУ (8000h..FFFFh)
  assign CS1   = 1'b1;             // CE2 ОЗУ всегда активен ('1')

  // Разрешение выхода памяти (#OE, #OEr): 0 в режиме прогноза, 1 при записи в память
  assign OEr_n = in_mem_wr;
  assign OE_n  = in_mem_wr;

  // Строб записи ОЗУ (#WE): активен только в S_DO_WRITE_MEM
  assign WE_n  = (state != S_DO_WRITE_MEM);

  // Запрос DMA процессору (HOLD)
  assign HOLD  = (state == S_START_DMA) || in_dma_bus;

  // Двунаправленная шина CPU_AD[7:0] (в UCF названа A[7:0])
  wire [7:0] cpu_ad_out = (state == S_READ_MEM) ? cpld_d :
                          (state == S_READ_IO)  ? io_rd_data :
                                                  cpld_a[7:0];

  wire cpu_ad_oe = (state == S_READ_MEM) || (state == S_READ_IO) || in_dma_bus;
  assign A = cpu_ad_oe ? cpu_ad_out : 8'hZZ;

  // Старшая шина адреса {A15, AH14..AH8}: на выход только в DMA-записи
  assign {A15, AH14, AH13, AH12, AH11, AH10, AH9, AH8} =
      in_dma_bus ? cpld_a[15:8] : 8'hZZ;

  // Изолированная шина данных памяти D[7:0]: на выход при подготовке и выполнении записи
  assign D = in_mem_wr ? cpld_d : 8'hZZ;

  //=============================================================
  // 8. Служебные и неиспользуемые пока выводы платы
  //=============================================================
  assign READY = 1'b1;
  assign RST75 = 1'b0;
  assign SID   = RX;
  assign TX    = 1'b1;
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
