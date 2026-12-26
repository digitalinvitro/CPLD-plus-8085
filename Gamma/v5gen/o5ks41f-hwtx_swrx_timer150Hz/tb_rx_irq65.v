`timescale 1ns / 1ps
// =====================================================================
// tb_rx_irq65 -- проверка RST65 = одновибратор по спаду RX, RST75 =
// baud_tick/32 (≈150 Гц) и аппаратного TX 4800 (idle=1) в полном
// retro_pcld_top. Такт 25 МГц, сброс GSR, UART RX 4800 8N1.
// =====================================================================
module BUFG (input wire I, output wire O); assign O = I; endmodule
module BUFGSR (input wire I, output wire O); assign O = I; endmodule

module tb_rx_irq65;

    reg cpld_clk = 1'b0;
    reg cpld_rst = 1'b1;
    reg ALE = 1'b0, WRn = 1'b1, RDn = 1'b1, IOM = 1'b0;
    reg RSTOUT = 1'b0, SOD = 1'b0, INTAn = 1'b1, HLDA = 1'b0;
    reg CLKOUT = 1'b0, S0 = 1'b0, S1 = 1'b0;
    reg RX = 1'b1;
    reg row0 = 1'b0, row1 = 1'b0, row2 = 1'b0, row3 = 1'b0, row4 = 1'b0;

    wire A15;
    wire [7:0] A, D;
    wire CSr_n, OEr_n, CS_n, OE_n, WE_n, CS1, X1, READY, RESET_IN;
    wire RST75, RST65, SID, TX, HOLD, SND;
    wire [7:0] seg;
    wire [3:0] dig;
    wire X2;
    wire AH8, AH9, AH10, AH11, AH12, AH13, AH14;
    wire col0, col1, col2, col3;

    always #20 cpld_clk = ~cpld_clk;   // 25 МГц

    retro_pcld_top dut (
        .cpld_clk(cpld_clk), .cpld_rst(cpld_rst),
        .ALE(ALE), .WRn(WRn), .RDn(RDn), .IOM(IOM),
        .A15(A15), .A(A), .D(D),
        .CSr_n(CSr_n), .OEr_n(OEr_n), .CS_n(CS_n), .OE_n(OE_n),
        .WE_n(WE_n), .CS1(CS1), .X1(X1), .READY(READY),
        .RESET_IN(RESET_IN), .RST75(RST75), .RST65(RST65), .SID(SID),
        .TX(TX), .seg(seg), .dig(dig), .SND(SND), .X2(X2),
        .RSTOUT(RSTOUT), .SOD(SOD), .INTAn(INTAn), .HLDA(HLDA),
        .HOLD(HOLD), .CLKOUT(CLKOUT), .S0(S0), .S1(S1),
        .AH8(AH8), .AH9(AH9), .AH10(AH10), .AH11(AH11),
        .AH12(AH12), .AH13(AH13), .AH14(AH14),
        .RX(RX), .col0(col0), .col1(col1), .col2(col2), .col3(col3),
        .row0(row0), .row1(row1), .row2(row2), .row3(row3), .row4(row4)
    );

    // ---- измерители импульсов RST65 ----
    integer pulse_total = 0;
    integer pulse_win = 0;
    integer errors = 0;
    integer sid_errors = 0;
    integer tx_errors = 0;
    integer rst75_edges = 0;
    time    rst75_last_rise = 0;
    time    rst75_period = 0;
    time    t_rise = 0, t_fall = 0;
    time    width = 0;
    time    width_min = 64'hFFFF_FFFF;
    time    width_max = 0;
    time    t_first = 0;
    time    gaps_min = 64'hFFFF_FFFF;

    always @(posedge RST65) begin
        t_rise = $time;
        pulse_total = pulse_total + 1;
        pulse_win = pulse_win + 1;
        if (t_first == 0) t_first = $time;
    end

    always @(negedge RST65) begin
        t_fall = $time;
        if (t_rise != 0) begin       // игнорируем X->0 при инициализации
            width = t_fall - t_rise;
            if (width < width_min) width_min = width;
            if (width > width_max) width_max = width;
            if (width < 6000) begin
                $display("ERROR: RST65 pulse too short: %0t", width);
                errors = errors + 1;
            end
            if (width > 7000) begin
                $display("ERROR: RST65 pulse too long: %0t", width);
                errors = errors + 1;
            end
        end
    end

    always @(posedge RST75) begin
        if (rst75_last_rise != 0)
            rst75_period = $time - rst75_last_rise;
        rst75_last_rise = $time;
        rst75_edges = rst75_edges + 1;
    end

    // SID обязан повторять RX с задержкой не более 1 нс (комбинаторно)
    always @(RX or SID) begin
        #1;
        if (SID !== RX) begin
            sid_errors = sid_errors + 1;
            $display("ERROR: SID=%b != RX=%b at %0t", SID, RX, $time);
        end
    end

    task expect_pulses;
        input integer expected;
        input [8*48-1:0] label;
        begin
            if (pulse_win !== expected) begin
                $display("ERROR [%0s]: expected %0d pulse(s), got %0d",
                         label, expected, pulse_win);
                errors = errors + 1;
            end else begin
                $display("PASS  [%0s]: %0d pulse(s)", label, pulse_win);
            end
        end
    endtask

    task drive_rx_low_for;
        input time dur;
        begin
            RX = 1'b0;
            #(dur);
        end
    endtask

    // отправка байта 4800 8N1 (бит 208333 нс), LSB первым
    task send_uart_byte;
        input [7:0] b;
        integer i;
        begin
            RX = 1'b0;                    // start
            #208333;
            for (i = 0; i < 8; i = i + 1) begin
                RX = b[i];
                #208333;
            end
            RX = 1'b1;                    // stop
            #208333;
        end
    endtask

    integer i;
    time    low_start;
    integer before;

    initial begin
        $timeformat(-9, 0, " ns", 10);
        $dumpfile("tb_rx_irq65.vcd");
        $dumpvars(0, tb_rx_irq65);

        // ---- сброс ----
        #200;
        cpld_rst = 1'b0;
        #5000; // 5 мкс после сброса, RX=1 idle
        if (RST65 !== 1'b0) begin
            $display("ERROR: RST65=%b after reset (expected 0)", RST65);
            errors = errors + 1;
        end
        expect_pulses(0, "idle after reset");

        // ---- 25 сдвигов фазы спада RX относительно tick_4 ----
        for (i = 0; i < 25; i = i + 1) begin
            RX = 1'b1;
            #20000;                  // 20 мкс idle (целое число тиков)
            #(i * 40);               // сдвиг фазы на 40 нс
            pulse_win = 0;
            low_start = $time;
            RX = 1'b0;
            #30000;                  // 30 мкс LOW ( >> 7 мкс импульса)
            if (RST65 !== 1'b0) begin
                $display("ERROR: RST65 still high 30us after edge (trial %0d)", i);
                errors = errors + 1;
            end
            if (pulse_win !== 1) begin
                $display("ERROR: trial %0d: %0d pulses on one falling edge", i, pulse_win);
                errors = errors + 1;
            end
        end
        $display("PASS  [25 phases]: pulse width min=%0t max=%0t",
                 width_min, width_max);

        // ---- длинный LOW 300 мкс (start bit + нулевые данные 4800 бод):
        //      строго один импульс, без повторов, пока линия низкая ----
        RX = 1'b1;
        #50000;
        pulse_win = 0;
        RX = 1'b0;
        #300000;
        if (RST65 !== 1'b0) begin
            $display("ERROR: RST65 high during long LOW");
            errors = errors + 1;
        end
        expect_pulses(1, "300us continuous LOW");

        // ---- возврат RX в HIGH: импульса быть не должно ----
        pulse_win = 0;
        RX = 1'b1;
        #100000;
        expect_pulses(0, "RX rising edge / idle HIGH");

        // ---- 0x00 @4800: старт-бит + 8 нулевых бит = 9 бит LOW (1.875 мс) ----
        RX = 1'b1;
        #50000;
        pulse_win = 0;
        RX = 1'b0;            // start
        #208333;
        for (i = 0; i < 8; i = i + 1) begin
            RX = 1'b0;        // data 0
            #208333;
        end
        RX = 1'b1;            // stop
        #208333;
        expect_pulses(1, "UART 0x00: 1 pulse for whole frame");

        // ---- 0xFF @4800: один спад (start), далее всё HIGH ----
        RX = 1'b1;
        #50000;
        pulse_win = 0;
        send_uart_byte(8'hFF);
        expect_pulses(1, "UART 0xFF: 1 pulse (start)");

        // ---- 0xA5 @4800: 4 спада (start + 3 перехода данных) ----
        RX = 1'b1;
        #50000;
        pulse_win = 0;
        send_uart_byte(8'hA5);
        expect_pulses(4, "UART 0xA5: 4 falling edges -> 4 pulses");

        // ---- 0x55 @4800: старт(спад)+d0(1)+d1(0 спад)+d2(1)+d3(0 спад)+... = 5 спадов ----
        RX = 1'b1;
        #50000;
        pulse_win = 0;
        send_uart_byte(8'h55);
        expect_pulses(5, "UART 0x55: 5 falling edges -> 5 pulses");

        // ---- пауза и проверка, что импульсов больше нет ----
        #50000;
        before = pulse_total;
        #200000;
        if (pulse_total !== before) begin
            $display("ERROR: spurious pulses while idle");
            errors = errors + 1;
        end

        // ---- RST75 = baud_tick/32 ≈150 Гц (период 6.66624 мс) ----
        if (rst75_edges < 2 || rst75_period != 6666240) begin
            $display("ERROR: RST75 period=%0d ns, edges=%0d (expected 6666240 ns, >=2)",
                     rst75_period, rst75_edges);
            errors = errors + 1;
        end else begin
            $display("PASS  [RST75]: period=%0d ns, edges=%0d",
                     rst75_period, rst75_edges);
        end

        // ---- TX: аппаратный UART 4800, в idle TX=1 (SOD не управляет TX) ----
        SOD = 1'b0;
        #1;
        if (TX !== 1'b1) begin
            $display("ERROR: TX=%b != 1 in idle (SOD=0)", TX);
            tx_errors = tx_errors + 1;
        end
        SOD = 1'b1;
        #1;
        if (TX !== 1'b1) begin
            $display("ERROR: TX=%b != 1 in idle (SOD=1)", TX);
            tx_errors = tx_errors + 1;
        end
        if (tx_errors == 0)
            $display("PASS  [TX]: hardware TX idle=1, independent of SOD");
        else
            errors = errors + tx_errors;

        if (sid_errors !== 0) begin
            $display("ERROR: SID != RX mismatches = %0d", sid_errors);
            errors = errors + sid_errors;
        end else begin
            $display("PASS  [SID]: SID follows RX");
        end

        if (errors == 0) begin
            $display("=== ALL TESTS PASSED (pulses=%0d, width %0t..%0t) ===",
                     pulse_total, width_min, width_max);
        end else begin
            $display("=== TESTS FAILED: %0d error(s) ===", errors);
        end
        $finish;
    end

endmodule
