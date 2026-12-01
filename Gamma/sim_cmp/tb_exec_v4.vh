// tb_exec.vh — исполнитель 8085 (ISA теста v1.2) + шинные задачи.
// Включается ВНУТРИ module tb (видит его сигналы).

`ifndef STOP
`define STOP 600000
`endif
`ifndef MEMFILE
`define MEMFILE "scripts/flash_bank0.memh"
`endif
// ---- модель тайминга ВМ85А (все значения - нс; T-такт = 320 нс, 3,125 МГц) ----
// Значения по умолчанию = прежняя ИДЕАЛИЗИРОВАННАЯ модель (ALE весь T1,
// WR# низко 2 такта, данные одновременно с WR#, следующий T1 через такт).
// Реальный ВМ85А по ДШ (cpldclk/params "ВМ85А-ДШ"): -DCPU_ALE_W=160 (ALE -
// полтакта), -DCPU_WR_W=480 (WR# от начала T2 до середины T3), -DCPU_RD_W=480,
// -DCPU_WD_DLY=60 (данные валидны не позднее WR_W - tSU(WR-D)=420 нс),
// -DCPU_WD_HOLD=100 (tH(WR-D) <= 100), -DCPU_RD_TAIL=160 -DCPU_WR_TAIL=160.
`ifndef CPU_ALE_W
 `define CPU_ALE_W 320
`endif
`ifndef CPU_WR_W
 `define CPU_WR_W 640
`endif
`ifndef CPU_RD_W
 `define CPU_RD_W 620
`endif
`ifndef CPU_WD_DLY
 `define CPU_WD_DLY 0
`endif
`ifndef CPU_WD_HOLD
 `define CPU_WD_HOLD 60
`endif
`ifndef CPU_WR_TAIL
 `define CPU_WR_TAIL 320
`endif
`ifndef CPU_RD_TAIL
 `define CPU_RD_TAIL 20
`endif
`ifndef CPU_HABF
 `define CPU_HABF 210
`endif
integer n_instr = 0, n_unmodeled = 0;
reg [15:0] pc, sp;
reg [7:0]  ra, rb, rc, rd_, re_, rh, rl;
reg        cy = 0, iff = 0;
reg        sod_bit = 0, sde = 0;                // SIM: SOD/SDE
reg        m75 = 0, m65 = 0, m55 = 0, mse = 0;
reg        force_io = 0;                        // IN/OUT: следующий цикл - I/O
reg [7:0]  op, tmp;
reg [15:0] tmp16;
integer    k;

// ---- HOLD/HLDA (30.11, по ДШ ВМ85А): RQM=HOLD (pin 39), AKRQM=HLDA (pin 38).
// AKRQM=1 <=> AD0-7, A8-15, RD, WR, EI0 в третьем состоянии; возврат шины
// возможен только после RQM↓. ЦП проверяет запрос на границе машинных
// циклов; AKRQM ставится через ~1 такт C (160 нс) после выборки RQM.
`ifdef CPU_HONOR_HOLD
task wait_bus_free;
    begin
        if (dut.HOLD === 1'b1) begin
            #(160);                             // завершение текущего цикла, выборка RQM
            HLDA = 1;                           // шины ЦП в Z
            ah8_14 = 7'hZZ;                     // A8-15 в Z (ДШ, прим. к RQM)
            A15    = 1'bz;                      // A15 в Z
            IOM    = 1'bz;                      // EI0 в Z
            cpu_a_weak = 8'h00;
            if (n_instr < 25) $display("[%0t] ЦП: HOLD принят -> HLDA=1, шины в Z (DMA CPLD)", $time);
            while (dut.HOLD === 1'b1) #40;
            #40;
            HLDA = 0;                           // шина возвращена ЦП (ah8_14 задаст цикл)
            if (n_instr < 25) $display("[%0t] ЦП: HOLD снят -> HLDA=0, шина возвращена", $time);
        end
    end
endtask
`endif

// ---- машинный цикл чтения (T1+T2+T3, 3x320 нс) ----
task mc_read(input [15:0] addr, output [7:0] data);
    begin
`ifdef CPU_HONOR_HOLD
        wait_bus_free;
`endif
        @(negedge clkout_r);                       // v3: привязка T1 к границе такта (спад CLK OUT)
        IOM = force_io;                            // I/O - только из IN (force_io)
        if (force_io) begin
            A15 = 1'b0; ah8_14 = 7'b0000000;      // порт: A8-15 нули
        end else begin
            A15 = addr[15]; ah8_14 = addr[14:8];
        end
        // T1: ALE=1 (CPU_ALE_W), AD=адрес сильно весь T1 (ДШ: адрес на AD0-7
        // держится в течение T1)
        cpu_a_out = addr[7:0]; cpu_drive = 1; ALE = 1; RDn = 1; WRn = 1;
        #`CPU_ALE_W;
        ALE = 0;
        #(320 - `CPU_ALE_W);
        // T2: RD низко с начала T2, ЦП отпускает AD (заряд)
        cpu_drive = 0; cpu_a_weak = addr[7:0]; RDn = 0;
        #(`CPU_RD_W > 20 ? `CPU_RD_W - 20 : 0);
        // T3: ЦП сэмплирует AD на подъёме RDn
        #20;
        data = busA;                              // байт, который увидит ЦП
        RDn = 1; #`CPU_RD_TAIL;
        if (n_instr < 25)
            $display("[%0t] READ %h -> byte=%h (bus_reg=%h state=%0d busD=%h busA=%h)",
                     $time, addr, data, dut.cpld_d, dut.state, busD, busA);
    end
endtask

// ---- машинный цикл записи ----
task mc_write(input [15:0] addr, input [7:0] data);
    begin
`ifdef CPU_HONOR_HOLD
        wait_bus_free;
`endif
        IOM = force_io;
        if (force_io) begin
            A15 = 1'b0; ah8_14 = 7'b0000000;
        end else begin
            A15 = addr[15]; ah8_14 = addr[14:8];
        end
        @(negedge clkout_r);                       // v3: привязка T1 к границе такта
        IOM = force_io;
        if (force_io) begin
            A15 = 1'b0; ah8_14 = 7'b0000000;
        end else begin
            A15 = addr[15]; ah8_14 = addr[14:8];
        end
        // T1: ALE=1, AD=адрес (сильно) весь T1
        cpu_a_out = addr[7:0]; cpu_drive = 1; ALE = 1; RDn = 1; WRn = 1;
        #`CPU_ALE_W;
        ALE = 0;
        #(320 - `CPU_ALE_W);
        // T2: WR низко с начала T2; данные появляются через CPU_WD_DLY после
        // WR# (ДШ Intel: t_WDL <= 40 нс; берем 40 = худший случай).
        WRn = 0;
        if (`CPU_WD_DLY > 0) begin
            cpu_drive = 0; cpu_a_weak = addr[7:0];
            #`CPU_WD_DLY;
        end
`ifdef CPU_HOLD_V3
        // v3: ЦП сэмплирует RQM по CLK OUT (t_HDS>=170 нс до спада); AKRQM в
        // середине T3 (спека v3.0 §3.1 п.5); шины ЦП в Z через t_HABF после
        // AKRQM (ДШ Intel: t_HABF max 210 нс -> хвост ~50 нс в след. такте).
        fork : hld_v3
            begin                                  // ветка таймингов цикла (как в v2)
                cpu_a_out = data; cpu_drive = 1;
                #(`CPU_WR_W - `CPU_WD_DLY);        // WR низко до середины T3
                WRn = 1;
                #`CPU_WD_HOLD;                     // tH(WR-D) <= 100 нс
                cpu_drive = 0; cpu_a_weak = data;
                #(`CPU_WR_TAIL - `CPU_WD_HOLD);    // до следующего T1
            end
            begin : rqm_v3                         // ветка RQM/AKRQM (v3, внутри цикла)
                integer hz;
                hz = 0;
                while (dut.HOLD !== 1'b1 && hz < 17) begin #40; hz = hz + 1; end
                if (dut.HOLD === 1'b1) begin
`ifdef CPU_HLDA_AT
                    // AKRQM по CPU_HLDA_AT нс после WR# (стресс: поздняя HLDA)
                    if ((`CPU_HLDA_AT - `CPU_WD_DLY) - hz*40 > 0)
                        #((`CPU_HLDA_AT - `CPU_WD_DLY) - hz*40);
`else
                    // AKRQM в середине T3 (спека v3): от WR# = CPU_WR_W
                    if ((`CPU_WR_W - `CPU_WD_DLY) - hz*40 > 0)
                        #((`CPU_WR_W - `CPU_WD_DLY) - hz*40);
`endif
                    HLDA = 1;
                    if (n_instr < 25)
                        $display("[%0t] ЦП: RQM -> AKRQM=1 (середина T3), шины в Z через t_HABF=%0d нс", $time, `CPU_HABF);
                    #`CPU_HABF;                    // ДШ: t_HABF max 210 нс от HLDA
                    ah8_14 = 7'hZZ; A15 = 1'bz; IOM = 1'bz;  // шины ЦП в Z
                end
            end
        join
`else
        cpu_a_out = data; cpu_drive = 1;
        #(`CPU_WR_W - `CPU_WD_DLY);                // WR низко до середины T3
        WRn = 1;
        // Удержание данных после подъёма WR: tH(WR-D) <= 100 нс (ДШ, "не более")
        #`CPU_WD_HOLD;
        cpu_drive = 0; cpu_a_weak = data;
        #(`CPU_WR_TAIL - `CPU_WD_HOLD);            // до следующего T1
`endif
    end
endtask

task bus_wait_reset;                            // в сбросе ЦП шину не ведёт
    integer guard;
    begin
        cpu_drive = 0; ALE = 0; RDn = 1; WRn = 1;
        guard = 0;
        while (cpu_rst !== 1'b0 && guard < 20000) begin   // 20000 x 50 нс = 1 мс ожидания
            #50; guard = guard + 1;
        end
        if (cpu_rst !== 1'b0) begin
            $display("=== ВЕРДИКТ v2: сброс ЦП (pin 36) НЕ СНЯЛСЯ за %0t - ЦП не исполняет НИЧЕГО (bench воспроизведён) ===", $time);
            $display("=== инструкций=%0d, UNMODELED=%0d ===", n_instr, n_unmodeled);
            $finish;
        end
    end
endtask

task do_sim;                                    // SIM (30h)
    begin
        mse = ra[3];
        if (mse) begin m75 = ra[2]; m65 = ra[1]; m55 = ra[0]; end
        sod_bit = ra[4]; sde = ra[5];
        SOD_cpu = sde ? sod_bit : 1'bz;         // выход SOD на плату
    end
endtask

task push16(input [15:0] v);
    begin sp = sp - 1; mc_write(sp, v[15:8]);
          sp = sp - 1; mc_write(sp, v[7:0]); end
endtask
task pop16(output [15:0] v);
    begin mc_read({sp[15:8], sp[7:0]}, v[7:0]); sp = sp + 1;
          mc_read({sp[15:8], sp[7:0]}, v[15:8]); sp = sp + 1; end
endtask

// ---- один шаг исполнителя ----
task cpu_step;
    begin
        if (cpu_rst !== 1'b0) begin bus_wait_reset; end
        mc_read(pc, op); pc = pc + 1; n_instr = n_instr + 1;
        case (op)
            8'hF3: iff = 0;                                  // DI
            8'hFB: iff = 1;                                  // EI
            8'h30: do_sim;                                   // SIM
            8'h20: ;                                         // RIM
            8'h00: ;                                         // NOP
            8'h76: begin $display("[%0t] HLT - стоп", $time); #4000; end
            // MVI r,imm
            8'h06: begin mc_read(pc, rb); pc = pc + 1; end
            8'h0E: begin mc_read(pc, rc); pc = pc + 1; end
            8'h16: begin mc_read(pc, rd_); pc = pc + 1; end
            8'h1E: begin mc_read(pc, re_); pc = pc + 1; end
            8'h26: begin mc_read(pc, rh); pc = pc + 1; end
            8'h2E: begin mc_read(pc, rl); pc = pc + 1; end
            8'h3E: begin mc_read(pc, ra); pc = pc + 1; end
            // LXI rp,imm16
            8'h01: begin mc_read(pc, rc); pc = pc + 1; mc_read(pc, rb); pc = pc + 1; end
            8'h11: begin mc_read(pc, re_); pc = pc + 1; mc_read(pc, rd_); pc = pc + 1; end
            8'h21: begin mc_read(pc, rl); pc = pc + 1; mc_read(pc, rh); pc = pc + 1; end
            8'h31: begin mc_read(pc, tmp); pc = pc + 1; mc_read(pc, tmp16[15:8]); pc = pc + 1; sp = {tmp16[15:8], tmp}; end
            // MOV
            8'h7F: ; 8'h78: ra = rb; 8'h79: ra = rc; 8'h7A: ra = rd_;
            8'h7B: ra = re_; 8'h7C: ra = rh; 8'h7D: ra = rl;
            8'h47: rb = ra; 8'h4F: rc = ra; 8'h57: rd_ = ra; 8'h5F: re_ = ra;
            8'h67: rh = ra; 8'h6F: rl = ra;
            8'h46: begin mc_read({rh, rl}, rb); end
            8'h4E: begin mc_read({rh, rl}, rc); end
            8'h7E: begin mc_read({rh, rl}, ra); end
            // LDAX/STAX не нужны тесту; LDA/STA
            8'h3A: begin mc_read(pc, tmp); pc = pc + 1; mc_read(pc, tmp16[15:8]); pc = pc + 1;
                         mc_read({tmp16[15:8], tmp}, ra); end
            8'h32: begin mc_read(pc, tmp); pc = pc + 1; mc_read(pc, tmp16[15:8]); pc = pc + 1;
                         mc_write({tmp16[15:8], tmp}, ra); end
            // IN/OUT (порты кодируем addr=FF00h|port)
            8'hDB: begin mc_read(pc, tmp); pc = pc + 1; force_io = 1; mc_read({8'h00, tmp}, ra); force_io = 0; end
            8'hD3: begin mc_read(pc, tmp); pc = pc + 1; force_io = 1; mc_write({8'h00, tmp}, ra); force_io = 0; end
            // JMP/CALL/RET/условные
            8'hC3: begin mc_read(pc, tmp); pc = pc + 1; mc_read(pc, tmp16[15:8]); pc = pc + 1; pc = {tmp16[15:8], tmp}; end
            8'hCD: begin mc_read(pc, tmp); pc = pc + 1; mc_read(pc, tmp16[15:8]); pc = pc + 1;
                         push16(pc); pc = {tmp16[15:8], tmp}; end
            8'hC9: pop16(pc);
            8'hC2: begin mc_read(pc, tmp); pc = pc + 1; mc_read(pc, tmp16[15:8]); pc = pc + 1;
                         if (!zero_flag) pc = {tmp16[15:8], tmp}; end
            8'hCA: begin mc_read(pc, tmp); pc = pc + 1; mc_read(pc, tmp16[15:8]); pc = pc + 1;
                         if (zero_flag) pc = {tmp16[15:8], tmp}; end
            8'hD2: begin mc_read(pc, tmp); pc = pc + 1; mc_read(pc, tmp16[15:8]); pc = pc + 1;
                         if (!cy) pc = {tmp16[15:8], tmp}; end
            8'hC0: begin if (!zero_flag) pop16(pc); end
            8'hC8: begin if (zero_flag) pop16(pc); end
            // PUSH/POP
            8'hC5: push16({rb, rc}); 8'hD5: push16({rd_, re_}); 8'hE5: push16({rh, rl});
            8'hF5: push16({ra, {1'b1,1'b0,1'b0,cy,1'b0,zero_flag,1'b0,1'b1}});
            8'hC1: pop16({rb, rc}); 8'hD1: pop16({rd_, re_}); 8'hE1: pop16({rh, rl});
            8'hF1: begin pop16(tmp16); ra = tmp16[15:8]; end
            // ALU/прочее теста
            8'h87: begin {cy, ra} = ra + ra; zero_flag = (ra == 0); end
            8'hB7: zero_flag = (ra == 0);
            8'hAF: begin ra = 8'h00; zero_flag = 1; cy = 0; end  // XRA A
            8'h2F: ra = ~ra;                                     // CMA
            8'hB8: begin cy = (ra < rb); zero_flag = (ra == rb); end // CMP B
            8'hB9: begin cy = (ra < rc); zero_flag = (ra == rc); end // CMP C
            8'hBA: begin cy = (ra < rd_); zero_flag = (ra == rd_); end // CMP D
            8'hBB: begin cy = (ra < re_); zero_flag = (ra == re_); end // CMP E
            8'hBC: begin cy = (ra < rh); zero_flag = (ra == rh); end // CMP H
            8'hBD: begin cy = (ra < rl); zero_flag = (ra == rl); end // CMP L
            8'hFE: begin mc_read(pc, tmp); pc = pc + 1;         // CPI imm
                         cy = (ra < tmp); zero_flag = (ra == tmp); end
            8'h36: begin mc_read(pc, tmp); pc = pc + 1;         // MVI M,imm
                         mc_write({rh, rl}, tmp); end
            8'h77: mc_write({rh, rl}, ra);                       // MOV M,A
            8'h3C: begin ra = ra + 8'h01; zero_flag = (ra == 0); end // INR A
            8'h29: begin {rh, rl} = {rh, rl} + {rh, rl}; end     // DAD H
            8'hB3: ra = ra | re_; 8'hA8: ra = ra ^ rb; 8'hA0: ra = ra & rb;
            8'hE6: begin mc_read(pc, tmp); pc = pc + 1; ra = ra & tmp; zero_flag = (ra == 0); end
            8'hF6: begin mc_read(pc, tmp); pc = pc + 1; ra = ra | tmp; zero_flag = (ra == 0); end
            8'h07: begin cy = ra[7]; ra = {ra[6:0], ra[7]}; end  // RLC
            8'h0F: begin cy = ra[0]; ra = {ra[0], ra[7:1]}; end  // RRC
            8'h03: begin {rb, rc} = {rb, rc} + 1; end
            8'h13: begin {rd_, re_} = {rd_, re_} + 1; end
            8'h0B: begin {rb, rc} = {rb, rc} - 1; end
            8'h1B: begin {rd_, re_} = {rd_, re_} - 1; end
            8'h2B: begin {rh, rl} = {rh, rl} - 1; end
            8'h05: begin rb = rb - 1; zero_flag = (rb == 0); end
            8'h0D: begin rc = rc - 1; zero_flag = (rc == 0); end
            8'h15: begin rd_ = rd_ - 1; zero_flag = (rd_ == 0); end
            8'h1D: begin re_ = re_ - 1; zero_flag = (re_ == 0); end
            8'h25: begin rh = rh - 1; zero_flag = (rh == 0); end
            8'h2D: begin rl = rl - 1; zero_flag = (rl == 0); end
            8'h2C: begin rl = rl + 1; zero_flag = (rl == 0); end
            8'h14: begin rd_ = rd_ + 1; zero_flag = (rd_ == 0); end
            8'h0C: begin rc = rc + 1; zero_flag = (rc == 0); end
            8'h1C: begin re_ = re_ + 1; zero_flag = (re_ == 0); end
            8'h24: begin rh = rh + 1; zero_flag = (rh == 0); end
            8'h23: begin {rh, rl} = {rh, rl} + 1; end
            8'hFF: begin push16(pc); pc = 16'h0038; end      // RST 7 (пустой флеш!)
            default: begin
                n_unmodeled = n_unmodeled + 1;
                $display("[%0t] *** UNMODELED opcode %02h @%04h - поведение ЦП далее не моделируется честно", $time, op, pc - 1);
            end
        endcase
    end
endtask

reg zero_flag = 0;

// ---- ЗАПУСК: нагрузить флеш, гонять ЦП до STOP ----
initial begin
    for (k = 0; k < 65536; k = k + 1) fmem[k] = 8'hFF;   // незапрограммированный флеш
    for (k = 0; k < 65536; k = k + 1) smem[k] = 8'h00;
    $readmemh(`MEMFILE, fmem);
    pc = 0; sp = 16'hFFE8; n_instr = 0; n_unmodeled = 0;
    $display("=== СИМ СТАРТ: ЦП в сбросе на время конфигурации CPLD (T_CONF=%0d нс) ===", T_CONF);
    bus_wait_reset;
    $display("[%0t] ЦП ВЫПУЩЕН из сброса (pin36=0) - пошла выборка 0000h", $time);
    while ($time < `STOP) cpu_step();
    $display("=== ИТОГ: инструкций=%0d, UNMODELED=%0d, SOD-фронтов=%0d ===",
             n_instr, n_unmodeled, sod_events);
    $finish;
end

integer sod_events = 0;
always @(SOD_cpu) if (SOD_cpu !== 1'bz && SOD_cpu === 1'b0) sod_events = sod_events + 1;
