module sdhc_reader #(
    // Positive half-periods in clk cycles. At 50 MHz: 200 kHz during init
    // and 6.25 MHz for reads (maximum SCK; idle gaps between bytes only slow it).
    parameter integer INIT_HALF_DIV = 125,
    parameter integer READ_HALF_DIV = 4,
    parameter integer ACMD41_ATTEMPTS = 2048,
    // Bytes polled for R1 after a command. Sixteen covers a card that sends
    // the maximum eight filler bytes first, however that limit is counted.
    parameter integer R1_POLLS = 16,
    parameter integer TOKEN_BYTES = 131072
) (
    input  logic        clk,
    input  logic        rst,
    output logic        spi_cs_n,
    output logic        spi_sck,
    output logic        spi_mosi,
    input  logic        spi_miso,

    input  logic        rd_valid,
    output logic        rd_ready,
    input  logic [31:0] rd_lba,
    output logic        initialized,
    output logic        busy,
    output logic        sector_valid,
    output logic        error,
    input  logic [8:0]  buf_addr,
    output logic [7:0]  buf_data
);
    timeunit 1ns;
    timeprecision 1ps;

    // All parameters are >= 1. TOKEN_BYTES is the number of polls after a
    // successful CMD17 R1.
    localparam integer MAX_DIV = (INIT_HALF_DIV > READ_HALF_DIV) ? INIT_HALF_DIV : READ_HALF_DIV;
    localparam integer DIV_W = (MAX_DIV > 1) ? $clog2(MAX_DIV) : 1;
    localparam integer ATTEMPT_W = (ACMD41_ATTEMPTS > 1) ? $clog2(ACMD41_ATTEMPTS) : 1;
    localparam integer MAX_POLLS = (TOKEN_BYTES > R1_POLLS) ? TOKEN_BYTES : R1_POLLS;
    localparam integer POLL_W = (MAX_POLLS > 1) ? $clog2(MAX_POLLS) : 1;
    localparam logic [POLL_W-1:0] LAST_R1_POLL = POLL_W'(R1_POLLS - 1);
    localparam logic [POLL_W-1:0] LAST_TOKEN_POLL = POLL_W'(TOKEN_BYTES - 1);
    localparam logic [ATTEMPT_W-1:0] LAST_ATTEMPT = ATTEMPT_W'(ACMD41_ATTEMPTS - 1);
    localparam logic [DIV_W-1:0] INIT_DIV_RELOAD = DIV_W'(INIT_HALF_DIV - 1);
    localparam logic [DIV_W-1:0] READ_DIV_RELOAD = DIV_W'(READ_HALF_DIV - 1);

    typedef enum logic [3:0] {
        ST_STARTUP, ST_SELECT, ST_SEND, ST_R1, ST_EXT, ST_TOKEN, ST_DATA,
        ST_CRC_HI, ST_CRC_LO, ST_RELEASE, ST_TRAIL, ST_READY, ST_INIT_FAILED
    } state_t;
    typedef enum logic [2:0] {
        CMD_RESET, CMD_IF_COND, CMD_APP, CMD_OP_COND, CMD_OCR, CMD_READ
    } command_t;
    state_t state, after_trail;
    command_t command;

    logic [7:0] sector [0:511];
    logic [8:0] data_index;
    logic [31:0] lba;
    logic [15:0] crc;
    logic [7:0] card_crc_hi;
    logic read_ok;

    logic [47:0] command_frame;
    logic [23:0] ext_response; // Only the first three bytes need storing.
    // Bits 29:24 of R3/R7 are not examined.
    // verilator lint_off UNUSEDSIGNAL
    logic [31:0] ext_with_byte;
    // verilator lint_on UNUSEDSIGNAL
    logic [3:0] startup_index;
    logic [2:0] command_index;
    logic [1:0] ext_index;
    logic [ATTEMPT_W-1:0] attempt;
    logic [POLL_W-1:0] poll_index;

    logic transfer, shifting, byte_done;
    logic [7:0] tx_byte, rx_byte;
    logic [6:0] tx_shift;
    logic [2:0] bit_index;
    logic [DIV_W-1:0] div_count, div_reload;

    function automatic logic [15:0] crc16_next(input logic [15:0] previous,
                                               input logic [7:0] data);
        logic [15:0] value;
        value = previous;
        for (int i = 7; i >= 0; i--)
            value = {value[14:0], 1'b0} ^ ((value[15] ^ data[i]) ? 16'h1021 : 16'h0000);
        return value;
    endfunction

    // Requests are accepted once on rd_valid && rd_ready. A completed sector
    // stays valid until the next acceptance or reset. The buffer read is
    // registered so the array can use a block RAM: buf_data shows the byte
    // at the buf_addr sampled on the previous clock edge.
    // Errors stick until reset (init error) or next acceptance (read error).
    // To retry CMD17, reissue a request once ready; the card stays initialized.
    assign rd_ready = !rst && (state == ST_READY);
    assign busy = !rst && (state != ST_READY) && (state != ST_INIT_FAILED);
    assign ext_with_byte = {ext_response, rx_byte};
    assign div_reload = initialized ? READ_DIV_RELOAD : INIT_DIV_RELOAD;

    assign transfer = (state == ST_STARTUP) || (state == ST_SEND) ||
                      (state == ST_R1) || (state == ST_EXT) || (state == ST_TOKEN) ||
                      (state == ST_DATA) || (state == ST_CRC_HI) ||
                      (state == ST_CRC_LO) || (state == ST_TRAIL);
    assign tx_byte = (state == ST_SEND) ? command_frame[47:40] : 8'hff;

    // SPI mode 0, MSB first: prepare MOSI with SCK low, sample MISO on the
    // rising transition, then update MOSI on falling transitions. Finish
    // each byte with SCK low before handing it back to the controller.
    always_ff @(posedge clk) begin
        if (rst) begin
            spi_sck <= 1'b0;
            spi_mosi <= 1'b1;
            shifting <= 1'b0;
            byte_done <= 1'b0;
            tx_shift <= '0;
            rx_byte <= '0;
            bit_index <= '0;
            div_count <= '0;
        end else begin
            byte_done <= 1'b0;
            if (!shifting) begin
                if (transfer && !byte_done) begin
                    shifting <= 1'b1;
                    div_count <= div_reload;
                    bit_index <= 3'd7;
                    spi_mosi <= tx_byte[7];
                    tx_shift <= tx_byte[6:0];
                end else if (!transfer) begin
                    spi_mosi <= 1'b1;
                end
            end else if (div_count != 0) begin
                div_count <= div_count - 1'b1;
            end else begin
                div_count <= div_reload;
                spi_sck <= !spi_sck;
                if (!spi_sck) begin
                    rx_byte <= {rx_byte[6:0], spi_miso};
                end else if (bit_index == 0) begin
                    shifting <= 1'b0;
                    byte_done <= 1'b1;
                end else begin
                    bit_index <= bit_index - 1'b1;
                    spi_mosi <= tx_shift[6];
                    tx_shift <= {tx_shift[5:0], 1'b1};
                end
            end
        end
    end

    always_ff @(posedge clk) begin
        if (!rst && (state == ST_DATA) && byte_done)
            sector[data_index] <= rx_byte;
    end

    // Registered read: buf_data reflects buf_addr from the previous edge.
    always_ff @(posedge clk)
        buf_data <= sector[buf_addr];

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= ST_STARTUP;
            after_trail <= ST_INIT_FAILED;
            command <= CMD_RESET;
            spi_cs_n <= 1'b1;
            initialized <= 1'b0;
            sector_valid <= 1'b0;
            error <= 1'b0;
            startup_index <= '0;
            command_index <= '0;
            ext_index <= '0;
            attempt <= '0;
            poll_index <= '0;
            data_index <= '0;
            lba <= '0;
            crc <= '0;
            card_crc_hi <= '0;
            read_ok <= 1'b0;
            command_frame <= '0;
            ext_response <= '0;
        end else begin
            case (state)
                ST_STARTUP: if (byte_done) begin
                    // Ten all-ones bytes: 80 startup clocks with CS high.
                    if (startup_index == 4'd9)
                        state <= ST_SELECT;
                    else
                        startup_index <= startup_index + 1'b1;
                end

                ST_SELECT: begin
                    spi_cs_n <= 1'b0;
                    command_index <= '0;
                    poll_index <= '0;
                    read_ok <= 1'b0;
                    if (command == CMD_READ)
                        after_trail <= ST_READY;
                    else
                        after_trail <= ST_INIT_FAILED;
                    // Only CMD0/CMD8 need a computed command CRC in default
                    // SPI mode. The other frames use a dummy CRC with end bit 1.
                    case (command)
                        CMD_RESET:   command_frame <= {8'h40, 32'h00000000, 8'h95};
                        CMD_IF_COND: command_frame <= {8'h48, 32'h000001aa, 8'h87};
                        CMD_APP:     command_frame <= {8'h77, 32'h00000000, 8'hff};
                        CMD_OP_COND: command_frame <= {8'h69, 32'h40000000, 8'hff};
                        CMD_OCR:     command_frame <= {8'h7a, 32'h00000000, 8'hff};
                        CMD_READ:    command_frame <= {8'h51, lba, 8'hff};
                        default:     command_frame <= '1;
                    endcase
                    state <= ST_SEND;
                end

                ST_SEND: if (byte_done) begin
                    command_frame <= {command_frame[39:0], 8'hff};
                    if (command_index == 3'd5)
                        state <= ST_R1;
                    else
                        command_index <= command_index + 1'b1;
                end

                ST_R1: if (byte_done) begin
                    if (rx_byte[7]) begin
                        if (poll_index == LAST_R1_POLL)
                            state <= ST_RELEASE;
                        else
                            poll_index <= poll_index + 1'b1;
                    end else begin
                        state <= ST_RELEASE; // Any unexpected R1 fails.
                        case (command)
                            CMD_RESET: if (rx_byte == 8'h01) begin
                                command <= CMD_IF_COND;
                                after_trail <= ST_SELECT;
                            end
                            CMD_IF_COND, CMD_OCR:
                                if (rx_byte == ((command == CMD_IF_COND) ? 8'h01 : 8'h00)) begin
                                    ext_index <= '0;
                                    state <= ST_EXT;
                                end
                            CMD_APP: if (rx_byte == 8'h01) begin
                                command <= CMD_OP_COND;
                                after_trail <= ST_SELECT;
                            end
                            CMD_OP_COND: begin
                                if (rx_byte == 8'h00) begin
                                    command <= CMD_OCR;
                                    after_trail <= ST_SELECT;
                                end else if ((rx_byte == 8'h01) && (attempt != LAST_ATTEMPT)) begin
                                    attempt <= attempt + 1'b1;
                                    command <= CMD_APP;
                                    after_trail <= ST_SELECT;
                                end
                            end
                            CMD_READ: if (rx_byte == 8'h00) begin
                                poll_index <= '0;
                                state <= ST_TOKEN;
                            end
                            default: ;
                        endcase
                    end
                end

                ST_EXT: if (byte_done) begin
                    ext_response <= ext_with_byte[23:0];
                    ext_index <= ext_index + 1'b1;
                    if (ext_index == 2'd3) begin
                        state <= ST_RELEASE;
                        // R7: only voltage accepted [11:8] and the check
                        // pattern [7:0] are the host's to verify.
                        if ((command == CMD_IF_COND) && (ext_with_byte[11:0] == 12'h1aa)) begin
                            command <= CMD_APP;
                            after_trail <= ST_SELECT;
                        end else if ((command == CMD_OCR) && (&ext_with_byte[31:30]) &&
                                     (|ext_with_byte[21:20])) begin
                            // Power-up complete, block addressing, and at least
                            // one OCR voltage window bordering nominal 3.3 V.
                            after_trail <= ST_READY;
                        end
                    end
                end

                ST_TOKEN: if (byte_done) begin
                    if (rx_byte == 8'hfe) begin
                        data_index <= '0;
                        crc <= '0;
                        state <= ST_DATA;
                    end else if ((rx_byte != 8'hff) || (poll_index == LAST_TOKEN_POLL)) begin
                        state <= ST_RELEASE;
                    end else begin
                        poll_index <= poll_index + 1'b1;
                    end
                end

                ST_DATA: if (byte_done) begin
                    crc <= crc16_next(crc, rx_byte);
                    if (data_index == 9'd511)
                        state <= ST_CRC_HI;
                    else
                        data_index <= data_index + 1'b1;
                end

                ST_CRC_HI: if (byte_done) begin
                    card_crc_hi <= rx_byte;
                    state <= ST_CRC_LO;
                end

                ST_CRC_LO: if (byte_done) begin
                    // SD data CRC-16: polynomial 0x1021, initial value zero.
                    read_ok <= (crc == {card_crc_hi, rx_byte});
                    state <= ST_RELEASE;
                end

                ST_RELEASE: begin
                    spi_cs_n <= 1'b1;
                    state <= ST_TRAIL;
                end

                ST_TRAIL: if (byte_done) begin
                    // Clock one all-ones byte with CS high even on failure.
                    state <= after_trail;
                    if (after_trail == ST_INIT_FAILED) begin
                        error <= 1'b1;
                    end else if (after_trail == ST_READY) begin
                        if (initialized) begin
                            sector_valid <= read_ok;
                            error <= !read_ok;
                        end else begin
                            initialized <= 1'b1;
                        end
                    end
                end

                ST_READY: if (rd_valid && rd_ready) begin
                    lba <= rd_lba; // SDHC CMD17 uses an unscaled 512-byte block address.
                    command <= CMD_READ;
                    sector_valid <= 1'b0;
                    error <= 1'b0;
                    state <= ST_SELECT;
                end

                ST_INIT_FAILED: ; // Unsupported card or exhausted initialization; reset to retry.
                default: state <= ST_INIT_FAILED;
            endcase
        end
    end
endmodule
