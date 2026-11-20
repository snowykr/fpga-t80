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

    initial begin
        for (int i = 0; i < 4096; i++)
            rom[i] = 8'h00;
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

    always_ff @(posedge clk) begin
        if (ram_write)
            ram[req_addr[11:0]] <= req_wdata;

        if (rst) begin
            pending <= 1'b0;
            leds <= 8'h00;
        end else if (accept) begin
            // Capture the result and execute any side effect only on acceptance.
            // Neither live request pins nor response stalls can repeat the write.
            pending <= 1'b1;
            rsp_error <= 1'b0;
            rsp_rdata <= 8'h00;
            if (rom_selected && !req_write)
                rsp_rdata <= rom[req_addr[11:0]];
            else if (ram_selected) begin
                if (!req_write)
                    rsp_rdata <= ram[req_addr[11:0]];
            end else if (led_selected) begin
                if (led_write)
                    leds <= req_wdata;
                else
                    rsp_rdata <= leds;
            end else begin
                rsp_error <= 1'b1;
                rsp_rdata <= 8'hFF;
            end
        end else if (rsp_valid && rsp_ready) begin
            pending <= 1'b0;
        end
    end
endmodule
