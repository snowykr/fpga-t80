package sdhc_model_pkg;
    timeunit 1ns;
    timeprecision 1ps;

    typedef enum {
        INIT_OK = 0, BAD_CMD0_R1, BAD_CMD8_R1, BAD_CMD8_ECHO, INIT_STUCK,
        BAD_OCR_POWER, BAD_OCR_CCS, BAD_OCR_VOLTAGE
    } init_case_t;
    typedef enum {
        READ_OK = 0, NO_R1, BAD_READ_R1, NO_TOKEN, BAD_TOKEN, BAD_CRC
    } read_case_t;
endpackage

// A pin-level card, with no references to internal DUT state. It samples
// MOSI on rising SCK and drives MISO on falling SCK (ideal digital timing).
module sdhc_model #(
    parameter integer INIT_DIV = 3,
    parameter integer READ_DIV = 2,
    parameter integer INIT_ATTEMPTS = 3,
    parameter integer TOKEN_POLLS = 4,
    parameter integer R1_POLLS = 8,
    parameter integer CLK_PERIOD = 10 // ns
) (
    input  logic                     rst,
    input  logic                     spi_cs_n,
    input  logic                     spi_sck,
    input  logic                     spi_mosi,
    output logic                     spi_miso,
    input  logic [31:0]              expected_lba,
    input  logic                     at_read_speed,
    input  sdhc_model_pkg::init_case_t init_case,
    input  sdhc_model_pkg::read_case_t read_case
);
    timeunit 1ns;
    timeprecision 1ps;
    import sdhc_model_pkg::*;

    logic card_bit = 1'b1;
    logic [47:0] frame;
    logic [7:0] reply [0:R1_POLLS+TOKEN_POLLS+512+2-1];
    integer reply_bytes, selected_clocks, expected_selected_clocks;
    // Testbenches can inspect these counters hierarchically.
    integer high_clocks, frames, attempts, read_commands;
    logic [5:0] expected_cmd;
    time rose_at, fell_at;

    assign spi_miso = spi_cs_n ? 1'b1 : card_bit;

    function automatic logic [7:0] payload(input logic [31:0] block_number,
                                            input integer index);
        return 8'(index ^ (index >> 3) ^ (index >> 8)) ^
               block_number[31:24] ^ block_number[23:16] ^ block_number[15:8] ^ block_number[7:0];
    endfunction

    task automatic reset_card;
        frames = 0;
        attempts = 0;
        read_commands = 0;
        selected_clocks = 0;
        expected_selected_clocks = 0;
        reply_bytes = 0;
        high_clocks = 0;
        rose_at = 0;
        fell_at = 0;
        frame = '0;
        expected_cmd = 6'd0;
    endtask

    // An initially asserted reset need not produce a visible edge at time zero.
    initial reset_card();
    always @(posedge rst) reset_card();

    task automatic send(input logic [7:0] value);
        reply[reply_bytes] = value;
        reply_bytes = reply_bytes + 1;
    endtask

    task automatic expect_frame(input logic [7:0] head, input logic [31:0] arg,
                                input logic [7:0] crc_byte);
        if (frame !== {head, arg, crc_byte})
            $fatal(1, "Bad command frame: got %h expected %h", frame, {head, arg, crc_byte});
    endtask

    task automatic process_command;
        logic [31:0] ocr;
        logic [15:0] checksum;
        logic [7:0] value;
        frames = frames + 1;
        if (frame[47:46] !== 2'b01 || frame[45:40] !== expected_cmd)
            $fatal(1, "Unexpected command: frame %h, expected CMD%0d", frame, expected_cmd);
        expected_cmd = 6'd63; // No other command unless this card explicitly allows it.
        if (frame[45:40] != 6'd17)
            send(8'hff); // NCR delay before init R1.
        case (frame[45:40])
            6'd0: begin
                expect_frame(8'h40, 32'h00000000, 8'h95);
                send((init_case == BAD_CMD0_R1) ? 8'h05 : 8'h01);
                if (init_case != BAD_CMD0_R1) expected_cmd = 6'd8;
            end
            6'd8: begin
                expect_frame(8'h48, 32'h000001aa, 8'h87);
                send((init_case == BAD_CMD8_R1) ? 8'h05 : 8'h01);
                if (init_case != BAD_CMD8_R1) begin
                    send(8'h00);
                    send(8'h00);
                    send(8'h01);
                    send((init_case == BAD_CMD8_ECHO) ? 8'hab : 8'haa);
                    if (init_case != BAD_CMD8_ECHO) expected_cmd = 6'd55;
                end
            end
            6'd55: begin
                expect_frame(8'h77, 32'h00000000, 8'hff);
                send(8'h01);
                expected_cmd = 6'd41;
            end
            6'd41: begin
                expect_frame(8'h69, 32'h40000000, 8'hff);
                attempts = attempts + 1;
                if (attempts < INIT_ATTEMPTS) begin
                    send(8'h01);
                    expected_cmd = 6'd55;
                end else if (init_case == INIT_STUCK) begin
                    send(8'h01);
                end else begin
                    send(8'h00);
                    expected_cmd = 6'd58;
                end
            end
            6'd58: begin
                expect_frame(8'h7a, 32'h00000000, 8'hff);
                ocr = 32'hc0100000; // Powered up, CCS=1, 3.2–3.3 V supported.
                case (init_case)
                    BAD_OCR_POWER:   ocr[31] = 1'b0;
                    BAD_OCR_CCS:     ocr[30] = 1'b0;
                    BAD_OCR_VOLTAGE: ocr[23:15] = 9'b000000001; // Only 2.7–2.8 V.
                    default: ;
                endcase
                send(8'h00);
                for (int i = 3; i >= 0; i--) send(ocr[8*i +: 8]);
                if (init_case == INIT_OK) expected_cmd = 6'd17;
            end
            6'd17: begin
                expect_frame(8'h51, expected_lba, 8'hff);
                read_commands = read_commands + 1;
                expected_cmd = 6'd17;
                // Success/explicit failures respond on the final allowed R1 poll.
                repeat (R1_POLLS-1) send(8'hff);
                case (read_case)
                    NO_R1:       send(8'hff);
                    BAD_READ_R1: send(8'h04);
                    default: begin
                        send(8'h00);
                        if (read_case == BAD_TOKEN) begin
                            send(8'h0b); // Error token must abort immediately.
                        end else begin
                            repeat (TOKEN_POLLS-1) send(8'hff);
                            if (read_case == NO_TOKEN) begin
                                send(8'hff);
                            end else begin
                                send(8'hfe);
                                checksum = '0;
                                for (int i = 0; i < 512; i++) begin
                                    value = payload(frame[39:8], i);
                                    send(value);
                                    checksum = checksum ^ {value, 8'h00};
                                    repeat (8)
                                        checksum = (checksum << 1) ^ (checksum[15] ? 16'h1021 : 16'h0000);
                                end
                                send(checksum[15:8]);
                                send(checksum[7:0] ^ ((read_case == BAD_CRC) ? 8'h01 : 8'h00));
                            end
                        end
                    end
                endcase
            end
            default: $fatal(1, "Command not in read-only SPI allowlist: %h", frame);
        endcase
        expected_selected_clocks = 48 + 8 * reply_bytes;
    endtask

    always @(spi_cs_n) if (!rst) begin
        if (spi_sck !== 1'b0) $fatal(1, "CS changed while SCK was not idle low");
        if (spi_cs_n) begin
            if (selected_clocks != expected_selected_clocks)
                $fatal(1, "Wrong clocks with CS low for frame %h: got %0d expected %0d",
                       frame, selected_clocks, expected_selected_clocks);
            high_clocks = 0;
        end else begin
            if (high_clocks != ((frames == 0) ? 80 : 8))
                $fatal(1, "Wrong startup/trailing clocks before command: %0d", high_clocks);
            selected_clocks = 0;
            expected_selected_clocks = 48;
            reply_bytes = 0;
            frame = '0;
        end
    end

    always @(posedge spi_sck) if (!rst) begin
        rose_at = $time;
        if (fell_at != 0 && rose_at - fell_at < CLK_PERIOD * (at_read_speed ? READ_DIV : INIT_DIV))
            $fatal(1, "SPI low half-period too short");
        if (spi_cs_n) begin
            high_clocks = high_clocks + 1;
            if (spi_mosi !== 1'b1) $fatal(1, "MOSI not high on a deselected clock");
        end else begin
            selected_clocks = selected_clocks + 1;
            if (selected_clocks <= 48) begin
                frame = {frame[46:0], spi_mosi};
                if (selected_clocks == 48) process_command();
            end else if (spi_mosi !== 1'b1) begin
                $fatal(1, "MOSI not high when clocking out card bytes");
            end
        end
    end

    always @(negedge spi_sck) if (!rst) begin
        fell_at = $time;
        if (fell_at - rose_at != CLK_PERIOD * (at_read_speed ? READ_DIV : INIT_DIV))
            $fatal(1, "Wrong SPI high half-period");
    end

    always @(negedge spi_sck or posedge spi_cs_n or posedge rst) begin : card_drive
        integer offset;
        offset = selected_clocks - 48;
        if (rst || spi_cs_n || offset < 0 || offset >= 8 * reply_bytes)
            card_bit = 1'b1;
        else
            card_bit = reply[offset / 8][7 - (offset % 8)];
    end
endmodule
