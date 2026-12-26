`timescale 1ns / 1ps
// =====================================================================
// tb_uart_tx_4800.v - standalone test uart_tx_4800 + timer_rst75_div32
// 25 MHz clk, shared X1/4 tick_4 enable, 1302*4 = 5208 clk per bit
// (208.32 us), 8N1, ready only after the full 10-bit frame, baud_tick
// 4800 Hz free-run for RST75 divide-by-32 (≈150 Hz square wave).
// =====================================================================
module tb_uart_tx_4800;

    reg clk = 1'b0;
    reg rst = 1'b1;
    reg load = 1'b0;
    reg [7:0] din = 8'h00;
    wire tx, ready, baud_tick, rst75;
    wire tick_4;

    reg t0_q = 1'b0;
    reg x1_q = 1'b0;

    integer errors = 0;
    integer clk_count = 0;
    integer tick_last = 0;
    integer tick_count = 0;
    integer tick_interval = 0;
    reg     tick_seen = 1'b0;
    localparam integer RST75_HALF_NS = 16 * 5208 * 40; // 3,333,120 ns

    always #20 clk = ~clk; // 25 MHz, period 40 ns

    // Same divider as retro_pcld_top (X1 = 6.25 MHz)
    always @(posedge clk or posedge rst) begin
        if (rst) begin
            t0_q <= 1'b0;
            x1_q <= 1'b0;
        end else begin
            t0_q <= ~t0_q;
            if (t0_q)
                x1_q <= ~x1_q;
        end
    end
    assign tick_4 = t0_q & ~x1_q;

    uart_tx_4800 dut (
        .clk(clk), .rst(rst), .tick_4(tick_4), .load(load), .din(din),
        .tx(tx), .ready(ready), .baud_tick(baud_tick)
    );

    timer_rst75_div32 utim (
        .clk(clk), .rst(rst), .tick_slow(baud_tick), .rst75(rst75)
    );

    always @(posedge clk) begin
        if (!rst) begin
            clk_count = clk_count + 1;
            if (baud_tick) begin
                if (tick_seen)
                    tick_interval = clk_count - tick_last;
                tick_last = clk_count;
                tick_count = tick_count + 1;
                tick_seen = 1'b1;
            end
        end
    end

    task load_byte;
        input [7:0] b;
        begin
            @(negedge clk);
            din = b;
            load = 1'b1;
            @(negedge clk);
            load = 1'b0;
        end
    endtask

    task check_frame;
        input [7:0] b;
        integer k;
        reg exp;
        integer w;
        reg seen_ready;
        begin
            while (!ready) @(posedge clk);
            load_byte(b);
            if (ready !== 1'b0) begin
                $display("ERROR [%02X]: ready did not fall on load", b);
                errors = errors + 1;
            end

            // Sample mid-bit of 10 bits: start, data0..7, stop.
            // First bit can be 5205..5208 clocks; later bits 5208.
            for (k = 0; k < 10; k = k + 1) begin
                if (k == 0) repeat (2604) @(posedge clk);
                else        repeat (5208) @(posedge clk);
                #1;
                if (k == 0) exp = 1'b0;
                else if (k <= 8) exp = b[k-1];
                else exp = 1'b1;
                if (tx !== exp) begin
                    $display("ERROR [%02X]: bit %0d tx=%b exp=%b", b, k, tx, exp);
                    errors = errors + 1;
                end
                if (ready !== 1'b0) begin
                    $display("ERROR [%02X]: ready=1 early at bit %0d", b, k);
                    errors = errors + 1;
                end
                if (k == 9) begin
                    // At L+49476 in stop bit; no earlier ready allowed
                end
            end

            // Frame end must be in [52077..52080] clocks from load edge
            // (first bit 5205..5208 + nine 5208-clock bits).
            repeat (2600) @(posedge clk); #1; // L+52076
            if (ready !== 1'b0) begin
                $display("ERROR [%02X]: ready=1 before 52077 clocks", b);
                errors = errors + 1;
            end
            if (tx !== 1'b1) begin
                $display("ERROR [%02X]: TX not idle high at frame end", b);
                errors = errors + 1;
            end
            seen_ready = 1'b0;
            for (w = 0; w < 4; w = w + 1) begin
                @(posedge clk); #1;        // L+52077..L+52080
                if (ready === 1'b1) begin
                    seen_ready = 1'b1;
                    w = 4;
                end
            end
            if (!seen_ready) begin
                $display("ERROR [%02X]: ready not high within 52080 clocks", b);
                errors = errors + 1;
            end
        end
    endtask

    time t_tick1, t_tick2;
    time t_rst_rise, t_rst_fall, t_rst_next;
    integer i;

    initial begin
        $timeformat(-9, 0, " ns", 10);
        #200 rst = 1'b0;
        #200;
        if (tx !== 1'b1 || ready !== 1'b1) begin
            $display("ERROR: reset idle tx=%b ready=%b", tx, ready);
            errors = errors + 1;
        end
        if (rst75 !== 1'b0) begin
            $display("ERROR: RST75=%b after reset (expected 0)", rst75);
            errors = errors + 1;
        end

        // Free-run baud_tick period = 5208 clocks (sampled at posedge clk)
        wait (tick_count >= 3);
        if (tick_interval != 5208) begin
            $display("ERROR: free-run baud_tick interval %0d clocks (expected 5208)",
                     tick_interval);
            errors = errors + 1;
        end

        check_frame(8'h00);
        check_frame(8'hFF);
        check_frame(8'h55);
        check_frame(8'hA5);
        check_frame(8'h0F);
        check_frame(8'h80);

        // Loads while busy are ignored; current byte still ends cleanly
        @(negedge clk);
        din = 8'hC3; load = 1'b1;
        @(negedge clk); load = 1'b0;
        repeat (100) @(posedge clk);
        @(negedge clk);
        din = 8'h3C; load = 1'b1; // busy -> ignored
        @(negedge clk); load = 1'b0;
        while (!ready) @(posedge clk);
        repeat (10) @(posedge clk);
        if (tx !== 1'b1) begin
            $display("ERROR: TX not idle after busy-load ignored");
            errors = errors + 1;
        end

        // RST75 = baud_tick / 32 ≈ 150 Hz square wave:
        // high for 16 baud_tick, low for 16 baud_tick.
        @(posedge rst75);
        t_rst_rise = $time;
        @(negedge rst75);
        t_rst_fall = $time;
        @(posedge rst75);
        t_rst_next = $time;
        if ((t_rst_fall - t_rst_rise) != RST75_HALF_NS) begin
            $display("ERROR: RST75 high width %0d ns (expected %0d ns)",
                     t_rst_fall - t_rst_rise, RST75_HALF_NS);
            errors = errors + 1;
        end
        if ((t_rst_next - t_rst_rise) != 2 * RST75_HALF_NS) begin
            $display("ERROR: RST75 period %0d ns (expected %0d ns)",
                     t_rst_next - t_rst_rise, 2 * RST75_HALF_NS);
            errors = errors + 1;
        end

        if (errors == 0)
            $display("=== ALL TESTS PASSED (uart_tx_4800 + timer_rst75_div32) ===");
        else
            $display("=== TESTS FAILED: %0d error(s) ===", errors);
        $finish;
    end

endmodule
