module sdram_ctrl #(
    // Illustrative 50 MHz timings, in rising-edge intervals; not board-verified.
    // All cycle counts must be positive. Recheck them against the fitted part
    // and actual clock; in particular tRAS + tRP must also cover tRC.
    parameter integer POWERUP_CYCLES = 10000, // Enabled NOPs before first PRE (200 us)
    parameter integer T_RCD_CYCLES   = 2,     // ACT to READ/WRITE
    parameter integer T_RAS_CYCLES   = 3,     // ACT to PRE
    parameter integer T_WR_CYCLES    = 3,     // Last write data to PRE
    parameter integer T_RP_CYCLES    = 2,     // PRE to next command
    parameter integer T_RFC_CYCLES   = 5,     // REF to next command
    parameter integer T_MRD_CYCLES   = 2,     // MRS to next command
    parameter integer T_REFI_CYCLES  = 350    // Refresh service trigger, not deadline
) (
    input  logic        clk,
    input  logic        rst,

    input  logic        req_valid,
    output logic        req_ready,
    input  logic        req_write,
    input  logic [25:0] req_addr,
    input  logic [7:0]  req_wdata,
    output logic        rsp_valid,
    input  logic        rsp_ready,
    output logic [7:0]  rsp_rdata,
    output logic        init_done,

    output logic        sdram_cke,
    output logic        sdram_cs_n,
    output logic        sdram_ras_n,
    output logic        sdram_cas_n,
    output logic        sdram_we_n,
    output logic [12:0] sdram_addr,
    output logic [1:0]  sdram_ba,
    output logic [1:0]  sdram_dqm,
    input  logic [15:0] sdram_dq_in,
    output logic [15:0] sdram_dq_out,
    output logic        sdram_dq_oe
);
    timeunit 1ns;
    timeprecision 1ps;

    function automatic integer max_cycles(input integer a, b);
        max_cycles = (a > b) ? a : b;
    endfunction

    // Commands/data out are sampled at posedge clk, before the controller's
    // register updates. For a READ registered on edge N with CAS latency CL,
    // the device drives data after edge N+CL-1 and it is valid at edge N+CL,
    // where it is captured; it is only held for tOH after that edge. This is
    // the zero-skew relationship. Board clock phase and I/O delay are outside
    // this block and must be closed in timing analysis.
    localparam integer CAS_LATENCY = 2; // Must match the mode register value.
    localparam integer READ_CAPTURE_CYCLES = CAS_LATENCY;
    localparam integer WRITE_TO_PRE = max_cycles(T_WR_CYCLES, T_RAS_CYCLES - T_RCD_CYCLES);
    localparam integer CAPTURE_TO_PRE = max_cycles(1, T_RAS_CYCLES - T_RCD_CYCLES - READ_CAPTURE_CYCLES);
    localparam integer GAP_WIDTH = $clog2(1 + max_cycles(POWERUP_CYCLES,
        max_cycles(max_cycles(T_RCD_CYCLES, T_RP_CYCLES),
        max_cycles(max_cycles(T_RFC_CYCLES, T_MRD_CYCLES),
        max_cycles(READ_CAPTURE_CYCLES, max_cycles(WRITE_TO_PRE, CAPTURE_TO_PRE))))));
    localparam integer AGE_WIDTH = $clog2(max_cycles(T_REFI_CYCLES, 2));
    localparam logic [AGE_WIDTH-1:0] REFRESH_TRIGGER = AGE_WIDTH'(T_REFI_CYCLES - 1);

    // Conservative REF-to-next-REF-recovered bound (cycles):
    // tREFI + 1 + tRCD + max(WRITE_TO_PRE, CL + CAPTURE_TO_PRE) + 2*tRP + tRFC.
    // This allows one accepted transaction, its PRE, then PRE-all/REF recovery.
    // Defaults bound this to 365 cycles = 7.30 us at 50 MHz, below 7.8 us.
    localparam logic [3:0] CMD_DESELECT = 4'b1111;
    localparam logic [3:0] CMD_NOP      = 4'b0111;
    localparam logic [3:0] CMD_ACT      = 4'b0011;
    localparam logic [3:0] CMD_READ     = 4'b0101;
    localparam logic [3:0] CMD_WRITE    = 4'b0100;
    localparam logic [3:0] CMD_PRE      = 4'b0010;
    localparam logic [3:0] CMD_REF      = 4'b0001;
    localparam logic [3:0] CMD_MRS      = 4'b0000;

    typedef enum logic [3:0] {
        INIT_PRE, INIT_REF1, INIT_REF2, INIT_MODE, INIT_COMPLETE,
        IDLE, ACTIVATE, ACCESS, CAPTURE, CLOSE, REFRESH
    } state_t;
    state_t state;
    logic [GAP_WIDTH-1:0] delay_left;
    logic [AGE_WIDTH-1:0] refresh_age;
    logic [25:0] address;
    logic [7:0] write_data;
    logic write_access;
    logic pending, refresh_due, discard, cold_reset;

    // Reset restarts the power-up sequence only until the first
    // initialization has completed. After that the device holds data, so a
    // later (warm) reset only flushes the host side: an access that was
    // already accepted still runs to its PRE (an accepted write is never
    // dropped and no row stays open), its response is discarded, and refresh
    // keeps running while reset is held. `initialized` therefore has no reset
    // and relies on its power-up value; reconfigure the FPGA to force a new
    // SDRAM initialization.
    // verilator lint_off PROCASSINIT
    logic initialized = 1'b0;
    // verilator lint_on PROCASSINIT

    assign cold_reset = rst && !initialized;
    assign init_done = !rst && initialized;
    assign refresh_due = (refresh_age == REFRESH_TRIGGER);
    assign req_ready = init_done && state == IDLE && delay_left == 0 && !pending && !refresh_due;
    assign rsp_valid = !rst && pending;

    // 32M x 16: byte address = {bank[1:0], row[12:0], column[9:0], lane}.
    wire [1:0] bank = address[25:24];
    wire [12:0] row = address[23:11];
    wire [9:0] column = address[10:1];
    wire upper_lane = address[0];

    always_comb begin
        sdram_cke = !cold_reset;
        {sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n} = cold_reset ? CMD_DESELECT : CMD_NOP;
        sdram_ba = 2'b00;
        sdram_addr = 13'b0;
        sdram_dqm = initialized ? 2'b00 : 2'b11; // High through power-up.
        sdram_dq_out = 16'b0;
        sdram_dq_oe = 1'b0;

        if (!cold_reset && delay_left == 0) begin
            case (state)
                INIT_PRE: begin
                    {sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n} = CMD_PRE;
                    sdram_addr[10] = 1'b1;
                end
                INIT_REF1, INIT_REF2, REFRESH:
                    {sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n} = CMD_REF;
                INIT_MODE: begin
                    {sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n} = CMD_MRS;
                    sdram_addr = 13'h020; // BL=1, sequential, CL=2, normal operation
                end
                IDLE: if (refresh_due) begin
                    {sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n} = CMD_PRE;
                    sdram_addr[10] = 1'b1;
                end
                ACTIVATE: begin
                    {sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n} = CMD_ACT;
                    sdram_ba = bank;
                    sdram_addr = row;
                end
                ACCESS: begin
                    {sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n} = write_access ? CMD_WRITE : CMD_READ;
                    sdram_ba = bank;
                    sdram_addr = {3'b000, column}; // A10 low: explicit PRE only
                    if (write_access) begin
                        sdram_dqm = upper_lane ? 2'b01 : 2'b10;
                        sdram_dq_out = {write_data, write_data};
                        sdram_dq_oe = 1'b1;
                    end
                end
                CLOSE: begin
                    {sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n} = CMD_PRE;
                    sdram_ba = bank;
                end
                default: ;
            endcase
        end
    end

    always_ff @(posedge clk) begin
        if (cold_reset) begin
            state <= INIT_PRE;
            delay_left <= GAP_WIDTH'(POWERUP_CYCLES);
            refresh_age <= '0;
            pending <= 1'b0;
            discard <= 1'b0;
            address <= '0;
            write_access <= 1'b0;
            write_data <= '0;
            rsp_rdata <= '0;
        end else begin
            if (rst) begin
                pending <= 1'b0;
                if (state == ACTIVATE || state == ACCESS || state == CAPTURE || state == CLOSE)
                    discard <= 1'b1; // CLOSE below clears it on its own edge.
            end else if (rsp_valid && rsp_ready) begin
                pending <= 1'b0;
            end

            if (!refresh_due)
                refresh_age <= refresh_age + 1'b1;

            // Advancing to the next state with delay D-1 samples that state's
            // command D edges later. Nonzero delay drives a NOP.
            if (delay_left != 0) begin
                delay_left <= delay_left - 1'b1;
            end else begin
                case (state)
                    INIT_PRE: begin
                        state <= INIT_REF1;
                        delay_left <= GAP_WIDTH'(T_RP_CYCLES - 1);
                    end
                    INIT_REF1, INIT_REF2, REFRESH: begin
                        if (state == INIT_REF1) state <= INIT_REF2;
                        else if (state == INIT_REF2) state <= INIT_MODE;
                        else state <= IDLE;
                        refresh_age <= '0;
                        delay_left <= GAP_WIDTH'(T_RFC_CYCLES - 1);
                    end
                    INIT_MODE: begin
                        state <= INIT_COMPLETE;
                        delay_left <= GAP_WIDTH'(T_MRD_CYCLES - 1);
                    end
                    INIT_COMPLETE: begin
                        initialized <= 1'b1;
                        state <= IDLE;
                    end
                    IDLE: begin
                        // Refresh never waits for rsp_ready. No request can be
                        // accepted once refresh is due, even with req_valid high.
                        if (refresh_due) begin
                            state <= REFRESH;
                            delay_left <= GAP_WIDTH'(T_RP_CYCLES - 1);
                        end else if (req_valid && req_ready) begin
                            address <= req_addr;
                            write_access <= req_write;
                            write_data <= req_wdata;
                            state <= ACTIVATE;
                        end
                    end
                    ACTIVATE: begin
                        state <= ACCESS;
                        delay_left <= GAP_WIDTH'(T_RCD_CYCLES - 1);
                    end
                    ACCESS: begin
                        if (write_access) begin
                            rsp_rdata <= 8'h00;
                            state <= CLOSE;
                            delay_left <= GAP_WIDTH'(WRITE_TO_PRE - 1);
                        end else begin
                            state <= CAPTURE;
                            delay_left <= GAP_WIDTH'(READ_CAPTURE_CYCLES - 1);
                        end
                    end
                    CAPTURE: begin
                        rsp_rdata <= upper_lane ? sdram_dq_in[15:8] : sdram_dq_in[7:0];
                        state <= CLOSE;
                        delay_left <= GAP_WIDTH'(CAPTURE_TO_PRE - 1);
                    end
                    CLOSE: begin
                        pending <= !rst && !discard;
                        discard <= 1'b0;
                        state <= IDLE;
                        delay_left <= GAP_WIDTH'(T_RP_CYCLES - 1);
                    end
                    default: state <= INIT_PRE;
                endcase
            end
        end
    end
endmodule
