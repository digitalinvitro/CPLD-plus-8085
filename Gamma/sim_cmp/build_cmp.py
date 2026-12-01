#!/usr/bin/env python3
"""Сборка сравнительной среды для test_cpld_8085_R.v:
- tb_exec_v4.vh (исполнитель с иерархическими ссылками на cpld_d);
- test_cpld_8085_R_o1.v: 7 состояний / 3 триггера FSM (чтения слиты,
  WE+hold слиты в S_DO_STOP с фазовым гейтом /WE);
- test_cpld_8085_R_o2.v: o1 + 2-ступенчатые синхронизаторы (8->4 FF -> 4 МЦ);
- конвертация Intel HEX -> memh (test_DISP5, monitor_ACdE_v3.1).
Копии o1/o2 в Gamma/ (CP1251 + UTF-8)."""
from pathlib import Path

B = Path('/home/z/my-project')
G = B / 'CPLD-plus-8085/Gamma'
S = B / 'scripts/cpld8085'
S.mkdir(exist_ok=True)

# ---------- 1. tb_exec_v4.vh ----------
s = (B / 'scripts/tb_exec_v3.vh').read_text(encoding='utf-8')
assert 'dut.bus_reg' in s
s = s.replace('dut.bus_reg', 'dut.cpld_d')
(S / 'tb_exec_v4.vh').write_text(s, encoding='utf-8')
print('tb_exec_v4.vh OK')

# ---------- 2. варианты o1/o2 ----------
src = (G / 'test_cpld_8085_R.v').read_bytes().decode('cp1251')

FSM_OLD = """  //=============================================================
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
  end"""

FSM_NEW = """  //=============================================================
  // 5. Конечный автомат шины (ОПТИМИЗАЦИЯ o1: 8 состояний = 3 триггера,
  //    ровно как заявлено в спеке v3.1). Чтение ПЗУ и чтение порта слиты
  //    в S_READ: выдача мультиплексируется по IOM (стабилен весь цикл).
  //    Импульс /WE и hold-фаза ОСТАВЛЕНЫ раздельными состояниями:
  //    слияние с фазовым гейтом /WE&&CLK_OUT=1 в 320-нс состоянии ОТВЕРГНУТО
  //    симуляцией (расщепление импульса 120+40 нс вместо 160).
  //    Кодирование: HOLD = state[2]; in_dma_bus = state[2]&(state[1]|state[0]);
  //    in_mem_wr = state[2] | (state[1]&state[0]).
  //=============================================================
  reg [2:0] state;

  localparam [2:0]
      S_WAIT_ALE   = 3'd0,
      S_READ       = 3'd1,  // чтение памяти ИЛИ порта (выдача по IOM)
      S_WRITE_IO   = 3'd2,
      S_WRITE_MEM  = 3'd3,
      S_START_DMA  = 3'd4,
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
  end"""

CTRL_OLD = """  wire in_dma_bus  = (state == S_START_WRITE_MEM) ||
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
  assign A = cpu_ad_oe ? cpu_ad_out : 8'hZZ;"""

CTRL_NEW = """  // декод фаз подобран под кодирование состояний (дешёвые термы)
  wire in_dma_bus  = state[2] & (state[1] | state[0]);   // 5,6,7
  wire in_mem_wr   = state[2] | (state[1] & state[0]);   // 3..7

  wire active_a15  = (state == S_WAIT_ALE) ? A15 : cpld_a[15:15];

  assign CSr_n = active_a15;       // 0 = ПЗУ (0000h..7FFFh)
  assign CS_n  = ~active_a15;      // 0 = ОЗУ (8000h..FFFFh)
  assign CS1   = 1'b1;

  assign OEr_n = in_mem_wr;
  assign OE_n  = in_mem_wr;
  assign WE_n  = (state != S_DO_WRITE_MEM);  // /WE=0 только в S_DO_WRITE_MEM
  assign HOLD  = state[2];                   // 4,5,6,7 (запрос DMA)

  wire [7:0] cpu_ad_out = (state == S_READ) ? (IOM ? io_rd_data : cpld_d) :
                                                  cpld_a[7:0];

  wire cpu_ad_oe = (state == S_READ) || in_dma_bus;
  assign A = cpu_ad_oe ? cpu_ad_out : 8'hZZ;"""

for name in (FSM_OLD, CTRL_OLD):
    assert name in src, name[:60]

o1 = src.replace(FSM_OLD, FSM_NEW).replace(CTRL_OLD, CTRL_NEW)

SYNC_OLD = """  reg [2:0] clkout_s;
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
  wire wr_rise  = (wrn_s[2:1]    == 2'b01); // 0 -> 1 (конец записи)"""

SYNC_NEW = """  // ОПТИМИЗАЦИЯ o2: 2-ступенчатые синхронизаторы (детекторы срезов по
  // паре {предыдущий, текущий}: латентность детектора та же - 2 такта 25 МГц;
  // экономия 4 макроячеек). ОГОВОРКА: спека v3.1 п.1 предписывает 3-битные
  // сдвиговые регистры; 2-ступ. вариант - отступление от буквы спеки.
  reg [1:0] clkout_s;
  reg [1:0] ale_s;
  reg [1:0] rdn_s;
  reg [1:0] wrn_s;

  always @(posedge clk or posedge RST) begin
      if (RST) begin
          clkout_s <= 2'b00;
          ale_s    <= 2'b00;
          rdn_s    <= 2'b11;
          wrn_s    <= 2'b11;
      end else begin
          clkout_s <= {clkout_s[0], CLKOUT};
          ale_s    <= {ale_s[0],    ALE};
          rdn_s    <= {rdn_s[0],    RDn};
          wrn_s    <= {wrn_s[0],    WRn};
      end
  end

  wire clk_rise = (clkout_s == 2'b01); // 0 -> 1 (середина такта Tn)
  wire clk_fall = (clkout_s == 2'b10); // 1 -> 0 (граница тактов)
  wire clk_high =  clkout_s[0];        // высокий уровень CLK_OUT
  wire ale_fall = (ale_s    == 2'b10); // 1 -> 0 (конец импульса ALE)
  wire rd_fall  = (rdn_s    == 2'b10); // 1 -> 0 (начало чтения)
  wire rd_rise  = (rdn_s    == 2'b01); // 0 -> 1 (конец чтения)
  wire wr_fall  = (wrn_s    == 2'b10); // 1 -> 0 (начало записи)
  wire wr_rise  = (wrn_s    == 2'b01); // 0 -> 1 (конец записи)"""

assert SYNC_OLD in src
o2 = o1.replace(SYNC_OLD, SYNC_NEW)

for txt, nm in ((o1, 'o1'), (o2, 'o2')):
    txt.encode('cp1251')
    (S / f'test_cpld_8085_R_{nm}.v').write_text(txt, encoding='utf-8')
    (S / f'test_cpld_8085_R_{nm}_utf8.v').write_text(txt, encoding='utf-8')
    (G / f'test_cpld_8085_R_{nm}.v').write_bytes(txt.encode('cp1251'))
    print(f'{nm} OK ({txt.count(chr(10))} строк)')

# ---------- 2b. вариант o3: перекодировка под cpu_ad_oe = 1 терм ----------
# Группы кодов: {WAIT, WRITE_IO, WRITE_MEM, START_DMA} = 0xx (AD не ведём),
# {READ, START_WRITE, DO_WRITE, STOP_WRITE} = 1xx (AD ведём) ->
# cpu_ad_oe = state[2] (ОДИН терм) -> фиттер может свернуть 8 отдельных
# OE-макроячеек шины A (A<n>_BUFR в отчёте) в PTOE самих пиновых МЦ = -8 МЦ.
O3_LP_OLD = """  localparam [2:0]
      S_WAIT_ALE   = 3'd0,
      S_READ       = 3'd1,  // чтение памяти ИЛИ порта (выдача по IOM)
      S_WRITE_IO   = 3'd2,
      S_WRITE_MEM  = 3'd3,
      S_START_DMA  = 3'd4,
      S_START_WRITE_MEM = 3'd5, // ША на вывод, #WE = 1 (160 нс)
      S_DO_WRITE_MEM    = 3'd6, // ША на вывод, #WE = 0 (160 нс)
      S_STOP_WRITE_MEM  = 3'd7; // ША на вывод, #WE = 1 (160 нс)"""
O3_LP_NEW = """  // Кодирование o3: группа 1xx = "CPLD ведёт CPU_AD" (чтение + DMA-ША),
  // группа 0xx = "CPU_AD в Hi-Z" -> cpu_ad_oe = state[2] (один терм).
  localparam [2:0]
      S_WAIT_ALE   = 3'd0,
      S_WRITE_IO   = 3'd1,
      S_WRITE_MEM  = 3'd2,
      S_START_DMA  = 3'd3,
      S_READ       = 3'd4,      // чтение памяти ИЛИ порта (выдача по IOM)
      S_START_WRITE_MEM = 3'd5, // ША на вывод, #WE = 1 (160 нс)
      S_DO_WRITE_MEM    = 3'd6, // ША на вывод, #WE = 0 (160 нс)
      S_STOP_WRITE_MEM  = 3'd7; // ША на вывод, #WE = 1 (160 нс)"""
O3_CTRL_OLD = CTRL_NEW
O3_CTRL_NEW = """  // декод фаз (o3): ключевой - cpu_ad_oe одним термом state[2]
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
  assign A = cpu_ad_oe ? cpu_ad_out : 8'hZZ;"""
assert O3_LP_OLD in o1 and O3_CTRL_OLD in o1
o3 = o1.replace(O3_LP_OLD, O3_LP_NEW).replace(O3_CTRL_OLD, O3_CTRL_NEW)
o3 = o3.replace('(ОПТИМИЗАЦИЯ o1: 8 состояний = 3 триггера,',
                '(ОПТИМИЗАЦИЯ o3: 8 состояний = 3 триггера + кодирование под')
o3 = o3.replace('ровно как заявлено в спеке v3.1). Чтение ПЗУ и чтение порта слиты',
                'cpu_ad_oe=state[2]). Чтение ПЗУ и чтение порта слиты')
o3.encode('cp1251')
(S / 'test_cpld_8085_R_o3.v').write_text(o3, encoding='utf-8')
(S / 'test_cpld_8085_R_o3_utf8.v').write_text(o3, encoding='utf-8')
(G / 'test_cpld_8085_R_o3.v').write_bytes(o3.encode('cp1251'))
print(f'o3 OK ({o3.count(chr(10))} строк)')

# ---------- 3. Intel HEX -> memh ----------
def hex2memh(hp, mp):
    mem = {}
    for ln in Path(hp).read_text().splitlines():
        ln = ln.strip()
        if not ln.startswith(':'):
            continue
        cnt = int(ln[1:3], 16); addr = int(ln[3:7], 16); typ = int(ln[7:9], 16)
        data = ln[9:9 + 2 * cnt]
        if typ == 0:
            for i in range(cnt):
                mem[addr + i] = int(data[2 * i:2 * i + 2], 16)
        elif typ == 1:
            break
    if not mem:
        print(f'{hp}: ПУСТО'); return
    lo, hi = min(mem), max(mem)
    with open(mp, 'w') as f:
        f.write(f'@{lo:04X}\n')
        for a in range(lo, hi + 1):
            f.write(f'{mem.get(a, 0):02X}\n')
    print(f'{mp}: @{lo:04X}..{hi:04X} ({hi - lo + 1} байт)')

hex2memh(G / 'test/test_DISP5.hex', B / 'scripts/memh/cmp_DISP5.memh')
hex2memh(G / 'test/test_RAM.hex',   B / 'scripts/memh/cmp_RAM.memh')
hex2memh(G / 'monitor/monitor_ACdE_v3.1.hex', B / 'scripts/memh/cmp_monitor.memh')
