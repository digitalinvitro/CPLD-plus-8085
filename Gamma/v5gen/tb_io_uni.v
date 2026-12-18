// =====================================================================
// tb_io_uni.v — УНИВЕРСАЛЬНЫЙ стенд цикла записи в порт (OUT) для
// ЛЮБОЙ версии арбитра cpld_plus_8085 (o5e..o5ks). Метод tb_io_stress_o5k,
// расширенный инструментарием времянок:
//   * фазовый свип PHASE 0..35 (сдвиг X1/CLK_OUT отн. cpld_clk);
//   * ДШ-геометрия OUT-цикла: WR#↓ = ALE↓+t_LC, данные = WR#↓+t_WDL
//     (плюсарг WDL, по умолчанию 70 — worst-case), WR# низко 440 нс,
//     данные до WR#↑+t_WD=100 (ДШ MIN), потом шина В Z (no keeper);
//   * ритм: GAP между OUT-циклами (плюсарг: 640 = poll-ритм test_UART,
//     0 = бэктубэк-стресс);
//   * СНИМАЕТ: t строба порта port_wr_stb↑ относительно WR#↓; число
//     стробов на цикл; t захвата cpld_d_r арбитром и валидность
//     захваченного (X/не-X, совпадение с данными);
//   * ЛОВИТ НЕСТАБИЛЬНОСТЬ AD: din порта (сырая шина) при load и
//     cpld_d_r арбитра в плавающей зоне => FLOAT/CORRUPT-события;
//   * модель порта: uart_tx_1m (load=port_wr_stb, din=AD).
// =====================================================================
`timescale 1ns / 1ps

module tb_io_uni;

    // ---- ДШ-тайминги (единая сетка для всех версий) ----
    localparam real T_CPLD_HALF = 20.0;
    localparam real T_CLK       = 320.0;
    localparam real t_X1C       = 15.0;
    localparam real t_LL   = T_CLK/2 - 20.0;   // 140 ALE↑..ALE↓ +фронты
    localparam real t_AL   = 115.0;
    localparam real t_LCK  = T_CLK/2 - 60.0;
    localparam real t_LA   = T_CLK/2 - 60.0;   // 100
    localparam real t_LC   = T_CLK/2 - 30.0;   // 130 ALE↓ -> WR#↓
    localparam real t_CC   = 400.0;
    localparam real t_WD_0 = T_CLK/2 - 60.0;   // 100 (ДШ MIN)
    localparam real t_CA   = 120.0;
    localparam real tr = 30.0, tf = 30.0;

    // ---- тактирование + фазовый сдвиг ----
    reg cpld_clk = 1'b0;
    reg [1:0] x1_div = 2'b00;
    reg X1 = 1'b0;
    reg CLK_OUT = 1'b0;
    reg reset_in = 1'b1;
    always #T_CPLD_HALF cpld_clk = ~cpld_clk;
    real ph0 = 0.0;
    real wdl = 70.0;    // данные после WR#↓ (ДШ 40..70, worst 70)
    real gap = 640.0;  // пауза между OUT-циклами
    real wd  = 100.0; // фактический t_WD чипа (ДШ MIN=100; стресс: меньше)
    integer dinreg = 0; // 0: din порта = сырая AD (как в железе); 1: din = cpld_d
    initial begin
        if ($value$plusargs("PHASE=%f", ph0)) ;
        if ($value$plusargs("WDL=%f", wdl)) ;
        if ($value$plusargs("GAP=%f", gap)) ;
        if ($value$plusargs("WD=%f", wd)) ;
        if ($value$plusargs("DINREG=%d", dinreg)) ;
    end
    always @(posedge cpld_clk) begin
        x1_div <= x1_div + 2'b01;
        X1     <= #(5.0 + ph0) x1_div[1];
    end
    always @(negedge X1) CLK_OUT <= #t_X1C ~CLK_OUT;

    // ---- шины ЦП: сильный драйв, NO keeper после отпускания ----
    reg ALE = 1'b0, RDn = 1'b1, WRn = 1'b1, IOM = 1'b0, HLDA = 1'b0;
    reg [7:0] cpu_ad_reg = 8'h00, cpu_ah_reg = 8'h00;
    reg cpu_ad_oe = 1'b0, cpu_ah_oe = 1'b0;
    wire [7:0] AD, AH;
    wire A15x = AH[7];
    assign AD = cpu_ad_oe ? cpu_ad_reg : 8'hZZ;
    assign AH = cpu_ah_oe ? cpu_ah_reg : 8'hZZ;

    // ---- DUT ----
    wire HOLD, CSr_n, OEr_n, CS_n, OE_n, WE_n, port_wr_stb;
    wire [7:0] Dm, cpld_d;
    wire [15:0] cpld_a;
    wire [2:0] state_o;
    wire arb_ad_oe, in_mem_wr;
    wire [7:0] io_rd_data = 8'hFF;

    cpld_plus_8085 u_dut (
        .clk(cpld_clk), .rst(reset_in), .CLKOUT(CLK_OUT),
        .ALE(ALE), .RDn(RDn), .WRn(WRn), .IOM(IOM), .HLDA(HLDA),
        .A(AD), .AH(AH), .A15x(A15x), .Dm(Dm),
        .io_rd_data(io_rd_data),
        .CSr_n(CSr_n), .OEr_n(OEr_n), .CS_n(CS_n), .OE_n(OE_n), .WE_n(WE_n),
        .HOLD(HOLD), .port_wr_stb(port_wr_stb),
        .cpld_a(cpld_a), .cpld_d(cpld_d), .state_o(state_o),
        .cpu_ad_oe(arb_ad_oe), .in_mem_wr(in_mem_wr)
    );

    // ---- модель порта: uart_tx_1m (load = port_wr_stb, din = AD) ----
    wire tx_wire, ready_w;
    wire [7:0] din_sel = dinreg ? cpld_d : AD;
    uart_tx_1m u_tx (
        .clk(cpld_clk), .rst(reset_in),
        .load(port_wr_stb), .din(din_sel),
        .tx(tx_wire), .ready(ready_w)
    );

    // ---- СЧЁТЧИКИ/МЕТРИКИ ----
    reg [7:0] exp_data = 8'h00;
    integer ok_load=0, err_load=0, float_load=0;   // din порта при load
    integer n_stb=0;                                 // всего стробов
    real t_wr_fall=-1.0, t_stb_first=-1.0, t_stb_last=-1.0;
    // захват арбитра: последний момент записи cpld_d_r до WR#↑+40
    integer arb_cap_ok=0, arb_cap_x=0, arb_cap_wrong=0;
    real    t_arb_cap_first=-1.0;
    reg [7:0] arb_last_val;
    real    t_arb_last=-1.0;

    // стробы порта: время от WR#↓
    always @(posedge port_wr_stb) begin
        if (port_wr_stb === 1'b1) begin
            n_stb = n_stb + 1;
            if (t_stb_first < 0) t_stb_first = $realtime;
            t_stb_last = $realtime;
        end
    end
    // din при load — валидность шины в момент строба
    always @(posedge port_wr_stb) begin
        if (port_wr_stb === 1'b1) begin
            if (^AD === 1'bx || ^AD === 1'bz) begin
                float_load = float_load + 1;
                $display("[%0t ns] FLOAT-LOAD din=%h (exp %02h) WDL=%0.0f GAP=%0.0f PH=%0.1f",
                         $realtime, din_sel, exp_data, wdl, gap, ph0);
            end else if (din_sel !== exp_data) begin
                err_load = err_load + 1;
                $display("[%0t ns] CORRUPT-LOAD din=%02h (exp %02h) PH=%0.1f",
                         $realtime, din_sel, exp_data, ph0);
            end else ok_load = ok_load + 1;
        end
    end
    // захват арбитра (cpld_d_r): отслеживаем изменение cpld_d
    always @(cpld_d) begin
        if ($realtime < t_wr_fall + 600.0 && t_wr_fall > 0) begin
            t_arb_last = $realtime;
            arb_last_val = cpld_d;
            if (t_arb_cap_first < 0) t_arb_cap_first = $realtime;
            if (^cpld_d === 1'bx || ^cpld_d === 1'bz) arb_cap_x = arb_cap_x + 1;
            else if (cpld_d !== exp_data && cpld_d !== 8'h00) arb_cap_wrong = arb_cap_wrong + 1;
        end
    end
    // конфликт драйверов
    integer n_cont = 0;
    always @(cpu_ad_oe or arb_ad_oe) begin
        if (cpu_ad_oe && arb_ad_oe) begin
            n_cont = n_cont + 1;
            $display("[%0t ns] CONTENTION PH=%0.1f", $realtime, ph0);
        end
    end

    // ---- IO-цикл OUT (ДШ-геометрия, единая для всех версий) ----
    task cpu_io_write(input [7:0] port, input [7:0] data);
        begin
            exp_data = data;
            IOM <= 1'b1;
            RDn <= 1'b1;
            WRn <= 1'b1;
            @(negedge CLK_OUT);   // спад T1
            fork
                begin   // стробы: ALE, WR#↓, WR#↑, хвост данных
                    #(T_CLK - ((tr + t_LL + tf) + t_LCK));
                    ALE <= 1'b1;
                    #(t_LL + tf);
                    ALE <= 1'b0;
                    #t_LC;
                    WRn <= 1'b0;   // WR#↓ = ALE↓+130
                    if (t_wr_fall < 0) t_wr_fall = $realtime;
                    #(440.0);        // WR# низко 440 (t_CC>=400 ok)
                    WRn <= 1'b1;    // WR#↑
                    #wd;            // данные ↓ через фактический t_WD
                    cpu_ad_reg <= 8'hxx;
                    #(t_CA - wd);
                    cpu_ah_reg <= 8'hxx;
                    #1.0;
                    cpu_ad_oe <= 1'b0;   // Z — плавающая (плата без keeper)
                    cpu_ah_oe <= 1'b0;
                    IOM <= 1'b0;
                end
                begin   // шины: порт (T1) -> данные (WR#↓+WDL)
                    #(T_CLK - ((t_LL + tf) + t_LCK));
                    #tr;
                    cpu_ah_reg <= 8'hxx; cpu_ah_oe <= 1'b1;
                    cpu_ad_reg <= 8'hxx; cpu_ad_oe <= 1'b1;
                    #(t_LL - t_AL);
                    cpu_ah_reg <= {1'b0, port};
                    cpu_ad_reg <= port;
                    #(t_AL + tf + t_LA - (t_LL - t_AL));  // до ALE↓+t_LA
                    cpu_ad_reg <= 8'hxx;   // снятие адреса
                    #(t_LC + wdl - t_LA);  // данные = WR#↓+wdl
                    cpu_ad_reg <= data;
                end
            join
        end
    endtask

    // ---- сценарий: 8 OUT-байтов (тяжёлые d7 и лёгкие) ----
    integer i;
    initial begin
        $dumpfile("tb_io_uni.vcd");
        $dumpvars(0, tb_io_uni);
        reset_in = 1'b1;
        repeat (10) @(posedge cpld_clk);
        reset_in = 1'b0;
        repeat (4) @(posedge CLK_OUT);

        for (i = 0; i < 8; i = i + 1) begin
            case (i)
                0: cpu_io_write(8'h08, 8'h80);
                1: cpu_io_write(8'h08, 8'hC4);
                2: cpu_io_write(8'h08, 8'h55);
                3: cpu_io_write(8'h08, 8'hAA);
                4: cpu_io_write(8'h08, 8'h0F);
                5: cpu_io_write(8'h08, 8'hF0);
                6: cpu_io_write(8'h08, 8'h33);
                7: cpu_io_write(8'h08, 8'hCC);
            endcase
            #(gap);
        end

        repeat (5) @(posedge CLK_OUT);
        $display("IO-RESULT ok=%0d corrupt=%0d floating=%0d stb=%0d stb1st+WR=%0.0f stbLast+WR=%0.0f arbCap+WR=%0.0f arbX=%0d arbWrong=%0d cont=%0d WDL=%0.0f GAP=%0.0f PH=%0.1f dinreg=%0d",
                 ok_load, err_load, float_load, n_stb,
                 t_stb_first - t_wr_fall, t_stb_last - t_wr_fall,
                 t_arb_cap_first - t_wr_fall, arb_cap_x, arb_cap_wrong, n_cont,
                 wdl, gap, ph0, dinreg);
        $finish;
    end
endmodule
