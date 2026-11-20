module peripheral_bus #(
    parameter ROM_FILE = "rom/boot.hex"
) (
    input  logic        clk,
    input  logic        rst,

    input  logic        req_valid,
    output logic        req_ready,
    input  logic        req_io,
    input  logic        req_write,
    input  logic [15:0] req_addr,
    input  logic [7:0]  req_wdata,
    output logic        rsp_valid,
    input  logic        rsp_ready,
    output logic [7:0]  rsp_rdata,
    output logic        rsp_error,
    output logic [7:0]  leds,

    output logic        sdram_req_valid,
    input  logic        sdram_req_ready,
    output logic        sdram_req_write,
    output logic [25:0] sdram_req_addr,
    output logic [7:0]  sdram_req_wdata,
    input  logic        sdram_rsp_valid,
    output logic        sdram_rsp_ready,
    input  logic [7:0]  sdram_rsp_rdata,

    output logic        sd_rd_valid,
    input  logic        sd_rd_ready,
    output logic [31:0] sd_rd_lba,
    input  logic        sd_initialized,
    input  logic        sd_busy,
    input  logic        sd_sector_valid,
    input  logic        sd_error,
    output logic [8:0]  sd_buf_addr,
    input  logic [7:0]  sd_buf_data
);
    timeunit 1ns;
    timeprecision 1ps;

    localparam logic [7:0] SD_CONTROL = 8'h10;
    localparam logic [7:0] SD_LBA_FIRST = 8'h11;
    localparam logic [7:0] SD_DATA = 8'h15;

    typedef enum logic [1:0] {IDLE, BOOT, SDRAM, SD} owner_t;
    owner_t owner;
    logic decode_known, select_sdram, select_sd, accept;
    logic boot_req_ready, boot_rsp_valid, boot_rsp_ready, boot_rsp_error;
    logic [7:0] boot_rsp_rdata;
    logic [7:0] sd_rsp_rdata;
    logic sd_rsp_error;
    logic [7:0] io_port;
    logic [1:0] lba_byte;

    // Let boot_fabric reject unknown decode inputs, even on ignored I/O bits.
`ifdef SYNTHESIS
    assign decode_known = 1'b1;
`else
    always_comb begin
        case (^{req_io, req_write, req_addr})
            1'b0, 1'b1: decode_known = 1'b1;
            default:    decode_known = 1'b0;
        endcase
    end
`endif

    // Upper memory maps to the first 32 KiB of SDRAM. I/O uses the low byte.
    assign io_port = req_addr[7:0];
    assign select_sdram = decode_known && !req_io && req_addr[15];
    assign select_sd = decode_known && req_io && (io_port >= SD_CONTROL) && (io_port <= SD_DATA);
    assign req_ready = !rst && (owner == IDLE) &&
                       (select_sdram ? sdram_req_ready : (select_sd || boot_req_ready));
    assign accept = req_valid && req_ready;

    boot_fabric #(.ROM_FILE(ROM_FILE)) boot (
        .clk(clk), .rst(rst),
        .req_valid(accept && !select_sdram && !select_sd), .req_ready(boot_req_ready),
        .req_io(req_io), .req_write(req_write), .req_addr(req_addr), .req_wdata(req_wdata),
        .rsp_valid(boot_rsp_valid), .rsp_ready(boot_rsp_ready),
        .rsp_rdata(boot_rsp_rdata), .rsp_error(boot_rsp_error), .leds(leds)
    );

    assign sdram_req_valid = !rst && (owner == IDLE) && req_valid && select_sdram;
    assign sdram_req_write = req_write;
    assign sdram_req_addr = {11'b0, req_addr[14:0]};
    assign sdram_req_wdata = req_wdata;

    // This is a nonblocking command port: anything other than 01 or a command
    // issued while the reader is not ready returns FF/error and does not start it.
    always_comb begin
        sd_rd_valid = 1'b0;
        if (accept && select_sd && req_write && (io_port == SD_CONTROL) &&
            (req_wdata == 8'h01) && sd_rd_ready)
            sd_rd_valid = 1'b1;
    end
    assign lba_byte = 2'(io_port - SD_LBA_FIRST);

    assign boot_rsp_ready = !rst && (owner == BOOT) && rsp_ready;
    assign sdram_rsp_ready = !rst && (owner == SDRAM) && rsp_ready;

    // Use the same reset for this fabric and both endpoints: reset discards an
    // outstanding response, but doesn't roll back already accepted writes.
    always_comb begin
        rsp_valid = 1'b0;
        rsp_rdata = 8'h00;
        rsp_error = 1'b0;
        if (!rst) begin
            case (owner)
                BOOT:  {rsp_valid, rsp_error, rsp_rdata} = {boot_rsp_valid, boot_rsp_error, boot_rsp_rdata};
                SDRAM: {rsp_valid, rsp_error, rsp_rdata} = {sdram_rsp_valid, 1'b0, sdram_rsp_rdata};
                SD:    {rsp_valid, rsp_error, rsp_rdata} = {1'b1, sd_rsp_error, sd_rsp_rdata};
                default: ;
            endcase
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            owner <= IDLE;
            sd_rd_lba <= '0;
            sd_buf_addr <= '0;
        end else if (accept) begin
            if (select_sdram)
                owner <= SDRAM;
            else if (!select_sd)
                owner <= BOOT;
            else begin
                owner <= SD;
                sd_rsp_rdata <= 8'h00;
                sd_rsp_error <= 1'b0;
                case (io_port)
                    SD_CONTROL: begin
                        if (!req_write)
                            sd_rsp_rdata <= {4'b0, sd_error, sd_sector_valid, sd_busy, sd_initialized};
                        else if (sd_rd_valid)
                            sd_buf_addr <= '0;
                        else begin
                            sd_rsp_rdata <= 8'hff;
                            sd_rsp_error <= 1'b1;
                        end
                    end
                    SD_DATA: begin
                        if (!req_write && sd_sector_valid) begin
                            sd_rsp_rdata <= sd_buf_data;
                            sd_buf_addr <= sd_buf_addr + 1'b1; // Wraps after byte 511.
                        end else begin
                            sd_rsp_rdata <= 8'hff;
                            sd_rsp_error <= 1'b1;
                        end
                    end
                    default: begin // 11..14: least significant LBA byte first
                        if (req_write)
                            sd_rd_lba[lba_byte*8 +: 8] <= req_wdata;
                        else
                            sd_rsp_rdata <= sd_rd_lba[lba_byte*8 +: 8];
                    end
                endcase
            end
        end else if (rsp_valid && rsp_ready)
            owner <= IDLE;
    end
endmodule
