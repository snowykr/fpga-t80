module tb_sdhc;
    timeunit 1ns;
    timeprecision 1ps;
    import sdhc_model_pkg::*;

    localparam integer INIT_DIV = 3;
    localparam integer READ_DIV = 2;
    localparam integer INIT_ATTEMPTS = 3;
    localparam integer R1_POLLS = 16;
    localparam integer TOKEN_POLLS = 4;
    localparam integer CLK_PERIOD = 10;

    logic clk = 1'b0;
    logic rst = 1'b1;
    logic spi_cs_n, spi_sck, spi_mosi, spi_miso;
    logic rd_valid = 1'b0;
    logic rd_ready;
    logic [31:0] rd_lba = '0;
    logic initialized, busy, sector_valid, error;
    logic [8:0] buf_addr = '0;
    logic [7:0] buf_data;
    init_case_t init_case;
    read_case_t read_case;
    logic [31:0] expected_lba;
    logic at_read_speed;
    integer accepted_reads;

    sdhc_reader #(
        .INIT_HALF_DIV(INIT_DIV), .READ_HALF_DIV(READ_DIV),
        .ACMD41_ATTEMPTS(INIT_ATTEMPTS), .TOKEN_BYTES(TOKEN_POLLS), .R1_POLLS(R1_POLLS)
    ) dut (
        .clk(clk), .rst(rst),
        .spi_cs_n(spi_cs_n), .spi_sck(spi_sck), .spi_mosi(spi_mosi), .spi_miso(spi_miso),
        .rd_valid(rd_valid), .rd_ready(rd_ready), .rd_lba(rd_lba),
        .initialized(initialized), .busy(busy), .sector_valid(sector_valid), .error(error),
        .buf_addr(buf_addr), .buf_data(buf_data)
    );

    sdhc_model #(
        .INIT_DIV(INIT_DIV), .READ_DIV(READ_DIV), .INIT_ATTEMPTS(INIT_ATTEMPTS),
        .TOKEN_POLLS(TOKEN_POLLS), .R1_POLLS(R1_POLLS), .CLK_PERIOD(CLK_PERIOD)
    ) card (
        .rst(rst),
        .spi_cs_n(spi_cs_n), .spi_sck(spi_sck), .spi_mosi(spi_mosi), .spi_miso(spi_miso),
        .expected_lba(expected_lba), .at_read_speed(at_read_speed),
        .init_case(init_case), .read_case(read_case)
    );

    always #(CLK_PERIOD/2) clk = ~clk;
    initial begin
        #1_000_000;
        $fatal(1, "SDHC watchdog: ready=%b busy=%b init=%b valid=%b error=%b",
               rd_ready, busy, initialized, sector_valid, error);
    end

    always @(posedge clk) if (!rst) begin
        if (rd_ready && (!initialized || busy)) $fatal(1, "Illegal rd_ready");
        if (sector_valid && (!initialized || busy || error)) $fatal(1, "Illegal sector_valid");
        if (rd_valid && rd_ready) accepted_reads = accepted_reads + 1;
    end

    task automatic check_init(input init_case_t scenario, input integer expected_frames,
                              input integer expected_attempts);
        @(negedge clk);
        rst = 1'b1;
        repeat (3) @(negedge clk);
        if ({rd_ready, initialized, busy, sector_valid, error, spi_cs_n, spi_sck, spi_mosi}
                !== 8'b00000101)
            $fatal(1, "Bad reset state");
        init_case = scenario;
        at_read_speed = 1'b0;
        accepted_reads = 0;
        rst = 1'b0;
        @(negedge clk);
        if ({rd_ready, initialized, busy, sector_valid, error} !== 5'b00100)
            $fatal(1, "Bad initialization start");
        while (busy !== 1'b0) @(negedge clk);
        if (scenario == INIT_OK) begin
            if ({rd_ready, initialized, sector_valid, error} !== 4'b1100)
                $fatal(1, "Successful init has wrong status");
        end else begin
            if ({rd_ready, initialized, sector_valid, error} !== 4'b0001)
                $fatal(1, "Init fault %0d was not rejected", scenario);
        end
        if (card.frames != expected_frames || card.attempts != expected_attempts ||
            card.high_clocks != 8 || spi_cs_n !== 1'b1 || spi_sck !== 1'b0)
            $fatal(1, "Init fault %0d: frames=%0d attempts=%0d trailing clocks=%0d",
                   scenario, card.frames, card.attempts, card.high_clocks);
    endtask

    task automatic check_read(input read_case_t scenario, input logic [31:0] block_number,
                              input integer count);
        logic success;
        success = (scenario == READ_OK);
        @(negedge clk);
        read_case = scenario;
        expected_lba = block_number;
        at_read_speed = 1'b1;
        rd_lba = block_number;
        rd_valid = 1'b1;
        @(posedge clk);
        if (rd_ready !== 1'b1) $fatal(1, "Request not accepted after init/read completion");
        @(negedge clk);
        rd_valid = 1'b0;
        rd_lba = ~block_number; // CMD17 must use the captured LBA.
        if ({rd_ready, initialized, busy, sector_valid, error} !== 5'b01100)
            $fatal(1, "Bad read start (valid/error must clear on acceptance)");
        while (busy !== 1'b0) @(negedge clk);
        if (card.read_commands != count || accepted_reads != count ||
            card.frames != 3 + 2 * INIT_ATTEMPTS + count ||
            card.high_clocks != 8 || spi_cs_n !== 1'b1 || spi_sck !== 1'b0)
            $fatal(1, "Read %0d changed init, reissued a command or omitted trailing clocks", scenario);
        if ({rd_ready, initialized, sector_valid, error} !== {2'b11, success, !success})
            $fatal(1, "Wrong completion for read case %0d", scenario);
        if (success) begin
            for (int i = 0; i < 512; i++) begin
                buf_addr = 9'(i);
                @(negedge clk); // Registered read: one clock of latency.
                if (sector_valid !== 1'b1 || buf_data !== card.payload(block_number, i))
                    $fatal(1, "LBA %h byte %0d: got %h expected %h",
                           block_number, i, buf_data, card.payload(block_number, i));
            end
        end
        repeat (2) @(negedge clk);
        if ({rd_ready, initialized, busy, sector_valid, error} !== {3'b110, success, !success})
            $fatal(1, "Read result did not persist while idle");
    endtask

    initial begin
        check_init(BAD_CMD0_R1, 1, 0);
        check_init(BAD_CMD8_R1, 2, 0);
        check_init(BAD_CMD8_ECHO, 2, 0);
        check_init(INIT_STUCK, 2 + 2 * INIT_ATTEMPTS, INIT_ATTEMPTS);
        check_init(BAD_OCR_POWER, 3 + 2 * INIT_ATTEMPTS, INIT_ATTEMPTS);
        check_init(BAD_OCR_CCS, 3 + 2 * INIT_ATTEMPTS, INIT_ATTEMPTS);
        check_init(BAD_OCR_VOLTAGE, 3 + 2 * INIT_ATTEMPTS, INIT_ATTEMPTS);
        check_init(INIT_OK, 3 + 2 * INIT_ATTEMPTS, INIT_ATTEMPTS);

        check_read(READ_OK,     32'h12345678, 1);
        check_read(NO_R1,       32'h89abcdef, 2);
        check_read(BAD_READ_R1, 32'h89abcdef, 3);
        check_read(NO_TOKEN,    32'h89abcdef, 4);
        check_read(BAD_TOKEN,   32'h89abcdef, 5);
        check_read(BAD_CRC,     32'h89abcdef, 6);
        check_read(READ_OK,     32'h89abcdef, 7);
        $display("PASS tb_sdhc: bounded init/read faults, read-only SPI, CRC and 512-byte retry");
        $finish;
    end
endmodule
