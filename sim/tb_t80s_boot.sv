module tb_t80s_boot;
    timeunit 1ns;
    timeprecision 1ps;

    logic clk = 0, rst = 1;
    wire core_reset_n = !rst;
    logic cpu_m1_n, cpu_mreq_n, cpu_iorq_n, cpu_rd_n, cpu_wr_n, cpu_rfsh_n;
    logic cpu_halt_n, cpu_wait_n;
    logic [15:0] cpu_addr;
    logic [7:0] cpu_do, cpu_di, leds;
    logic req_valid, req_ready, req_io, req_write;
    logic [15:0] req_addr;
    logic [7:0] req_wdata;
    logic rsp_valid, rsp_ready, rsp_error;
    logic [7:0] rsp_rdata;
    int rom_fetches = 0, ram_reads = 0, ram_writes = 0, led_writes = 0;
    int wait_edges = 0, refresh_edges = 0;

    T80s core (
        .RESET_n(core_reset_n), .CLK(clk), .CEN(1'b1), .WAIT_n(cpu_wait_n),
        .INT_n(1'b1), .NMI_n(1'b1), .BUSRQ_n(1'b1), .OUT0(1'b0),
        .M1_n(cpu_m1_n), .MREQ_n(cpu_mreq_n), .IORQ_n(cpu_iorq_n),
        .RD_n(cpu_rd_n), .WR_n(cpu_wr_n), .RFSH_n(cpu_rfsh_n),
        .HALT_n(cpu_halt_n), .BUSAK_n(), .A(cpu_addr), .DI(cpu_di), .DO(cpu_do)
    );
    t80s_bus_adapter adapter (.*);
    boot_fabric fabric (.*);

    always #5 clk = ~clk;
    always @(posedge clk) begin
        if (!rst) begin
            if (!cpu_wait_n) wait_edges++;
            if (!cpu_rfsh_n) refresh_edges++;
            if (req_valid && req_ready) begin
                if (!req_io && !req_write && req_addr < 16'h000b) begin
                    if (req_addr != 16'(rom_fetches))
                        $fatal(1, "Unexpected ROM read %h at index %0d", req_addr, rom_fetches);
                    rom_fetches++;
                end else if (!req_io && !req_write && req_addr == 16'h1000) begin
                    ram_reads++;
                end else if (!req_io && req_write && req_addr == 16'h1000 && req_wdata == 8'ha5) begin
                    ram_writes++;
                end else if (req_io && req_write && req_addr == 16'ha500 && req_wdata == 8'ha5) begin
                    led_writes++;
                end else begin
                    $fatal(1, "Unexpected request io=%b wr=%b addr=%h data=%h",
                           req_io, req_write, req_addr, req_wdata);
                end
            end
            if (rsp_valid && rsp_ready && rsp_error)
                $fatal(1, "Unexpected boot fabric error");
        end
    end

    initial begin
        // Force a reset edge even for asynchronously reset generated logic.
        rst = 0;
        #1 rst = 1;
        repeat (4) @(negedge clk);
        rst = 0;
        wait (cpu_halt_n === 1'b0);
        @(negedge clk);
        if (leds !== 8'ha5 || rom_fetches != 11 || ram_reads != 1 || ram_writes != 1 ||
            led_writes != 1 || wait_edges == 0 || refresh_edges == 0)
            $fatal(1, "Bad boot: LED=%h ROM=%0d RAM R/W=%0d/%0d LED W=%0d WAIT=%0d RFSH=%0d",
                   leds, rom_fetches, ram_reads, ram_writes, led_writes, wait_edges, refresh_edges);
        $display("PASS tb_t80s_boot: HALT, LED=%h, ROM=%0d, RAM R/W=%0d/%0d, WAIT=%0d, RFSH=%0d",
                 leds, rom_fetches, ram_reads, ram_writes, wait_edges, refresh_edges);
        $finish;
    end

    initial begin
        #10000;
        $fatal(1, "T80s failed to reach HALT");
    end
endmodule
