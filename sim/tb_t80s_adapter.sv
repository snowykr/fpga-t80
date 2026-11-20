module tb_t80s_adapter;
    timeunit 1ns;
    timeprecision 1ps;

    logic clk = 0, rst = 1;
    logic cpu_m1_n = 1, cpu_mreq_n = 1, cpu_iorq_n = 1;
    logic cpu_rd_n = 1, cpu_wr_n = 1, cpu_rfsh_n = 1;
    logic [15:0] cpu_addr = 0;
    logic [7:0] cpu_do = 0, cpu_di;
    logic cpu_wait_n;
    logic req_valid, req_ready = 0, req_io, req_write;
    logic [15:0] req_addr;
    logic [7:0] req_wdata;
    logic rsp_valid = 0, rsp_ready, rsp_error = 0;
    logic [7:0] rsp_rdata = 0;
    int requests = 0, responses = 0;

    t80s_bus_adapter dut (.*);
    always #5 clk = ~clk;
    initial begin
        #5000;
        $fatal(1, "adapter watchdog");
    end

    always @(posedge clk) begin
        if (rst && {req_valid, rsp_ready, cpu_wait_n} !== 3'b001)
            $fatal(1, "adapter not masked during reset");
        if (req_valid && req_ready) requests++;
        if (rsp_valid && rsp_ready) responses++;
    end

    task automatic idle_pins;
        {cpu_m1_n, cpu_mreq_n, cpu_iorq_n, cpu_rd_n, cpu_wr_n, cpu_rfsh_n} = '1;
    endtask

    task automatic expect_ignored(input logic [5:0] pins);
        {cpu_m1_n, cpu_mreq_n, cpu_iorq_n, cpu_rd_n, cpu_wr_n, cpu_rfsh_n} = pins;
        repeat (3) begin
            @(negedge clk);
            if ({req_valid, rsp_ready, cpu_wait_n} !== 3'b001)
                $fatal(1, "non-data pins caused an access: %b", pins);
        end
    endtask

    task automatic begin_cycle(input logic io, wr, opcode,
                               input logic [15:0] addr, input logic [7:0] data);
        {cpu_m1_n, cpu_mreq_n, cpu_iorq_n, cpu_rd_n, cpu_wr_n, cpu_rfsh_n} =
            {!opcode, io, !io, wr, !wr, 1'b1};
        cpu_addr = addr;
        cpu_do = data;
        #1;
        if (cpu_wait_n !== 1'b0)
            $fatal(1, "WAIT not asserted before the next clock for %h", addr);
        repeat (3) begin
            @(negedge clk);
            if ({cpu_wait_n, req_valid, rsp_ready, req_io, req_write, req_addr, req_wdata} !==
                {3'b010, io, wr, addr, data})
                $fatal(1, "request missing, changed or released while stalled for %h", addr);
        end
        req_ready = 1;
        @(negedge clk);
        if ({cpu_wait_n, req_valid, rsp_ready} !== 3'b001)
            $fatal(1, "request not consumed exactly once for %h", addr);
        repeat (3) begin
            @(negedge clk);
            if ({cpu_wait_n, req_valid, rsp_ready} !== 3'b001)
                $fatal(1, "WAIT released too early for %h", addr);
        end
    endtask

    task automatic finish_cycle(input logic wr, error, input logic [7:0] data);
        rsp_valid = 1;
        rsp_error = error;
        rsp_rdata = data;
        @(negedge clk);
        rsp_valid = 0;
        if ({cpu_wait_n, req_valid, rsp_ready} !== 3'b100 ||
            (!wr && cpu_di !== (error ? 8'hff : data)))
            $fatal(1, "WAIT did not release with stable read data");
        // Deliberately hold the same strobes past completion. The downstream
        // target stays ready so any accidental request reissue is observable.
        repeat (3) begin
            @(negedge clk);
            if ({cpu_wait_n, req_valid, rsp_ready} !== 3'b100 ||
                (!wr && cpu_di !== (error ? 8'hff : data)))
                $fatal(1, "finished cycle was restarted");
        end
        idle_pins();
        req_ready = 0;
        @(negedge clk);
    endtask

    initial begin
        repeat (2) @(negedge clk);
        rst = 0;
        expect_ignored(6'b001010); // MREQ, RD, RFSH: refresh must not issue.
        expect_ignored(6'b010011); // M1, IORQ, RD: interrupt acknowledge.
        expect_ignored(6'b101001); // MREQ with both RD and WR asserted.
        idle_pins();
        @(negedge clk);

        begin_cycle(0, 0, 1, 16'h0000, 8'h00);
        finish_cycle(0, 0, 8'h3e);
        begin_cycle(1, 1, 0, 16'ha500, 8'h34);
        finish_cycle(1, 0, 8'h00);
        begin_cycle(1, 1, 0, 16'ha500, 8'h56);
        finish_cycle(1, 0, 8'h00);
        begin_cycle(0, 0, 0, 16'hffff, 8'h00);
        finish_cycle(0, 1, 8'h11);

        begin_cycle(0, 1, 0, 16'h1000, 8'h78);
        rst = 1;
        idle_pins();
        req_ready = 0;
        repeat (2) @(negedge clk);
        rst = 0;
        begin_cycle(0, 0, 0, 16'h1000, 8'h00);
        finish_cycle(0, 0, 8'h78);
        if (requests != 6 || responses != 5)
            $fatal(1, "expected 6 handshakes, 5 replies; got %0d/%0d", requests, responses);
        $display("PASS tb_t80s_adapter: held strobes, wait states, qualification, errors and reset");
        $finish;
    end
endmodule
