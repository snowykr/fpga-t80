// Board-level bench for de0cv_system: the generated T80s netlist, the real
// controllers at their production SPI divisors, and the pin-level SDRAM and
// SDHC models attached to the board pins. Run from quartus/ so the default
// ROM path is the one Quartus uses. DRAM_CLK has no modelled delay here.
module tb_de0cv_system;
    timeunit 1ns;
    timeprecision 1ps;

    localparam logic [31:0] LBA = 32'h00001234;
    logic CLOCK_50 = 0, KEY0 = 1;
    wire [7:0] LEDR;
    wire [12:0] DRAM_ADDR;
    wire [1:0] DRAM_BA;
    wire DRAM_CAS_N, DRAM_CKE, DRAM_CLK, DRAM_CS_N;
    wire [15:0] DRAM_DQ;
    wire DRAM_LDQM, DRAM_UDQM, DRAM_RAS_N, DRAM_WE_N;
    wire SD_CLK, SD_CMD;
    tri1 [3:0] SD_DATA; // Board pull-ups on all four data lines.
    logic [7:0] expected_led;
    wire [15:0] model_dq; // High-impedance unless the model drives read data.
    assign DRAM_DQ = model_dq;

    de0cv_system dut (.*);

    sdram_model sdram (
        .clk(DRAM_CLK), .rst(dut.rst), .init_done(dut.soc.sdram_init_done),
        .req_valid(dut.soc.sdram_req_valid), .rsp_valid(dut.soc.sdram_rsp_valid),
        .rsp_ready(dut.soc.sdram_rsp_ready),
        .sdram_cke(DRAM_CKE), .sdram_cs_n(DRAM_CS_N), .sdram_ras_n(DRAM_RAS_N),
        .sdram_cas_n(DRAM_CAS_N), .sdram_we_n(DRAM_WE_N), .sdram_addr(DRAM_ADDR),
        .sdram_ba(DRAM_BA), .sdram_dqm({DRAM_UDQM, DRAM_LDQM}),
        .sdram_dq_out(DRAM_DQ), .sdram_dq_oe(dut.sdram_dq_oe), .sdram_dq_in(model_dq)
    );
    sdhc_model #(.INIT_DIV(125), .READ_DIV(4), .CLK_PERIOD(20)) card (
        .rst(dut.rst), .spi_cs_n(SD_DATA[3]), .spi_sck(SD_CLK), .spi_mosi(SD_CMD),
        .spi_miso(SD_DATA[0]), .expected_lba(LBA), .at_read_speed(dut.soc.sd_initialized),
        .init_case(sdhc_model_pkg::INIT_OK), .read_case(sdhc_model_pkg::READ_OK)
    );

    always #10 CLOCK_50 = ~CLOCK_50;

    always @(posedge CLOCK_50) if (!dut.rst) begin
        if (dut.rsp_valid && dut.rsp_ready && dut.rsp_error)
            $fatal(1, "Unexpected fabric error at CPU address %h", dut.cpu_addr);
        if (dut.soc.sd_error)
            $fatal(1, "SDHC initialization or read failed");
        if (SD_DATA[2:1] !== 2'b11)
            $fatal(1, "Unused SD data lines are driven");
    end

    task automatic await_copy(input string phase);
        wait (dut.core.HALT_n === 1'b0);
        @(negedge CLOCK_50);
        if (LEDR !== expected_led || card.read_commands != 1)
            $fatal(1, "%s: LED=%h (expected %h), CMD17s=%0d", phase, LEDR, expected_led,
                   card.read_commands);
        for (int i = 0; i < 512; i++)
            if (sdram.peek_byte(26'(i)) !== card.payload(LBA, i))
                $fatal(1, "%s: SD sector did not reach SDRAM at byte %0d", phase, i);
    endtask

    initial begin
        expected_led = card.payload(LBA, 0) ^ card.payload(LBA, 511);
        // A released button at power-up must still run the diagnostic.
        await_copy("power-up");

        // KEY0 restarts the CPU and the card, but the SDRAM stays initialized.
        KEY0 = 0;
        repeat (3) @(negedge CLOCK_50);
        if (LEDR !== 8'h00) $fatal(1, "LED not cleared while in reset");
        KEY0 = 1;
        wait (dut.core.HALT_n === 1'b1);
        await_copy("after KEY0");
        if (sdram.initializations != 1)
            $fatal(1, "SDRAM was initialized %0d times", sdram.initializations);
        $display("PASS tb_de0cv_system: SD LBA %h copied to SDRAM at power-up and after KEY0, LED=%h",
                 LBA, LEDR);
        $finish;
    end

    initial begin
        #40_000_000;
        $fatal(1, "DE0-CV system watchdog: PC bus=%h SD init/busy/valid=%b%b%b LED=%h",
               dut.cpu_addr, dut.soc.sd_initialized, dut.soc.sd_busy, dut.soc.sd_sector_valid, LEDR);
    end
endmodule
