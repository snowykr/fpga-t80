// DE0-CV board top for the integrated diagnostic: T80s, boot ROM/RAM, LED
// latch, SDRAM and the read-only SPI microSD reader.
//
// DRAM_CLK is a plain copy of the system clock. That is a placeholder, not a
// timing-qualified choice: the SDRAM clock phase, the read capture edge on
// the board and the external I/O constraints still have to be derived from
// the part marked on U7 and from fitted delays. Do not rely on SDRAM access
// on hardware until that is done.
module de0cv_system #(
    parameter ROM_FILE = "../rom/sector_copy.hex",
    parameter integer SD_INIT_HALF_DIV = 125, // 200 kHz at 50 MHz
    // 6.25 MHz at 50 MHz. Keep it at 2 or more: the registered DO input
    // below needs the card's data to be stable for at least two clk cycles.
    parameter integer SD_READ_HALF_DIV = 4
) (
    input  logic        CLOCK_50,
    input  logic        KEY0,
    output logic [7:0]  LEDR,

    output logic [12:0] DRAM_ADDR,
    output logic [1:0]  DRAM_BA,
    output logic        DRAM_CAS_N, DRAM_CKE, DRAM_CLK, DRAM_CS_N,
    inout  wire  [15:0] DRAM_DQ,
    output logic        DRAM_LDQM, DRAM_UDQM, DRAM_RAS_N, DRAM_WE_N,

    // SPI mode: SD_CLK = SCLK, SD_CMD = DI (MOSI), SD_DATA[0] = DO (MISO),
    // SD_DATA[3] = CS. SD_DATA[2:1] are unused and left to the board pull-ups.
    output logic        SD_CLK,
    output logic        SD_CMD,
    inout  wire  [3:0]  SD_DATA
);
    timeunit 1ns;
    timeprecision 1ps;

    logic clk, rst;
    // Power-up value asserts reset until two clocks have passed.
    // verilator lint_off PROCASSINIT
    logic [1:0] reset_pipe = 2'b11;
    // verilator lint_on PROCASSINIT
    logic cpu_m1_n, cpu_mreq_n, cpu_iorq_n, cpu_rd_n, cpu_wr_n, cpu_rfsh_n;
    logic cpu_wait_n;
    logic [15:0] cpu_addr;
    logic [7:0] cpu_do, cpu_di, leds;
    logic req_valid, req_ready, req_io, req_write;
    logic [15:0] req_addr;
    logic [7:0] req_wdata;
    logic rsp_valid, rsp_ready, rsp_error;
    logic [7:0] rsp_rdata;

    logic sdram_cke, sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n;
    logic [12:0] sdram_addr;
    logic [1:0] sdram_ba, sdram_dqm;
    logic [15:0] sdram_dq_in, sdram_dq_out;
    logic sdram_dq_oe;
    logic spi_cs_n, spi_sck, spi_mosi, spi_miso;

    assign clk = CLOCK_50;
    assign rst = reset_pipe[1];
    assign LEDR = leds;

    // Active-low KEY0 asserts reset immediately and releases it on the clock.
    always_ff @(posedge clk or negedge KEY0) begin
        if (!KEY0)
            reset_pipe <= 2'b11;
        else
            reset_pipe <= {reset_pipe[0], 1'b0};
    end

    assign DRAM_CLK = clk;
    assign DRAM_CKE = sdram_cke;
    assign DRAM_CS_N = sdram_cs_n;
    assign DRAM_RAS_N = sdram_ras_n;
    assign DRAM_CAS_N = sdram_cas_n;
    assign DRAM_WE_N = sdram_we_n;
    assign DRAM_ADDR = sdram_addr;
    assign DRAM_BA = sdram_ba;
    assign {DRAM_UDQM, DRAM_LDQM} = sdram_dqm;
    assign DRAM_DQ = sdram_dq_oe ? sdram_dq_out : 16'hzzzz;
    assign sdram_dq_in = DRAM_DQ;

    assign SD_CLK = spi_sck;
    assign SD_CMD = spi_mosi;
    assign SD_DATA[3] = spi_cs_n; // SD_DATA[2:0] are never driven from here.
    // The card changes DO on the falling SCK edge, half an SCK period before
    // the reader samples it, so one input register costs no bit margin.
    always_ff @(posedge clk)
        spi_miso <= SD_DATA[0];

    // Defaults of this pinned T80s entity: Mode=0, T2Write=1, IOWait=1.
    T80s core (
        .RESET_n(!rst), .CLK(clk), .CEN(1'b1), .WAIT_n(cpu_wait_n),
        .INT_n(1'b1), .NMI_n(1'b1), .BUSRQ_n(1'b1), .OUT0(1'b0),
        .M1_n(cpu_m1_n), .MREQ_n(cpu_mreq_n), .IORQ_n(cpu_iorq_n),
        .RD_n(cpu_rd_n), .WR_n(cpu_wr_n), .RFSH_n(cpu_rfsh_n),
        // verilator lint_off PINCONNECTEMPTY
        .HALT_n(), .BUSAK_n(),
        // verilator lint_on PINCONNECTEMPTY
        .A(cpu_addr), .DI(cpu_di), .DO(cpu_do)
    );
    t80s_bus_adapter adapter (.*);
    memory_system #(
        .ROM_FILE(ROM_FILE),
        .SD_INIT_HALF_DIV(SD_INIT_HALF_DIV), .SD_READ_HALF_DIV(SD_READ_HALF_DIV)
    ) soc (.*);
endmodule
