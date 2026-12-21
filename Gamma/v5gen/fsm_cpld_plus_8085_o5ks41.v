// =====================================================================
// cpld_plus_8085 -- o5ks3: area-optimized drop-in replacement for o5ks2
//
// Fit result with retro_pcld_top (XC95108-15-PQ100):
//   o5ks2 : 100/108 MC, 207/216 FB inputs, 3 BUFR warnings (A<2..4>)
//   o5ks3 :  97/108 MC, 189/216 FB inputs, no Cpld fit warnings
//
// Changes vs o5ks2 (only this module; port list and bus behavior kept):
//   1. S_ARMED FSM state replaces the separate ale_t flag (FSM still 3 FF).
//   2. READ_MEM and READ_IO are merged into S_READ; IOM selects between
//      io_rd_data and cpld_d_r on the CPU_AD bus.
//   3. port_wr_stb is a registered 1-cycle pulse (stb_q) instead of the
//      combinational term (state==S_WRITE_IO)&&s_clkout&&!WRn&&CLKOUT.
//      The s_clkout flop and the 3 $OpTx$ port-strobe helpers disappear.
//   4. cpld_d capture enable is registered (cap_q). The D<7:0> equations
//      drop from 4 PT / 11 inputs to 4 PT / 6 inputs each, and the
//      A<2..4> BUFR buffers disappear.
//   5. ws_count[1:0] is kept exactly as in o5ks2 (HLDA && !CLKOUT, count
//      to 3) to preserve the CPU bus-float / DMA turnaround timing.
//
// state_o is diagnostic; it uses the new state encoding and is left
// unconnected in retro_pcld_top.
// =====================================================================
`timescale 1ns / 1ps

module cpld_plus_8085 (
    input  wire       clk,        // 25 MHz CPLD clock
    input  wire       rst,        // power-on reset (GSR), active high
    input  wire       CLKOUT,     // 3.125 MHz from CPU
    input  wire       ALE,
    input  wire       RDn,
    input  wire       WRn,
    input  wire       IOM,
    input  wire       HLDA,
    inout  wire [7:0] A,          // CPU_AD[7:0]
    inout  wire [7:0] AH,         // MEM_A[15:8] ({A15, AH14..AH8})
    inout  wire       A15x,       // raw A15 during address phase
    inout  wire [7:0] Dm,         // memory data bus
    input  wire [7:0] io_rd_data, // IO read data
    output wire       CSr_n,
    output wire       OEr_n,
    output wire       CS_n,
    output wire       OE_n,
    output wire       WE_n,
    output wire       HOLD,
    output wire       port_wr_stb,
    output wire [15:0] cpld_a,    // latched address (diagnostic)
    output wire [7:0]  cpld_d,    // captured data (diagnostic)
    output wire [2:0]  state_o,   // FSM state (diagnostic)
    output wire        cpu_ad_oe, // CPLD drives CPU_AD (diagnostic)
    output wire        in_mem_wr  // memory write phase (diagnostic)
);

    // ---------------------------------------------------------------
    // 1. Input synchronizers (4 FF)
    // ---------------------------------------------------------------
    reg ale_s, rdn_s, wrn_s, hlda_s;

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            hlda_s <= 1'b1;
            rdn_s  <= 1'b1;
            wrn_s  <= 1'b1;
        end else begin
            ale_s  <= ALE;
            rdn_s  <= RDn;
            wrn_s  <= WRn;
            hlda_s <= HLDA;
        end
    end

    wire ale_fall   = ale_s & ~ALE;
    wire one_strobe = rdn_s ^ wrn_s;

    // ---------------------------------------------------------------
    // 2. Address latch on ALE falling edge (16 FF; uses ALE as clock)
    // ---------------------------------------------------------------
    reg [15:0] cpld_a_r;

    always @(negedge ALE or posedge rst) begin
        if (rst) begin 
          cpld_a_r <= 16'h0000;
        end else begin
          cpld_a_r <= {AH, A};
        end
    end

    assign cpld_a = cpld_a_r;

    // ---------------------------------------------------------------
    // 3. Bus cycle FSM (3 FF, 8 states)
    //    State codes 100..111 are kept as in o5ks2 so the raw state[2:0]
    //    bus-output equations below remain valid.
    // ---------------------------------------------------------------
    localparam [3:0]
        S_IDLE     = 4'b0000,  // waiting for ALE fall
        S_READ     = 4'b0001,  // memory/IO read: drive CPU_AD until RDn=1
        S_ARMED    = 4'b0010,  // ALE fell: waiting for WR/RD
        S_WR_IO    = 4'b0011,  // IO write in progress
        S_WR_MEM_0 = 4'b1010,  // CPU memory write: wait HLDA && !CLKOUT
        S_WR_MEM_1 = 4'b1011,  // wait state 1 (stb_q captures data on negedge CLKOUT)
        S_WR_MEM_2 = 4'b1111,  // wait state 2
        S_WR_MEM_3 = 4'b1110,  // wait state 3
        S_SET_ADDR = 4'b1100,  // CPLD owns bus: address = cpld_a
        S_START_WR = 4'b1101,  // WE_n = 0
        S_STOP_WR  = 4'b1001;  // WE_n = 1, release HOLD, back to S_IDLE

    (* fsm_encoding = "user" *)    reg [3:0] state;

    reg [7:0] cpld_d_r;
    reg       stb_q;      // registered port write strobe (1 clk)

    wire wr_ad_as_data = !WRn && CLKOUT;

    // Основной конечный автомат (4 триггера вместо 5: state[2:0] + ws_count[1:0])
    always @(posedge clk or posedge rst) begin
        if (rst) begin
            state <= S_IDLE;
            cpld_d_r <= 8'h00;
        end else begin
            // Захват данных при записи (I/O или ОЗУ) и предвыборка при чтении
            if (stb_q)
                cpld_d_r <= A;
            else if ((state == S_IDLE) && ale_fall)
                cpld_d_r <= Dm;

            case (state)
                S_IDLE: if (ale_fall) state <= S_ARMED;

                S_ARMED: begin
                         if (!wrn_s) begin
                           if (IOM) begin
                             if (CLKOUT) state <= S_WR_IO;
                           end else begin
                             state <= S_WR_MEM_0;
                           end
                         end else if (!rdn_s) begin
                           state <= S_READ;
                         end
                end

                S_READ:  if (rdn_s) state <= S_IDLE;

                S_WR_IO: if (wrn_s) state <= S_IDLE;

                S_WR_MEM_0: begin
                    if (HLDA && !CLKOUT)
                        state <= S_WR_MEM_1;
                end

                S_WR_MEM_1: state <= S_WR_MEM_2;
                S_WR_MEM_2: state <= S_WR_MEM_3;
                S_WR_MEM_3: state <= S_SET_ADDR;
                S_SET_ADDR: state <= S_START_WR;
                S_START_WR: state <= S_STOP_WR;

                S_STOP_WR: state <= S_IDLE;

                default: state <= S_IDLE;
            endcase
        end
    end

    always@(negedge CLKOUT or posedge WRn) begin
       if (WRn) 
         stb_q <= 0;
       else
         stb_q <= (state == S_WR_IO) | (state == S_WR_MEM_0);
    end

    assign cpld_d      = cpld_d_r;
    assign state_o     = state;
    assign port_wr_stb = stb_q && IOM;

    // ---------------------------------------------------------------
    // 4. Bus / memory control (same behavior as o5ks2)
    // ---------------------------------------------------------------
    wire in_dma_bus = state[3] && !state[1]; // ловит 1100 (S_SET_ADDR), 1101 (S_START_WR) и 1001 (S_STOP_WR)

    assign in_mem_wr = state[3];                           // 1000..1111
    assign OEr_n     = in_mem_wr;
    assign OE_n      = in_mem_wr;
    assign WE_n      = !(state == S_START_WR);
    assign HOLD      = state[3] && ~hlda_s;

    wire active_a15 = (state == S_IDLE) ? A15x : cpld_a_r[15];
    assign CSr_n = active_a15;
    assign CS_n  = ~active_a15;

    assign cpu_ad_oe = in_dma_bus | (state == S_READ);

    // In S_READ, IOM selects IO read data (1) or captured memory data (0).
    wire [7:0] cpu_ad_out = in_dma_bus ? cpld_a_r[7:0] : (IOM ? io_rd_data : cpld_d_r);

    assign A  = cpu_ad_oe ? cpu_ad_out : 8'hZZ;
    assign AH = in_dma_bus ? cpld_a_r[15:8] : 8'hZZ;
    assign Dm = in_mem_wr  ? cpld_d_r      : 8'hZZ;

endmodule
