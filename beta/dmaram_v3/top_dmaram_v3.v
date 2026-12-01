//=====================================================================
// top_dmaram_v3.v - МИНИМАЛЬНЫЙ автомат шины ПО СПЕКЕ v3.0 (30.11.2026)
// "Спецификация арбитра шин CPLD для Intel 8085A, версия 3.0" - 8-состоя-
// ний FSM (3 триггера), прогноз чтения (память открыта постоянно), спекул-
// ятивный CPLD_D на спаде ALE, DMA-запись через захват шины (HOLD/HLDA).
// Модуль retro_pcld_top - совместим по пинам с платой (EPM7064S-TC100).
//
// Ключевые решения v3 (все сверены с Intel-ДШ 8085A, ref/datasheets):
//  - захват данных записи в СЕРЕДИНЕ T2 (срез CLK_OUT 0->1): по ДШ данные
//    валидны не позднее WR#+t_WDL(40 нс), WR# падает не ранее адрес+270 нс
//    (t_LA) -> к середине T2 данные гарантированно стабильны (запас 40 нс).
//  - старт ведения адреса: HLDA=1 И срез CLK_OUT 1->0 (граница такта):
//    по ДШ HLDA валидна за t_HACK>=110 нс до спада CLK - сэмпл чистый.
//    Перекрытие с хвостом плавания ЦП t_HABF<=210 нс (ДШ max) - допущено
//    спекой (~50 нс при HLDA в середине такта); /WE опускается через 160
//    нс после старта - запись идет ПОСЛЕ окончания перекрытия (запас 60 нс
//    даже в худшем случае ДШ).
//  - WE=160 нс + удержание адреса/данных/CS еще 160 нс (CPLD_STOP_WRITE_MEM)
//    - t_AH/t_CS любой СРАМ перекрыты с 10-кратным запасом.
//  - HOLD снимается при возврате в CPLD_WAIT_ALE (после отпускания шин).
//  - запись в область ПЗУ (CPLD_A[15]=0) идет тем же FSM, но ОЗУ не выбрано
//    (CS=1 пассив) - WE=0 игнорируется ОЗУ, ПЗУ к WE не подключено.
//  - двухкаскадные синхронизаторы 25 МГц на асинхронных входах (§5 v3).
//  - 256 портов: CPLD_A[7:0] - адрес порта; запись в порт - CE-окно при
//    CLK_OUT=1 во 2-й половине T2 (синхронно по 25 МГц; финальное значение
//    = последний сэмпл окна, данные в окне стабильны по t_WDL+t_LA).
//  Минимальность: периферии нет. Порты: запись -> port_q (наблюдение),
//  чтение порта = 00h. Внешне управляемые пины оставлены keep-входами
//  (RX=CH340G.TXD, SOD/RSTOUT/INTAn/S0/S1=CPU) - иначе фиттер заземлит их
//  как unused IO и устроит борьбу с выходами микросхем.
//  Такт: X1=6.25 МГц (CLK/4), машинные 3.125 МГц (T=320 нс) - верхняя
//  граница 8085A (tCYC min=320 нс по ДШ); см. ревью о 8085A-2.
//=====================================================================

module retro_pcld_top (
    input  wire       clk,          // 25 МГц, P29
    input  wire       RST,          // SW20, P1: покой 0, нажатие 1
    input  wire       ALE,          // cpu1, P93 (нога 30)
    input  wire       WRn,          // cpu2, P92 (нога 31)
    input  wire       RDn,          // cpu3, P91 (нога 32)
    input  wire       IOM,          // cpu5, P88 (нога 34): 1=IO, 0=память
    inout  wire       A15,          // P97, сеть A15: вход (ведет ЦП), выход в DMA (A15 ОЗУ)
    inout  wire [7:0] A,            // AD0-7 ЦП = A[7:0] ПЗУ/ОЗУ (P26/P21/P19/P17/P15/P13/P11/P9)
    inout  wire [7:0] D,            // изолированная MEM_D (P30/P32/P35/P36/P34/P31/P27/P22)
    output wire       CSr_n,        // P20 #CSr U10.22 (/CE ПЗУ, акт. 0)
    output wire       OEr_n,        // P16 #OEr U10.24 (/OE ПЗУ, акт. 0)
    output wire       CS_n,         // P25 #CS U4.20 (/CE ОЗУ, акт. 0)
    output wire       OE_n,         // P37 #OE U4.24 (/OE ОЗУ, акт. 0)
    output wire       WE_n,         // P24 /WE U4.29 (акт. 0)
    output wire       CS1,          // P99 CE2 ОЗУ U4.30, константа 1
    output wire       X1,           // P68 cpu21 клок ЦП 6.25 МГц
    (* keep = "TRUE" *) output wire X2,   // P69 cpu20 противофаза
    output wire       READY,        // P87 cpu6, константа 1
    output wire       RESET_IN,     // P84 cpu7, ~(RST|POR)
    output wire       HOLD,         // P81 cpu10 (RQM, нога 39)
    input  wire       HLDA,         // P82 cpu9 (AKRQM, нога 38)
    input  wire       CLKOUT,       // P83 cpu8 (нога 37): фазировка DMA
    (* keep = "TRUE" *) input wire RX,        // P38 CH340G.TXD (заземлять НЕЛЬЗЯ)
    (* keep = "TRUE" *) input wire SOD,       // P72 cpu18 (заземлять НЕЛЬЗЯ)
    (* keep = "TRUE" *) input wire RSTOUT,    // P70 cpu19 (заземлять НЕЛЬЗЯ)
    (* keep = "TRUE" *) input wire INTAn,     // P80 cpu11 (заземлять НЕЛЬЗЯ)
    (* keep = "TRUE" *) input wire S0,        // P94 cpu0 (заземлять НЕЛЬЗЯ)
    (* keep = "TRUE" *) input wire S1,        // P89 cpu4 (заземлять НЕЛЬЗЯ)
    (* keep = "TRUE" *) inout wire AH8,       // P10 цепь A8: вход в циклах, выход в DMA
    (* keep = "TRUE" *) inout wire AH9,       // P12 цепь A9
    (* keep = "TRUE" *) inout wire AH10,      // P18 цепь A10
    (* keep = "TRUE" *) inout wire AH11,      // P14 цепь A11
    (* keep = "TRUE" *) inout wire AH12,      // P4  цепь A12
    (* keep = "TRUE" *) inout wire AH13,      // P8  цепь A13
    (* keep = "TRUE" *) inout wire AH14       // P3  цепь A14
);

  //=============================================================
  // Делитель 25 МГц -> X1 = 6.25 МГц (CLK/4), X2 - противофаза
  // (по ДШ Intel: внешний клок на X1, X2 push-pull - схема Fig.4e 8085A-2).
  //=============================================================
  reg  t0_q = 1'b0;
  reg  x1_q = 1'b1;
  reg  x2_q = 1'b0;
  wire por_ce;
  always @(posedge clk)
    t0_q <= ~t0_q;
  always @(posedge clk)
    if (t0_q) x1_q <= ~x1_q;
  always @(posedge clk)
    x2_q <= ~(x1_q ^ t0_q);
  assign X1 = x1_q;
  assign X2 = x2_q;
  assign por_ce = ~t0_q & ~x1_q;

  //=============================================================
  // POR: 8-битный сдвиговый регистр (сброс автомата при подаче питания,
  // §5 v3: HOLD=0, WE=1, шины Hi-Z, состояние CPLD_WAIT_ALE).
  //=============================================================
  reg [7:0] por_sh = 8'hFF;
  reg  por_run = 1'b1;
  wire rst = RST | por_run;
  always @(posedge clk) begin
    por_run <= por_sh[0];
    if (por_ce) por_sh <= {1'b0, por_sh[7:1]};
  end

  //=============================================================
  // Двухкаскадные синхронизаторы асинхронных входов + детекторы срезов
  // (§5 v3: защита от метастабильности; детекторы привязаны к реальным
  // физическим фронтам CLK_OUT, скьюх t_XKXL/t_XKR 30..120 нс учтен самим
  // использованием пина CLKOUT, а не производного клока).
  //=============================================================
  reg ale_s0, ale_s1, ale_q;
  reg wr_s0,  wr_s1,  wr_q;
  reg rd_s0,  rd_s1,  rd_q;
  reg hl_s0,  hl_s1,  hl_q;
  reg ck_s0,  ck_s1,  ck_q;
  reg iom_s0, iom_s1;
  always @(posedge clk) begin
    ale_s0 <= ALE;    ale_s1 <= ale_s0;    ale_q <= ale_s1;
    wr_s0  <= WRn;    wr_s1  <= wr_s0;     wr_q  <= wr_s1;
    rd_s0  <= RDn;    rd_s1  <= rd_s0;     rd_q  <= rd_s1;
    hl_s0  <= HLDA;   hl_s1  <= hl_s0;     hl_q  <= hl_s1;
    ck_s0  <= CLKOUT; ck_s1  <= ck_s0;     ck_q  <= ck_s1;
    iom_s0 <= IOM;    iom_s1 <= iom_s0;
  end
  wire ale_rise =  ale_s1 & ~ale_q;
  wire ale_fall = ~ale_s1 &  ale_q;
  wire wr_rise  =  wr_s1 & ~wr_q;
  wire wr_fall  = ~wr_s1 &  wr_q;
  wire rd_rise  =  rd_s1 & ~rd_q;
  wire rd_fall  = ~rd_s1 &  rd_q;
  wire hl_hi    =  hl_s1;
  wire ck_hi    =  ck_s1;                          // середина такта (2-я половина)
  wire ck_rise  =  ck_s1 & ~ck_q;                  // срез 0->1: середина такта Tn
  wire ck_fall  = ~ck_s1 &  ck_q;                  // срез 1->0: граница тактов
  wire iom_q    =  iom_s1;                         // 0=память, 1=порты

  //=============================================================
  // Регистры спеки v3 (§2):
  //   CPLD_A[15:0] - 16 триггеров: полный адрес (захват по спаду ALE);
  //   CPLD_D[7:0]  - 8 триггеров: спекулятивный байт с MEM_D (спад ALE),
  //                  перезагрузка данными ЦП в середине T2 (CPU_START_DMA).
  //=============================================================
  reg [7:0]  addr_latch = 8'h00;   // CPLD_A[7:0]  (AD0-7, и адрес порта В/В)
  reg [6:0]  addr_h     = 7'h00;   // CPLD_A[14:8] (A8-14)
  reg        sel15      = 1'b0;    // CPLD_A[15]   (селектор ПЗУ/ОЗУ)
  reg [7:0]  bus_reg    = 8'h00;   // CPLD_D[7:0]
  reg [7:0]  port_q     = 8'h00;   // минимальный порт: последний байт записи в В/В
  reg        we_q       = 1'b0;    // внутренний /WE DMA-окна

  //=============================================================
  // Конечный автомат шины: 8 состояний, 3 триггера (§2 v3).
  //=============================================================
  localparam S_WAIT        = 3'd0,  // CPLD_WAIT_ALE (исходное; T1 внутри)
             S_READ_MEM    = 3'd1,  // CPLD_READ_MEM
             S_READ_IO     = 3'd2,  // CPLD_READ_IO
             S_WRITE_IO    = 3'd3,  // CPU_WRITE_IO
             S_WRITE_MEM   = 3'd4,  // CPU_WRITE_MEM
             S_START_DMA   = 3'd5,  // CPU_START_DMA
             S_START_WRITE = 3'd6,  // CPLD_START_WRITE_MEM
             S_STOP_WRITE  = 3'd7;  // CPLD_STOP_WRITE_MEM
  reg [2:0] state = S_WAIT;

  // фазы ведения шин (таблица §4 v3)
  wire forecast   = (state == S_WAIT) || (state == S_READ_MEM) ||
                    (state == S_READ_IO) || (state == S_WRITE_IO); // память открыта на чтение
  wire mem_close  = (state == S_WRITE_MEM) || (state == S_START_DMA) ||
                    (state == S_START_WRITE) || (state == S_STOP_WRITE); // запись: OE памяти закрыт
  wire dma_addr   = (state == S_START_WRITE) || (state == S_STOP_WRITE); // CPLD ведет адресные шины
  wire mem_d_drv  = (state == S_WRITE_MEM) || (state == S_START_DMA) || dma_addr; // CPLD ведет MEM_D
  wire rd_drive   = (state == S_READ_MEM)  || (state == S_READ_IO);  // CPLD ведет CPU_AD (данные)
  wire dma_hold   = (state == S_START_DMA) || dma_addr;              // HOLD=1
  wire dma_write  = dma_addr;   // алиас для детектора боёв TB (сильный драйв AD)

  // вход "живой" A15 (в прогнозе селектор чипа от линии MEM_A15, §3.1 п.1)
  wire a15_in     = A15;

  always @(posedge clk) begin
    if (rst) begin
      state      <= S_WAIT;
      addr_latch <= 8'h00; addr_h <= 7'h00; sel15 <= 1'b0;
      bus_reg    <= 8'h00; port_q <= 8'h00; we_q  <= 1'b0;
    end else begin
      // --- Шаг 2 (§3.x): захват адреса и спекулятивное чтение по спаду ALE ---
      if (ale_fall) begin
        addr_latch <= A;                                   // AD0-7 (ЦП ведет адрес)
        addr_h     <= {AH14, AH13, AH12, AH11, AH10, AH9, AH8};
        sel15      <= a15_in;                              // CPLD_A[15]
        bus_reg    <= D;                                   // спекулятивный CPLD_D <= MEM_D
      end
      // --- §3.4 п.4: CE-окно записи в порт (CLK_OUT=1 во 2-й половине T2):
      //     синхронный сэмпл по 25 МГц; финальное значение = последний сэмпл ---
      if (state == S_WRITE_IO && ck_hi) port_q <= A;
      // --- Шаг 4 (§3.1): перезагрузка CPLD_D данными ЦП в середине T2 ---
      if (state == S_WRITE_MEM && ck_rise) bus_reg <= A;
      // --- Шаг 6 (§3.1): /WE опускается на срезе 0->1 через 160 нс после
      //     старта ведения адреса (адреса уже стабильны после перекрытия) ---
      if (state == S_START_WRITE && ck_rise) we_q <= 1'b1;
      // --- Шаг 7: /WE поднимается при входе в CPLD_STOP_WRITE_MEM ---
      if (state == S_STOP_WRITE) we_q <= 1'b0;
      // --- переходы автомата ---
      case (state)
        S_WAIT: begin
          if (rd_fall && !iom_q)      state <= S_READ_MEM;
          else if (rd_fall && iom_q)  state <= S_READ_IO;
          else if (wr_fall && !iom_q) state <= S_WRITE_MEM;
          else if (wr_fall && iom_q)  state <= S_WRITE_IO;
        end
        S_READ_MEM, S_READ_IO: if (rd_rise) state <= S_WAIT;   // §3.2/3.3 п.4
        S_WRITE_IO:            if (wr_rise) state <= S_WAIT;   // §3.4 п.5
        S_WRITE_MEM:           if (ck_rise) state <= S_START_DMA; // середина T2: HOLD=1
        S_START_DMA:           if (hl_hi && ck_fall) state <= S_START_WRITE; // конец такта при HLDA
        S_START_WRITE:         if (ck_fall) begin state <= S_STOP_WRITE; we_q <= 1'b0; end
        S_STOP_WRITE:          if (ck_rise) state <= S_WAIT;   // выход из DMA: HOLD=0
        default: state <= S_WAIT;
      endcase
    end
  end

  //=============================================================
  // Тристейт-драйверы (таблица §4 v3):
  //  CPU_AD: ВЫВОД в READ_* (CPLD_D / порт) и в START/STOP_WRITE (адрес A7-0);
  //  MEM_A (A8-15, A15): ВЫВОД только в START/STOP_WRITE (полный адрес);
  //  MEM_D: ВЫВОД в CPU_WRITE_MEM/CPU_START_DMA (CPLD_D) и START/STOP_WRITE.
  //  В перекрытии с ЦП: ЦП к этому моменту держит шины еще t_HABF<=210 нс -
  //  допущение спеки; /WE приходит на 160 нс позже старта ведения.
  //=============================================================
  assign A = dma_addr ? addr_latch
           : rd_drive ? (state == S_READ_IO ? 8'h00 : bus_reg)  // чтение порта: периферии нет - 00h
           : 8'bZZZZZZZZ;
  assign D = mem_d_drv ? bus_reg : 8'bZZZZZZZZ;
  assign AH8  = dma_addr ? addr_h[0] : 1'bz;
  assign AH9  = dma_addr ? addr_h[1] : 1'bz;
  assign AH10 = dma_addr ? addr_h[2] : 1'bz;
  assign AH11 = dma_addr ? addr_h[3] : 1'bz;
  assign AH12 = dma_addr ? addr_h[4] : 1'bz;
  assign AH13 = dma_addr ? addr_h[5] : 1'bz;
  assign AH14 = dma_addr ? addr_h[6] : 1'bz;
  assign A15  = dma_addr ? sel15     : 1'bz;
  assign HOLD = dma_hold;   // RQM: от середины T2 до полного выхода из DMA (§3.1 п.4/8)

  //=============================================================
  // Декод памяти (§3.1 п.1 "прогноз чтения", таблица §4):
  //  - прогноз (WAIT/READ_*/WRITE_IO): память открыта на выход (#OE=0),
  //    селектор чипа: WAIT - от живой A15; READ_*/WRITE_IO - от защелкнутой
  //    CPLD_A[15] (§3.4 п.3);
  //  - запись в память (WRITE_MEM/START_DMA/START/STOP): выходы памяти
  //    запрещены (#OE=1), селектор от CPLD_A[15]; при CPLD_A[15]=0 ОЗУ
  //    не выбрано (примечание §3.1) - WE=0 игнорируется ОЗУ;
  //  - /WE активен только в DMA-окне (we_q);
  //  - CS1 (CE2 ОЗУ) = константа 1 (выбор гарантирует активный низ #CS).
  //=============================================================
  wire cs_sel = (state == S_WAIT) ? a15_in : sel15;
  // В фазе записи селектор чипа - от защёлкнутого CPLD_A[15] (§3.1 п.3):
  // ОЗУ выбран при CPLD_A[15]=1 (WE-окно), ПЗУ при CPLD_A[15]=0 (OE закрыт,
  // WE к ПЗУ не подключено) - примечание §3.1 выполняется автоматически.
  assign CSr_n = mem_close ? sel15  : cs_sel;     // #CSr ПЗУ (акт. 0, A15=0)
  assign CS_n  = mem_close ? ~sel15 : ~cs_sel;    // #CS ОЗУ (акт. 0, A15=1)
  assign OEr_n = mem_close ? 1'b1 : 1'b0;         // #OEr ПЗУ
  assign OE_n  = mem_close ? 1'b1 : 1'b0;         // #OE ОЗУ
  assign WE_n  = ~we_q;                           // /WE ОЗУ: только DMA-окно 160 нс
  assign CS1   = 1'b1;                            // CE2 ОЗУ

  //=============================================================
  // CPU-поддержка (§5 v3: сброс объединен с системным)
  //=============================================================
  assign RESET_IN = ~(RST | por_run); // активный 0: SW20 или POR
  assign READY = 1'b1;                // без wait-state

endmodule
