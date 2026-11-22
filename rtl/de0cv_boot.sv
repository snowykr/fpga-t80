module de0cv_boot #(
    parameter ROM_FILE = "../rom/boot.hex"
) (
    input  logic       CLOCK_50,
    input  logic       KEY0,
    output logic [7:0] LEDR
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
    boot_fabric #(.ROM_FILE(ROM_FILE)) fabric (.*);
endmodule
