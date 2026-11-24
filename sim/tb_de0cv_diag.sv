// Bench for the staged bring-up ROM (rom/hw_diag.hex) on de0cv_system, with
// the pin-level SDRAM and SDHC models on the board pins. It runs the pass
// path and then injects one fault per stage, using KEY0 between scenarios,
// to show that each failure ends on its own LED code. Run from quartus/.
// The SPI divisors are shortened; tb_de0cv_system covers the production ones.
module tb_de0cv_diag;
    timeunit 1ns;
    timeprecision 1ps;
    import sdhc_model_pkg::*;

    localparam logic [31:0] LBA = 32'h00000000;
    localparam integer BLOCK_LEN = 512;
    logic CLOCK_50 = 0, KEY0 = 1;
    wire [7:0] LEDR;
    wire [12:0] DRAM_ADDR;
    wire [1:0] DRAM_BA;
    wire DRAM_CAS_N, DRAM_CKE, DRAM_CLK, DRAM_CS_N;
    wire [15:0] DRAM_DQ;
    wire DRAM_LDQM, DRAM_UDQM, DRAM_RAS_N, DRAM_WE_N;
    wire SD_CLK, SD_CMD;
    tri1 [3:0] SD_DATA; // Board pull-ups on all four data lines.
    wire [15:0] model_dq; // High-impedance unless the model drives read data.
    wire model_miso;

    // Scenario controls, changed only while KEY0 holds the design in reset.
    init_case_t init_case = INIT_OK;
    read_case_t read_case = READ_OK;
    logic card_present = 1'b1;
    logic [7:0] fault_stage = 8'h00; // SDRAM read data bit 0 reads 0 in this stage
    integer last_stage = 0;
    logic [7:0] led_seen = 8'h00;

    // A stuck-low DQ0 on reads only: the model still stores what was written.
    assign DRAM_DQ[15:1] = model_dq[15:1];
    assign DRAM_DQ[0] = (fault_stage != 8'h00 && LEDR == fault_stage && model_dq[0] === 1'b1)
                        ? 1'b0 : model_dq[0];
    // An empty socket leaves DO to the pull-up, and the model gets neither chip
    // select nor clock, so it does not judge a conversation it is not part of.
    assign SD_DATA[0] = card_present ? model_miso : 1'bz;

    de0cv_system #(
        .ROM_FILE("../rom/hw_diag.hex"), .SD_INIT_HALF_DIV(3), .SD_READ_HALF_DIV(2)
    ) dut (.*);

    // Two 512-byte blocks and the sector copy: 768 words.
    sdram_model #(.WORDS(1024)) sdram (
        .clk(DRAM_CLK), .rst(dut.rst), .init_done(dut.soc.sdram_init_done),
        .req_valid(dut.soc.sdram_req_valid), .rsp_valid(dut.soc.sdram_rsp_valid),
        .rsp_ready(dut.soc.sdram_rsp_ready),
        .sdram_cke(DRAM_CKE), .sdram_cs_n(DRAM_CS_N), .sdram_ras_n(DRAM_RAS_N),
        .sdram_cas_n(DRAM_CAS_N), .sdram_we_n(DRAM_WE_N), .sdram_addr(DRAM_ADDR),
        .sdram_ba(DRAM_BA), .sdram_dqm({DRAM_UDQM, DRAM_LDQM}),
        .sdram_dq_out(DRAM_DQ), .sdram_dq_oe(dut.sdram_dq_oe), .sdram_dq_in(model_dq)
    );
    sdhc_model #(.INIT_DIV(3), .READ_DIV(2), .R1_POLLS(16), .CLK_PERIOD(20)) card (
        .rst(dut.rst), .spi_cs_n(card_present ? SD_DATA[3] : 1'b1),
        .spi_sck(card_present ? SD_CLK : 1'b0),
        .spi_mosi(SD_CMD), .spi_miso(model_miso), .expected_lba(LBA), .at_read_speed(dut.soc.sd_initialized),
        .init_case(init_case), .read_case(read_case)
    );

    always #10 CLOCK_50 = ~CLOCK_50;

    // Stage codes 1..6 must appear in order, one step at a time.
    always @(posedge CLOCK_50) begin
        if (dut.rst) begin
            last_stage = 0;
            led_seen = 8'h00;
        end else begin
            if (dut.rsp_valid && dut.rsp_ready && dut.rsp_error)
                $fatal(1, "Unexpected fabric error at CPU address %h", dut.cpu_addr);
            if (SD_DATA[2:1] !== 2'b11)
                $fatal(1, "Unused SD data lines are driven");
            if (LEDR !== led_seen) begin
                if (LEDR >= 8'h01 && LEDR <= 8'h06) begin
                    if (integer'(LEDR) != last_stage + 1)
                        $fatal(1, "Stage %h shown after stage %0d", LEDR, last_stage);
                    last_stage = integer'(LEDR);
                end
                led_seen = LEDR;
            end
        end
    end

    task automatic run(input string name, input logic from_power_up,
                       input logic [7:0] expected_led, input integer expected_stage,
                       input init_case_t init_fault, input read_case_t read_fault,
                       input logic present, input logic [7:0] dq_fault_stage);
        if (!from_power_up) begin
            @(negedge CLOCK_50);
            KEY0 = 0;
        end
        init_case = init_fault;
        read_case = read_fault;
        card_present = present;
        fault_stage = dq_fault_stage;
        if (!from_power_up) begin
            repeat (3) @(negedge CLOCK_50);
            if (LEDR !== 8'h00) $fatal(1, "%s: LED not cleared while in reset", name);
            KEY0 = 1;
            wait (dut.core.HALT_n === 1'b1);
        end
        wait (dut.core.HALT_n === 1'b0);
        @(negedge CLOCK_50);
        if (LEDR !== expected_led || last_stage != expected_stage)
            $fatal(1, "%s: LED=%h after stage %0d (expected %h after stage %0d)",
                   name, LEDR, last_stage, expected_led, expected_stage);
        $display("  %s: LED=%h after stage %0d", name, LEDR, last_stage);
    endtask

    task automatic check_memory(input string name);
        logic [15:0] address;
        // Both blocks hold the inverted pattern of the last SDRAM pass.
        for (int i = 0; i < BLOCK_LEN; i++) begin
            address = 16'h8000 + 16'(i);
            if (sdram.peek_byte(26'(i)) !== ~(address[7:0] ^ address[15:8]))
                $fatal(1, "%s: block A byte %0d is %h", name, i, sdram.peek_byte(26'(i)));
            address = 16'hfe00 + 16'(i);
            if (sdram.peek_byte(26'(16'h7e00 + i)) !== ~(address[7:0] ^ address[15:8]))
                $fatal(1, "%s: block B byte %0d is %h", name, i,
                       sdram.peek_byte(26'(16'h7e00 + i)));
        end
        for (int i = 0; i < 512; i++)
            if (sdram.peek_byte(26'(16'h1000 + i)) !== card.payload(LBA, i))
                $fatal(1, "%s: SD sector did not reach SDRAM at byte %0d", name, i);
    endtask

    initial begin
        run("power-up, card present", 1'b1, 8'hc3, 6, INIT_OK, READ_OK, 1'b1, 8'h00);
        check_memory("power-up");
        run("no card", 1'b0, 8'he4, 4, INIT_OK, READ_OK, 1'b0, 8'h00);
        run("card rejects CMD0", 1'b0, 8'he4, 4, BAD_CMD0_R1, READ_OK, 1'b1, 8'h00);
        run("SDRAM DQ0 low in the pattern pass", 1'b0, 8'he2, 2, INIT_OK, READ_OK, 1'b1, 8'h02);
        run("SDRAM DQ0 low in the inverted pass", 1'b0, 8'he3, 3, INIT_OK, READ_OK, 1'b1, 8'h03);
        run("sector CRC error", 1'b0, 8'he5, 5, INIT_OK, BAD_CRC, 1'b1, 8'h00);
        run("SDRAM DQ0 low in the copy compare", 1'b0, 8'he6, 6, INIT_OK, READ_OK, 1'b1, 8'h06);
        run("after KEY0, card present", 1'b0, 8'hc3, 6, INIT_OK, READ_OK, 1'b1, 8'h00);
        check_memory("after KEY0");
        if (sdram.initializations != 1)
            $fatal(1, "SDRAM was initialized %0d times", sdram.initializations);
        $display("PASS tb_de0cv_diag: stages 1-6 reach LED c3, and each injected fault its own code");
        $finish;
    end

    initial begin
        #200_000_000;
        $fatal(1, "DE0-CV diag watchdog: PC bus=%h SD init/busy/valid/error=%b%b%b%b LED=%h",
               dut.cpu_addr, dut.soc.sd_initialized, dut.soc.sd_busy, dut.soc.sd_sector_valid,
               dut.soc.sd_error, LEDR);
    end
endmodule
