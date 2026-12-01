// tb_cpld8085.v — сравнительная симуляция РАБОЧЕГО дизайна test_cpld_8085_R.v
// и оптимизированных вариантов (o1: 7 состояний/3 триггера; o2: + 2-ступ.
// синхронизаторы). Исполнитель ЦП v4 (модель v3.1: фазовая привязка к CLK OUT,
// RQM внутри цикла записи, AKRQM в середине T3, шины ЦП в Z через t_HABF).
// Модели flash A29040B / SRAM UM61512AK-15, монитор /WE-окна, монитор
// индикатора/клавиатуры, монитор перекрытия шин (t_HABF).
`timescale 1ns/1ps

module tb;
    reg cpld_clk = 0;
    always #20 cpld_clk = ~cpld_clk;            // 25 МГц (LTC6905 /4)

    wire X1, X2;
    reg  clkout_r = 0;
    always @(posedge X1) clkout_r <= ~clkout_r;  // ЦП: CLK OUT = X1/2

    // ---- шины платы (одна медь: AD0-7 ЦП = A0-7 памяти = пины A CPLD) ----
    wire [7:0] busA, busD;
    reg   ALE = 0, WRn = 1, RDn = 1, IOM = 1;
    reg [7:0]  cpu_a_out  = 8'hFF;              // сильный драйв ЦП на AD
    reg [7:0]  cpu_a_weak = 8'h00;              // "заряд" шины после отпуска
    reg        cpu_drive  = 0;                  // 1 = сильный драйв
    reg [6:0]  ah8_14    = 7'b0000000;
    reg        A15       = 0;
    reg        S0r = 0, S1r = 0, RSTOUT = 0, INTAn = 1, HLDA = 0;
    wire       RX = 1'b1;                    // линия UART покоя (1); в сим не используется
    wire       SND;
    reg        SOD_cpu = 1'bz;
    wire col0, col1, col2, col3;
    wire [7:0] seg; wire [3:0] dig;
    reg  row0 = 0, row1 = 0, row2 = 0, row3 = 0, row4 = 0; // клавиши не нажаты

    // ---- конфигурация/GSR: ~1.5 мкс, затем RESET_CPU держит RESET_IN
    //      ещё 4 периода CLK OUT (1.28 мкс) и отпускает ЦП ----
    localparam T_CONF = 1500;
    reg  cpld_rst = 1'b1;
    initial begin #T_CONF; cpld_rst = 1'b0; end
    wire dut_reset;
    wire cpu_rst = !dut_reset;                  // RESET_IN активный 0 = сброс

    initial begin                               // поведенческая сим: без X
        dut.t0_q = 1'b0; dut.x1_q = 1'b0; dut.x2_q = 1'b0;
    end

    // РЕЗОЛЬВНУТЫЕ сети A15/AH: во время DMA их ведёт CPLD, в циклах - ЦП
    wire [6:0] ah_net;
    wire a15_net;
    assign (strong1, strong0) ah_net  = ah8_14;
    assign (strong1, strong0) a15_net = A15;

    wire csr_n, oer_n, cs_n, oe_n, we_n, cs1, hold_w;

    retro_pcld_top dut(
        .cpld_clk(cpld_clk), .cpld_rst(cpld_rst),
        .ALE(ALE), .WRn(WRn), .RDn(RDn), .IOM(IOM), .A15(a15_net),
        .A(busA), .D(busD),
        .CSr_n(csr_n), .OEr_n(oer_n), .CS_n(cs_n), .OE_n(oe_n), .WE_n(we_n),
        .CS1(cs1), .X1(X1), .READY(), .RESET_IN(dut_reset),
        .RST75(), .SID(RX), .TX(), .seg(seg), .dig(dig), .SND(SND),
        .X2(X2), .RSTOUT(RSTOUT), .SOD(SOD_cpu), .INTAn(INTAn),
        .HLDA(HLDA), .HOLD(hold_w), .CLKOUT(clkout_r), .S0(S0r), .S1(S1r),
        .AH8(ah_net[0]), .AH9(ah_net[1]), .AH10(ah_net[2]), .AH11(ah_net[3]),
        .AH12(ah_net[4]), .AH13(ah_net[5]), .AH14(ah_net[6]),
        .RX(RX), .col0(col0), .col1(col1), .col2(col2), .col3(col3),
        .row0(row0), .row1(row1), .row2(row2), .row3(row3), .row4(row4)
    );

    // ---- шина A: ЦП сильный (T1/T2-запись) + слабый заряд; CPLD свой tristate
    assign (strong1, strong0) busA = cpu_drive ? cpu_a_out : 8'hZZ;
`ifdef BUS_CHARGE
    reg [7:0] a_charge = 8'h00;
    wire a_strong = cpu_drive | dut.cpu_ad_oe;
    always @(busA or cpu_drive or dut.cpu_ad_oe)
        if (a_strong && (^busA !== 1'bx)) a_charge <= busA;
    assign (weak1, weak0) busA = a_strong ? 8'hZZ : a_charge;
`else
    assign (weak1, weak0) busA = cpu_drive ? 8'hZZ : cpu_a_weak;
`endif
    always @(busA)
        if (cpu_drive && dut.cpu_ad_oe)
            $display("[%0t] AD-КОНФЛИКТ: CPLD ведёт AD vs данные ЦП %h", $time, cpu_a_out);

    // ---- flash A29040B, банк 0 (A18:16 = PGND) ----
    reg [7:0] fmem [0:65535];
    wire fce = !csr_n, foe = !oer_n;
    wire [18:0] faddr = {3'b000, a15_net, ah_net, busA};
    reg  [7:0] fdata;
    always @(*) fdata = fmem[faddr[15:0]];
    assign #55 busD = (fce && foe) ? fdata : 8'hZZ;   // t_OE ~55 нс

    // ---- SRAM UM61512AK-15 (64Kx8), 55 нс; МОДЕЛЬ tWP: фиксация на подъёме /WE
    reg [7:0] smem [0:65535];
    wire sce = !cs_n, soe = !oe_n, swe = !we_n;
    wire [15:0] saddr = {a15_net, ah_net, busA};
    reg  [7:0] sdata;
    reg    win_bad = 1'b0;
    integer sram_win_err = 0;
    time we_fall_t = 0;
    always @(posedge swe) we_fall_t = $time;    // старт импульса (/WE упал)
    always @(*) sdata = smem[saddr];
    assign #55 busD = (sce && soe && !swe) ? sdata : 8'hZZ;
    wire d_strong = (fce && foe) | (sce && soe && !swe) | dut.in_mem_wr;
    reg [7:0] d_charge = 8'h00;
    always @(busD or fce or foe or sce or soe or swe or dut.in_mem_wr)
        if (d_strong && (^busD !== 1'bx)) d_charge <= busD;
    assign (weak1, weak0) busD = d_strong ? 8'hZZ : d_charge;
    always @(negedge swe)                       // ОЗУ фиксирует на ПОДЪЁМЕ /WE
        if (sce) begin
            if (^saddr === 1'bx) begin
                $display("[%0t] *** SRAM WRITE: АДРЕС=X (бой на A-шине ЦП vs CPLD!) data=%h", $time, busD);
            end else if ((`TWP_REQ > 0) && (($time - we_fall_t) < `TWP_REQ)) begin
                $display("[%0t] *** SRAM WRITE НЕ СОВЕРШЁН (tWP=%0t пс < %0d нс) addr=%05h data=%02h",
                         $time, $time - we_fall_t, `TWP_REQ, saddr, busD);
            end else begin
                smem[saddr] <= busD;
                $display("[%0t] SRAM WRITE addr=%05h data=%02h (/WE=%0t пс, окон с X-адресом: %0d)",
                         $time, saddr, busD, $time - we_fall_t, sram_win_err);
            end
        end

    // --- ЧЕСТНОСТЬ ОКНА /WE (окно = импульс, исправлено в v3) ---
    always @(negedge swe) win_bad <= 1'b0;
    always @(saddr or sce or swe)
        if (sce && swe && !win_bad && (^saddr === 1'bx)) begin
            win_bad   <= 1'b1;
            sram_win_err = sram_win_err + 1;
            $display("[%0t] *** ОЗУ: АДРЕС НЕСТАБИЛЕН (X) В ОКНЕ /WE", $time);
        end

    // ---- трасса DMA-состояний (state >= DMA_MIN) ----
`ifdef DMA_MIN
    always @(dut.state)
        if (dut.state >= `DMA_MIN)
            $display("[%0t] FSM: state=%0d HOLD=%b WE_n=%b OE_n=%b CS_n=%b",
                     $time, dut.state, dut.HOLD, dut.WE_n, dut.OE_n, dut.CS_n);
`endif

    // ---- индикатор/клавиатура: изменения регистров портов ----
    reg [7:0] last_seg = 8'hxx; reg [3:0] last_dig = 4'hx; reg [3:0] last_kb = 4'hx;
    always @(posedge cpld_clk) begin
        if (dut.u_display.reg_seg !== last_seg) begin
            last_seg = dut.u_display.reg_seg;
            $display("[%0t] ИНДИКАТОР: seg=%h dig=%h", $time, dut.u_display.reg_seg, dut.u_display.reg_dig);
        end
        if (dut.u_display.reg_dig !== last_dig) begin
            last_dig = dut.u_display.reg_dig;
            $display("[%0t] ИНДИКАТОР: seg=%h dig=%h", $time, dut.u_display.reg_seg, dut.u_display.reg_dig);
        end
        if (dut.reg_kbcol !== last_kb) begin
            last_kb = dut.reg_kbcol;
            $display("[%0t] КЛАВИАТУРА: kbcol=%b snd=%b", $time, dut.reg_kbcol, dut.SND);
        end
    end

    // ---- перекрытие шин ЦП vs CPLD при старте DMA (t_HABF) ----
    reg  ov_active = 1'b0;
    time ov_start  = 0;
    always @(dut.in_dma_bus or ah8_14 or A15)
        if (!ov_active && dut.in_dma_bus && (ah8_14 !== 7'hZZ || A15 !== 1'bz)) begin
            ov_active = 1'b1; ov_start = $time;
            $display("[%0t] ПЕРЕКРЫТИЕ ШИН: CPLD начал вести адрес при ЦП не в Z (t_HABF)", $time);
        end else if (ov_active && !(dut.in_dma_bus && (ah8_14 !== 7'hZZ || A15 !== 1'bz))) begin
            ov_active = 1'b0;
            $display("[%0t] ПЕРЕКРЫТИЕ ШИН: окончено, длительность %0t пс", $time, $time - ov_start);
        end

    // ---- трасса SOD ----
    always @(SOD_cpu)
        if (SOD_cpu !== 1'bz)
            $display("[%0t] SOD=%b (SOE=1)", $time, SOD_cpu);

`ifdef VCD
    initial begin
        $dumpfile(`VCDFILE);
        $dumpvars(0, tb);
    end
`endif

`include "/home/z/my-project/scripts/cpld8085/tb_exec_v4.vh"
endmodule
