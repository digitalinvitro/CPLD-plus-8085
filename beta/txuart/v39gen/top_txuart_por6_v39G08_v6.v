`timescale 1ns / 1ps
//=====================================================================
// v39G08 v6 (2026-11-29, ночь): ФИКС ЗАПИСИ ОЗУ. База v5 (фит 99/108 МЦ).
// ДИАГНОЗ: v5 сжал импульс /WE ОЗУ до ОДНОГО такта CPLD-клока = 40 нс
//  (in_welo = S_WB3) - меньше t_WP типовой 32К ОЗУ (40-80 нс) -> запись
//  не фиксируется, тест ОЗУ FAIL при заведомо исправном ОЗУ. Дисплей/
//  клавиатура работают, потому что их тесты «100% без ОЗУ и стека».
//  Proven-версия v3.9.x давала 80 нс (in_welo = WB2||WB3) и подтверждена
//  на железе (Task 69-j); сим wb_hold_sim.py: t_WP=80нс, t_AS=30..50нс.
// ФИКС v6: флаг wb_x: /WE низкий в S_WB3 + первый проход S_WB4 (2 такта =
//  80 нс), второй проход S_WB4 = удержание адреса/данных 40 нс (t_DH/t_AH
//  с запасом; в v5 эффективное удержание было -10..+10 нс на грани).
//  Цена: +1 МЦ (wb_x), +1-2 ПТ; бюджет 99/108 -> ~102/108.
//  Топология шины, декод, IO-протокол (OUT 01h побитно, OUT 02h разряд,
//  IN 01h клавиатура) НЕ тронуты.
// - Сокращены избыточные входы ФБ у bus_reg[7:0] (убран сигнал rx_data
//   из bus_reg; байт RX UART мультиплексируется на шину A напрямую в
//   состоянии S_T2_RD, как клавиатура — это снимает 8 входов с FB1/FB3
//   и убирает необходимость в буферных триггерах D<3..7>_BUFR).
// - Сохранена унитарная адресация портов:
//   * Вывод (IOM=1, WRn=0): 01h (addr_latch[0]) - дисплей (сегменты),
//     02h (addr_latch[1]) - сдвиг колонки/разряда, 04h (addr_latch[2]) - TX UART.
//   * Ввод (IOM=1, RDn=0 / RIM): SID - готовность TX (tx_idle),
//     01h (addr_latch[0]) - {rx_ready, 2'b11, row4..row0},
//     02h (addr_latch[1]) - RX UART данные (rx_data).
//=====================================================================

module retro_pcld_top(
    input  wire       cpld_clk,
    input  wire       cpld_rst,
    input  wire       ALE,
    input  wire       WRn,
    input  wire       RDn,
    input  wire       IOM,
    input  wire       A15,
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
    (* keep = "TRUE" *) input wire SND,
    (* keep = "TRUE" *) output wire X2,
    (* keep = "TRUE" *) input wire RSTOUT,
    (* keep = "TRUE" *) input wire SOD,
    (* keep = "TRUE" *) input wire INTAn,
    (* keep = "TRUE" *) input wire HLDA,
    (* keep = "TRUE" *) input wire CLKOUT,
    (* keep = "TRUE" *) input wire S0,
    (* keep = "TRUE" *) input wire S1,
    (* keep = "TRUE" *) input wire AH8,
    (* keep = "TRUE" *) input wire AH9,
    (* keep = "TRUE" *) input wire AH10,
    (* keep = "TRUE" *) input wire AH11,
    (* keep = "TRUE" *) input wire AH12,
    (* keep = "TRUE" *) input wire AH13,
    (* keep = "TRUE" *) input wire AH14,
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

  BUFGSR u_bufgsr_rst (
      .I (cpld_rst),
      .O (RST)
  );
  
  BUFG u_bufg_clk (
      .I (cpld_clk),
      .O (clk)
  );

  assign CS1   = 1'b1;
  assign READY = 1'b1;

  //=============================================================
  // 1. Делитель тактовой частоты для X1 / X2
  //=============================================================
  reg t0_q;
  reg x1_q;
  reg x2_q;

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
  // 2. Шинный автомат (компактный, буферизация памяти и writeback)
  //=============================================================

  localparam [2:0] S_IDLE  = 3'd0,
                   S_ALE   = 3'd1,
                   S_T2    = 3'd2,
                   S_T2_RD = 3'd3,
                   S_WB1   = 3'd4,
                   S_WB2   = 3'd5,
                   S_WB3   = 3'd6,
                   S_WB4   = 3'd7;

  (* fsm_encoding = "compact" *) reg [2:0] state = S_IDLE;
  reg [7:0] addr_latch = 8'h00;
  reg [7:0] bus_reg    = 8'h00;
  reg       wb_x       = 1'b0;    // v6: фаза хвоста writeback

  wire in_wb    = (state >= S_WB2);
  // v6: /WE низкий в S_WB3 + первый проход S_WB4 = 2 такта = 80 нс (t_WP);
  // второй проход S_WB4 (wb_x=1) - /WE высокий: удержание 40 нс
  wire in_welo  = (state == S_WB3) || ((state == S_WB4) && !wb_x);
  wire wr_phase = (state >= S_WB1);
  wire rd_drive = (state == S_T2_RD) && !RDn && !ALE;

  //reg  io_wr_d     = 1'b0;
  wire io_wr         = (state == S_T2) && !WRn && IOM;
  //wire io_wr_pulse = io_wr && !io_wr_d;
  
  // Загрузка bus_reg только с шины D (чтение памяти) или A (запись)
  wire bus_ld_mem = (state == S_T2) && !RDn;
  wire bus_ld_wr  = (state == S_T2) && !WRn;

  //wire bus_ld_mem = ((state == S_T2) || (state == S_T2_RD)) && !RDn;
  //wire bus_ld_wr  = ((state == S_T2) || (state == S_T2_WR)) && !WRn;

  // Унитарная селекция портов (по 1 биту адреса)
  wire io_rd_kb    = IOM && addr_latch[0];
  wire io_rd_rx    = IOM && addr_latch[1];
  wire rx_rd_clr   = (state == S_T2_RD) && RDn && io_rd_rx;
  wire io_sh_seg   = io_wr && addr_latch[0];
  wire io_sh_dig   = io_wr && addr_latch[1];
  wire io_wr_tx_en = io_wr && addr_latch[2];

  //=============================================================
  // 4. Синхронная логика шинного автомата
  //=============================================================
  always @(posedge clk or posedge RST) begin
      if (RST) begin
          state      <= S_IDLE;
          addr_latch <= 8'h00;
          bus_reg    <= 8'h00;
          wb_x       <= 1'b0;
             //io_wr_d    <= 1'b0;
      end else begin
          //io_wr_d <= io_wr;
             
          if (state == S_ALE && ALE)
              addr_latch <= A;

          if (bus_ld_mem)
              bus_reg <= D;
          else if (bus_ld_wr)
              bus_reg <= A;

          wb_x <= (state == S_WB4) && !wb_x;  // v6: 0->1 на первом проходе

          case (state)
              S_IDLE: begin
                  if (ALE) state <= S_ALE;
              end
              S_ALE: begin
                  if (!ALE) state <= S_T2;
              end
              S_T2: begin
                  if (ALE)
                      state <= S_ALE;
                  else if (!RDn)
                      state <= S_T2_RD;
                  else if (!WRn)
                      state <= (!IOM && A15) ? S_WB1 : S_IDLE;
              end
              S_T2_RD: begin
                  if (RDn || ALE) state <= ALE ? S_ALE : S_IDLE;
              end
              S_WB1: begin
                  if (WRn) state <= S_WB2;
              end
              S_WB2:   state <= S_WB3;
              S_WB3:   state <= S_WB4;
              S_WB4:   if (wb_x) state <= S_IDLE;  // v6: 2-й проход = удержание
              default: state <= S_IDLE;
          endcase		 
      end
  end

  //=============================================================
  // 3. Периферия v39G08
  //=============================================================
  wire [6:0] seg_q;
  DISP_PIPELINE u_disp (
      .clk       (clk),
      .gsr       (RST),
      .sh_seg_en (io_sh_seg),
      .sh_dig_en (io_sh_dig),
      .Din       (A[0]),
      .seg_out   (seg_q),
      .dig_out   (dig),
      .col_out   ({col3, col2, col1, col0})
  );
  assign seg = {1'b1, seg_q};

  wire       tx_busy_w;
  wire       tx_idle = ~tx_busy_w;
  wire       tx_baud_tick;
  wire [7:0] rx_data;
  wire       rx_ready;

  TXUART_CLKOUT_RALL u_txuart (
      .clk       (clk),
      .gsr       (RST),
      .clkout_in (CLKOUT),
      .wr_en     (io_wr_tx_en),
      .din       (A),
      .tx_out    (TX),
      .tx_busy   (tx_busy_w),
      .baud_tick (tx_baud_tick)
  );

  RXUART_2M u_rxuart (
      .clk      (clk),
      .gsr      (RST),
      .rx_in    (RX),
      .rd_clr   (rx_rd_clr),
      .dout     (rx_data),
      .rx_ready (rx_ready)
  );
  assign SID = tx_idle;
  wire [7:0] kb_stat_byte = {rx_ready, 2'b11, row4, row3, row2, row1, row0};

  RESET_CPU u_reset_cpu (
      .clkout_in (CLKOUT),
      .gsr       (RST),
      .reset_in  (RESET_IN)
  );

  INTERVAL_TIMER u_timer (
      .clk     (clk),
      .gsr     (RST),
      .tick_in (tx_baud_tick),
      .irq_out (RST75)
  );


  //=============================================================
  // 5. Тристейт-драйверы шин A/D и управление памятью
  //=============================================================
  wire [7:0] rd_mux = io_rd_kb ? kb_stat_byte : (io_rd_rx ? rx_data : bus_reg);

  assign A = rd_drive ? rd_mux : (in_wb ? addr_latch : 8'bZZZZZZZZ);
  assign D = in_wb    ? bus_reg : 8'bZZZZZZZZ;

  assign CSr_n = A15 | IOM;
  assign CS_n  = in_wb ? 1'b0 : (!A15 | IOM);
  assign OEr_n = CSr_n | wr_phase;
  assign OE_n  = CS_n  | wr_phase;
  assign WE_n  = !in_welo;

endmodule

module DISP_PIPELINE(
    input  wire       clk,
    input  wire       gsr,
    input  wire       sh_seg_en,
    input  wire       sh_dig_en,
    input  wire       Din,
    output wire [6:0] seg_out,
    output wire [3:0] dig_out,
    output wire [3:0] col_out
);
    reg [6:0] seg_reg = 7'h7F;      // После сброса все сегменты погашены (активный уровень 0)
    reg [3:0] dig_reg = 4'b1110;    // После сброса активен 0-й разряд (бегущая 1 для ключей)
    reg [3:0] col_reg = 4'b0001;    // После сброса активна 0-я колонка (бегущая 1 для матрицы)

    always @(posedge clk or posedge gsr) begin
        if (gsr) begin
            seg_reg <= 7'h7F;
            dig_reg <= 4'b1110;
            col_reg <= 4'b0001;
        end else begin
            if (sh_seg_en)
                seg_reg <= {!Din, seg_reg[6:1]};
            if (sh_dig_en) begin
                dig_reg <= {dig_reg[2:0], dig_reg[3:3]};
                col_reg <= {col_reg[2:0], col_reg[3:3]};
            end
        end
    end

    assign seg_out = seg_reg[6:0];
    assign dig_out = dig_reg[3:0];
    assign col_out = col_reg[3:0];
endmodule

module TXUART_CLKOUT_RALL (
    input  wire       clk,
    input  wire       gsr,
    input  wire       clkout_in,
    input  wire       wr_en,
    input  wire [7:0] din,
    output wire       tx_out,
    output wire       tx_busy,
    output wire       baud_tick
);
    reg [8:0] shreg = 9'h000;
    reg ck_q = 1'b0;
    reg ck_d = 1'b0;
    reg load_q = 1'b0;
    reg [1:0] bo_cnt = 2'b00;

    wire ck_rise = ck_q & ~ck_d;

    always @(posedge clk or posedge gsr) begin
        if (gsr) begin
            ck_q <= 1'b0;
            ck_d <= 1'b0;
        end else begin
            ck_q <= clkout_in;
            ck_d <= ck_q;
        end
    end

    wire tx_busy_w = |shreg;
    assign tx_busy = tx_busy_w;
    assign baud_tick = ck_rise & (bo_cnt == 2'd2);

    always @(posedge clk or posedge gsr) begin
        if (gsr)
            load_q <= 1'b0;
        else
            load_q <= wr_en && !tx_busy_w;
    end

    always @(posedge clk or posedge gsr) begin
        if (gsr) begin
            bo_cnt <= 2'b00;
        end else if (load_q) begin
            bo_cnt <= 2'b00;
        end else if (ck_rise) begin
            if (bo_cnt == 2'd2)
                bo_cnt <= 2'b00;
            else
                bo_cnt <= bo_cnt + 2'd1;
        end
    end

    always @(posedge clk or posedge gsr) begin
        if (gsr) begin
            shreg <= 9'h000;
        end else if (load_q) begin
            shreg <= {~din, 1'b1};
        end else if (baud_tick) begin
            shreg <= {1'b0, shreg[8:1]};
        end
    end

    assign tx_out  = ~shreg[0];
endmodule

module RXUART_2M (
    input  wire       clk,
    input  wire       gsr,
    input  wire       rx_in,
    input  wire       rd_clr,
    output wire [7:0] dout,
    output wire       rx_ready
);
    reg [3:0] os_cnt     = 4'd0;
    reg [3:0] nsamp      = 4'd0;
    reg [7:0] rx_shreg_n = 8'h00;

    wire os_half = (os_cnt == 4'd5);
    wire os_end  = (os_cnt == 4'd11);

    always @(posedge clk or posedge gsr) begin
        if (gsr) begin
            os_cnt     <= 4'd0;
            nsamp      <= 4'd0;
            rx_shreg_n <= 8'h00;
        end else begin
            if (nsamp == 4'd0) begin
                os_cnt <= 4'd0;
                if (!rx_in)
                    nsamp <= 4'd9;
            end else begin
                if (os_half) begin
                    case (nsamp)
                        4'd9:  nsamp <= (!rx_in) ? 4'd8 : 4'd0;
                        4'd1:  begin
                                   rx_shreg_n <= {~rx_in, rx_shreg_n[7:1]};
                                   nsamp      <= 4'd14;
                               end
                        4'd14: nsamp <= (rx_in) ? 4'd15 : 4'd0;
                        4'd15: ;
                        default: begin
                                   rx_shreg_n <= {~rx_in, rx_shreg_n[7:1]};
                                   nsamp      <= nsamp - 4'd1;
                               end
                    endcase
                end
                os_cnt <= os_end ? 4'd0 : (os_cnt + 4'd1);
            end
            if (rd_clr && (nsamp == 4'd15))
                nsamp <= 4'd0;
        end
    end

    assign dout     = ~rx_shreg_n;
    assign rx_ready = (nsamp == 4'd15);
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

module INTERVAL_TIMER (
    input  wire clk,
    input  wire gsr,
    input  wire tick_in,
    output wire irq_out
);
    reg [0:0] tmr_lo = 1'd0;
    reg [0:0] tmr_hi = 1'd0;

    wire carry_lo = tick_in && (&tmr_lo);

    always @(posedge clk or posedge gsr) begin
        if (gsr) begin
            tmr_lo <= 1'd0;
            tmr_hi <= 1'd0;
        end else begin
            if (tick_in)
                tmr_lo <= tmr_lo + 1'd1;
            if (carry_lo)
                tmr_hi <= tmr_hi + 1'd1;
        end
    end

    assign irq_out = tmr_hi;
endmodule
