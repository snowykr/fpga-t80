module memory_system #(
    parameter ROM_FILE = "rom/boot.hex",
    parameter integer SD_INIT_HALF_DIV = 125,
    parameter integer SD_READ_HALF_DIV = 4
) (
    input  logic        clk,
    input  logic        rst,
    input  logic        req_valid,
    output logic        req_ready,
    input  logic        req_io, req_write,
    input  logic [15:0] req_addr,
    input  logic [7:0]  req_wdata,
    output logic        rsp_valid,
    input  logic        rsp_ready,
    output logic [7:0]  rsp_rdata,
    output logic        rsp_error,
    output logic [7:0]  leds,

    output logic        sdram_cke, sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n,
    output logic [12:0] sdram_addr,
    output logic [1:0]  sdram_ba, sdram_dqm,
    input  logic [15:0] sdram_dq_in,
    output logic [15:0] sdram_dq_out,
    output logic        sdram_dq_oe,
    output logic        spi_cs_n, spi_sck, spi_mosi,
    input  logic        spi_miso
);
    timeunit 1ns;
    timeprecision 1ps;

    logic sdram_req_valid, sdram_req_ready, sdram_req_write;
    logic [25:0] sdram_req_addr;
    logic [7:0] sdram_req_wdata, sdram_rsp_rdata;
    logic sdram_rsp_valid, sdram_rsp_ready;
    // Observed by benches only: sdram_req_ready already includes initialization.
    // verilator lint_off UNUSEDSIGNAL
    logic sdram_init_done;
    // verilator lint_on UNUSEDSIGNAL

    logic sd_rd_valid, sd_rd_ready;
    logic [31:0] sd_rd_lba;
    logic sd_initialized, sd_busy, sd_sector_valid, sd_error;
    logic [8:0] sd_buf_addr;
    logic [7:0] sd_buf_data;

    peripheral_bus #(.ROM_FILE(ROM_FILE)) fabric (.*);

    sdram_ctrl ram (
        .clk(clk), .rst(rst), .init_done(sdram_init_done),
        .req_valid(sdram_req_valid), .req_ready(sdram_req_ready), .req_write(sdram_req_write),
        .req_addr(sdram_req_addr), .req_wdata(sdram_req_wdata),
        .rsp_valid(sdram_rsp_valid), .rsp_ready(sdram_rsp_ready), .rsp_rdata(sdram_rsp_rdata),
        .sdram_cke(sdram_cke), .sdram_cs_n(sdram_cs_n), .sdram_ras_n(sdram_ras_n),
        .sdram_cas_n(sdram_cas_n), .sdram_we_n(sdram_we_n), .sdram_addr(sdram_addr),
        .sdram_ba(sdram_ba), .sdram_dqm(sdram_dqm), .sdram_dq_in(sdram_dq_in),
        .sdram_dq_out(sdram_dq_out), .sdram_dq_oe(sdram_dq_oe)
    );

    sdhc_reader #(.INIT_HALF_DIV(SD_INIT_HALF_DIV), .READ_HALF_DIV(SD_READ_HALF_DIV)) card_reader (
        .clk(clk), .rst(rst), .spi_cs_n(spi_cs_n), .spi_sck(spi_sck),
        .spi_mosi(spi_mosi), .spi_miso(spi_miso),
        .rd_valid(sd_rd_valid), .rd_ready(sd_rd_ready), .rd_lba(sd_rd_lba),
        .initialized(sd_initialized), .busy(sd_busy), .sector_valid(sd_sector_valid), .error(sd_error),
        .buf_addr(sd_buf_addr), .buf_data(sd_buf_data)
    );
endmodule
