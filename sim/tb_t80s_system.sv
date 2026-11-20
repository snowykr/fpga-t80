module tb_t80s_system;
    timeunit 1ns;
    timeprecision 1ps;

    localparam logic [31:0] LBA = 32'h00001234;
    logic clk = 0, rst = 0;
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
    logic sdram_cke, sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n;
    logic [12:0] sdram_addr;
    logic [1:0] sdram_ba, sdram_dqm;
    logic [15:0] sdram_dq_in, sdram_dq_out;
    logic sdram_dq_oe, spi_cs_n, spi_sck, spi_mosi, spi_miso;
    int writes = 0, reads = 0;

    T80s core (
        .RESET_n(core_reset_n), .CLK(clk), .CEN(1'b1), .WAIT_n(cpu_wait_n),
        .INT_n(1'b1), .NMI_n(1'b1), .BUSRQ_n(1'b1), .OUT0(1'b0),
        .M1_n(cpu_m1_n), .MREQ_n(cpu_mreq_n), .IORQ_n(cpu_iorq_n),
        .RD_n(cpu_rd_n), .WR_n(cpu_wr_n), .RFSH_n(cpu_rfsh_n),
        .HALT_n(cpu_halt_n), .BUSAK_n(), .A(cpu_addr), .DI(cpu_di), .DO(cpu_do)
    );
    t80s_bus_adapter adapter (.*);
    memory_system #(.ROM_FILE("rom/sector_copy.hex"), .SD_INIT_HALF_DIV(3), .SD_READ_HALF_DIV(2)) soc (.*);
    sdram_model sdram (
        .init_done(soc.sdram_init_done), .req_valid(soc.sdram_req_valid),
        .rsp_valid(soc.sdram_rsp_valid), .rsp_ready(soc.sdram_rsp_ready), .*
    );
    sdhc_model #(.CLK_PERIOD(20)) card (
        .rst(rst), .spi_cs_n(spi_cs_n), .spi_sck(spi_sck), .spi_mosi(spi_mosi),
        .spi_miso(spi_miso), .expected_lba(LBA), .at_read_speed(soc.sd_initialized),
        .init_case(sdhc_model_pkg::INIT_OK), .read_case(sdhc_model_pkg::READ_OK)
    );

    always #10 clk = ~clk;
    always @(posedge clk) if (!rst) begin
        if (rsp_valid && rsp_ready && rsp_error)
            $fatal(1, "Unexpected fabric error at CPU address %h", cpu_addr);
        if (soc.sd_error)
            $fatal(1, "SDHC initialization or read failed");
        if (soc.sdram_req_valid && soc.sdram_req_ready) begin
            if (soc.sdram_req_write) begin
                if (writes >= 512 || soc.sdram_req_addr !== 26'(writes))
                    $fatal(1, "SDRAM write %0d targeted %h", writes, soc.sdram_req_addr);
                writes++;
            end else begin
                if (reads >= 2 || soc.sdram_req_addr !== (reads == 0 ? 26'd0 : 26'd511))
                    $fatal(1, "Unexpected SDRAM read at %h", soc.sdram_req_addr);
                reads++;
            end
        end
    end

    initial begin
        // Assert reset with an edge before the first design/model clock.
        #1 rst = 1;
        repeat (4) @(negedge clk);
        rst = 0;
        wait (cpu_halt_n === 1'b0);
        @(negedge clk);
        if (writes != 512 || reads != 2 || card.read_commands != 1 ||
            leds !== (card.payload(LBA, 0) ^ card.payload(LBA, 511)))
            $fatal(1, "Bad completion: writes=%0d reads=%0d CMD17s=%0d LEDs=%h",
                   writes, reads, card.read_commands, leds);
        for (int i = 0; i < 512; i++)
            if (sdram.peek_byte(26'(i)) !== card.payload(LBA, i))
                $fatal(1, "SD sector did not reach SDRAM at byte %0d", i);
        $display("PASS tb_t80s_system: CMD17 LBA=%h, all 512 bytes copied to SDRAM, LED=%h, HALT", LBA, leds);
        $finish;
    end

    initial begin
        #3_000_000;
        $fatal(1, "System watchdog: PC bus=%h SD init/busy/valid=%b%b%b SDRAM writes=%0d",
               cpu_addr, soc.sd_initialized, soc.sd_busy, soc.sd_sector_valid, writes);
    end
endmodule
