module boot_fabric #(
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
    output logic [7:0]  leds
);
    timeunit 1ns;
    timeprecision 1ps;

    logic [7:0] rom [0:4095];
    logic [7:0] ram [0:4095];
    logic       pending;
    logic       accept;
    logic       decode_known;
    logic       rom_selected, ram_selected, led_selected;
    logic       ram_write, led_write;
    // The response byte comes from one of three registers, all loaded only on
    // acceptance: the ROM and RAM read registers (block-RAM output registers)
    // or a small register for 00/FF/LED results.
    typedef enum logic [1:0] {RSP_FIXED, RSP_ROM, RSP_RAM} rsp_src_t;
    rsp_src_t   rsp_src;
    logic [7:0] rom_q, ram_q, fixed_q;

    // Synthesis leaves ROM words that the image does not set at zero. The
    // simulation-only loop gives the same contents instead of X. Keeping the
    // loop out of synthesis avoids tools that apply it after $readmemh.
    initial begin
`ifndef SYNTHESIS
        for (int i = 0; i < 4096; i++)
            rom[i] = 8'h00;
`endif
        $readmemh(ROM_FILE, rom);
    end

    assign req_ready = !rst && !pending;
    assign rsp_valid = !rst && pending;
    assign accept = req_valid && req_ready;

    // In simulation, fail closed even on X/Z bits outside a target's decode mask.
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

    assign rom_selected = decode_known && !req_io && (req_addr[15:12] == 4'h0);
    assign ram_selected = decode_known && !req_io && (req_addr[15:12] == 4'h1);
    assign led_selected = decode_known &&  req_io && (req_addr[7:0] == 8'h00);
    assign ram_write = accept && ram_selected && req_write;
    assign led_write = accept && led_selected && req_write;

    // Synchronous reads with a plain enable and no reset or bypass mux, so each
    // array can use a block RAM read port. Reads never coincide with a write.
    always_ff @(posedge clk) begin
        if (accept && !req_write)
            rom_q <= rom[req_addr[11:0]];
    end

    always_ff @(posedge clk) begin
        if (ram_write)
            ram[req_addr[11:0]] <= req_wdata;
        if (accept && !req_write)
            ram_q <= ram[req_addr[11:0]];
    end

    // Every mux input is a register that changes only on an accept edge, and no
    // accept can occur while a response is pending, so rsp_rdata stays stable.
    always_comb begin
        case (rsp_src)
            RSP_ROM: rsp_rdata = rom_q;
            RSP_RAM: rsp_rdata = ram_q;
            default: rsp_rdata = fixed_q;
        endcase
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            pending <= 1'b0;
            leds <= 8'h00;
        end else if (accept) begin
            // Capture the result and execute any side effect only on acceptance.
            // Neither live request pins nor response stalls can repeat the write.
            pending <= 1'b1;
            rsp_error <= 1'b0;
            rsp_src <= RSP_FIXED;
            fixed_q <= 8'h00;
            if (rom_selected && !req_write)
                rsp_src <= RSP_ROM;
            else if (ram_selected) begin
                if (!req_write)
                    rsp_src <= RSP_RAM;
            end else if (led_selected) begin
                if (led_write)
                    leds <= req_wdata;
                else
                    fixed_q <= leds;
            end else begin
                rsp_error <= 1'b1;
                fixed_q <= 8'hFF;
            end
        end else if (rsp_valid && rsp_ready) begin
            pending <= 1'b0;
        end
    end
endmodule
