module t80s_bus_adapter (
    input  logic        clk,
    input  logic        rst,
    input  logic        cpu_m1_n, cpu_mreq_n, cpu_iorq_n,
    input  logic        cpu_rd_n, cpu_wr_n, cpu_rfsh_n,
    input  logic [15:0] cpu_addr,
    input  logic [7:0]  cpu_do,
    output logic [7:0]  cpu_di,
    output logic        cpu_wait_n,

    output logic        req_valid,
    input  logic        req_ready,
    output logic        req_io, req_write,
    output logic [15:0] req_addr,
    output logic [7:0]  req_wdata,
    input  logic        rsp_valid,
    output logic        rsp_ready,
    input  logic [7:0]  rsp_rdata,
    input  logic        rsp_error
);
    timeunit 1ns;
    timeprecision 1ps;

    typedef enum logic [1:0] {IDLE, OFFER, WAIT_RESPONSE, RELEASE_CYCLE} state_t;
    state_t state;
    logic memory_cycle, io_cycle, data_cycle;

    // Same rising-edge clock as T80s, Mode=0, T2Write=1, IOWait=1, CEN=1.
    // M1 memory reads are opcode fetches; M1 I/O is interrupt acknowledge.
    assign memory_cycle = !cpu_mreq_n && cpu_iorq_n && cpu_rfsh_n;
    assign io_cycle = !cpu_iorq_n && cpu_mreq_n && cpu_m1_n;
    assign data_cycle = (memory_cycle || io_cycle) && (cpu_rd_n != cpu_wr_n);
    assign req_valid = !rst && (state == OFFER);
    assign rsp_ready = !rst && (state == WAIT_RESPONSE);

    // Assert WAIT as soon as T80s presents data strobes, before T2 sampling.
    // Release it only once the read byte is registered and stable for T80s.
    assign cpu_wait_n = rst || (state == RELEASE_CYCLE) ||
                        ((state == IDLE) && !data_cycle);

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= IDLE;
            cpu_di <= 8'hff;
            req_io <= 1'b0;
            req_write <= 1'b0;
            req_addr <= '0;
            req_wdata <= '0;
        end else begin
            case (state)
                IDLE: if (data_cycle) begin
                    req_io <= io_cycle;
                    req_write <= !cpu_wr_n;
                    req_addr <= cpu_addr;
                    req_wdata <= cpu_do;
                    state <= OFFER;
                end
                OFFER: if (req_ready)
                    state <= WAIT_RESPONSE;
                WAIT_RESPONSE: if (rsp_valid) begin
                    if (!req_write)
                        cpu_di <= rsp_error ? 8'hff : rsp_rdata;
                    state <= RELEASE_CYCLE;
                end
                // Still-active strobes belong to the cycle just completed.
                // T80s with T2Write=1 releases them between data cycles.
                RELEASE_CYCLE: if (!data_cycle)
                    state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end
endmodule
