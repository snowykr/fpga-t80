`timescale 1ns/1ps

module tb_boot;
    logic clk = 1'b0;
    logic rst = 1'b1;
    logic req_valid = 1'b0;
    logic req_ready;
    logic req_io = 1'b0;
    logic req_write = 1'b0;
    logic [15:0] req_addr = '0;
    logic [7:0] req_wdata = '0;
    logic rsp_valid;
    logic rsp_ready = 1'b1;
    logic [7:0] rsp_rdata;
    logic rsp_error;
    logic [7:0] leds;

    boot_fabric dut (
        .clk(clk), .rst(rst),
        .req_valid(req_valid), .req_ready(req_ready),
        .req_io(req_io), .req_write(req_write),
        .req_addr(req_addr), .req_wdata(req_wdata),
        .rsp_valid(rsp_valid), .rsp_ready(rsp_ready),
        .rsp_rdata(rsp_rdata), .rsp_error(rsp_error), .leds(leds)
    );

    always #5 clk = ~clk;

    typedef enum logic [1:0] {NO_WRITE, RAM_WRITE, LED_WRITE} write_target_t;
    write_target_t expected_target = NO_WRITE;
    logic [7:0] expected_data;
    logic expected_error;

    logic pending = 1'b0;
    logic [15:0] pending_addr;
    logic [7:0] pending_data;
    logic pending_error;
    logic [7:0] last_response;
    int accepts = 0;
    int completions = 0;
    int discards = 0;
    int ram_enables = 0;
    int led_enables = 0;

    // Sample handshakes and write enables before the DUT's sequential updates.
    // The stimulus changes inputs only at falling edges.
    always @(posedge clk) begin : scoreboard
        logic accepted;
        accepted = req_valid && (req_ready === 1'b1);

        if (dut.ram_write === 1'b1) ram_enables = ram_enables + 1;
        if (dut.led_write === 1'b1) led_enables = led_enables + 1;
        if (dut.ram_write !== (!rst && accepted && expected_target == RAM_WRITE) ||
            dut.led_write !== (!rst && accepted && expected_target == LED_WRITE))
            $fatal(1, "Unexpected write enable: rst=%b accept=%b io=%b wr=%b addr=%h ram=%b led=%b",
                   rst, accepted, req_io, req_write, req_addr, dut.ram_write, dut.led_write);

        if (rst) begin
            if ({req_ready, rsp_valid} !== 2'b00)
                $fatal(1, "Reset did not mask both handshakes");
            if (pending) discards = discards + 1;
            pending = 1'b0;
        end else begin
            if (rsp_valid !== pending)
                $fatal(1, "rsp_valid=%b, expected %b (outstanding addr=%h)",
                       rsp_valid, pending, pending_addr);
            if (pending) begin
                if (req_ready !== 1'b0)
                    $fatal(1, "req_ready asserted with a response pending (rsp_ready=%b)",
                           rsp_ready);
                if ({rsp_error, rsp_rdata} !== {pending_error, pending_data})
                    $fatal(1, "Response for %h: expected err/data %b/%h, got %b/%h",
                           pending_addr, pending_error, pending_data, rsp_error, rsp_rdata);
                if (rsp_ready) begin
                    completions = completions + 1;
                    last_response = rsp_rdata;
                    pending = 1'b0;
                end
            end
            if (accepted) begin
                accepts = accepts + 1;
                pending = 1'b1;
                pending_addr = req_addr;
                pending_data = expected_data;
                pending_error = expected_error;
            end
        end
        if (accepts != completions + discards + (pending ? 1 : 0))
            $fatal(1, "Transaction accounting mismatch");
    end

    // Call at a negedge; leave the request unchanged until it is accepted.
    task automatic present(input logic io, input logic wr, input logic [15:0] addr,
                           input logic [7:0] wdata, input logic [7:0] rdata,
                           input logic error, input write_target_t target);
        req_valid = 1'b1;
        req_io = io;
        req_write = wr;
        req_addr = addr;
        req_wdata = wdata;
        expected_data = rdata;
        expected_error = error;
        expected_target = target;
    endtask

    task automatic accept_next;
        @(posedge clk);
        if (req_ready !== 1'b1 || rsp_valid !== 1'b0)
            $fatal(1, "Request for %h was not accepted from idle", req_addr);
    endtask

    task automatic retire_next;
        @(posedge clk);
        if ({rsp_valid, rsp_ready} !== 2'b11)
            $fatal(1, "Response did not transfer on the expected edge");
        #1; // Let the DUT and scoreboard settle before inspecting results.
    endtask

    task automatic transact(input logic io, input logic wr, input logic [15:0] addr,
                            input logic [7:0] wdata, input logic [7:0] rdata,
                            input logic error, input write_target_t target);
        @(negedge clk);
        rsp_ready = 1'b1;
        present(io, wr, addr, wdata, rdata, error, target);
        accept_next();
        @(negedge clk);
        req_valid = 1'b0;
        retire_next();
    endtask

    task automatic read_byte(input logic io, input logic [15:0] addr,
                             input logic [7:0] data);
        transact(io, 1'b0, addr, 8'h00, data, 1'b0, NO_WRITE);
    endtask

    task automatic write_byte(input logic io, input logic [15:0] addr,
                              input logic [7:0] data, input write_target_t target);
        transact(io, 1'b1, addr, data, 8'h00, 1'b0, target);
    endtask

    task automatic reject_access(input logic io, input logic wr, input logic [15:0] addr);
        transact(io, wr, addr, 8'he7, 8'hff, 1'b1, NO_WRITE);
    endtask

    task automatic check_leds(input logic [7:0] expected);
        if (leds !== expected)
            $fatal(1, "LEDs: expected %h, got %h", expected, leds);
    endtask

    initial begin : stimulus
        logic [7:0] accumulator;
        logic [15:0] operand_addr;

        @(posedge clk);
        #1;
        check_leds(8'h00);
        @(negedge clk);
        rst = 1'b0;

        read_byte(1'b1, 16'h0000, 8'h00);
        read_byte(1'b0, 16'h0000, 8'h3e);
        read_byte(1'b0, 16'h000b, 8'h00);
        read_byte(1'b0, 16'h0800, 8'h00);
        read_byte(1'b0, 16'h0fff, 8'h00);
        reject_access(1'b0, 1'b1, 16'h0000);
        reject_access(1'b0, 1'b1, 16'h0fff);
        read_byte(1'b0, 16'h0000, 8'h3e);
        read_byte(1'b0, 16'h0fff, 8'h00);

        // Two writes to the same address on consecutive legal accept edges.
        // The second write is queued through retirement without dropping valid.
        @(negedge clk);
        present(1'b0, 1'b1, 16'h1000, 8'h5a, 8'h00, 1'b0, RAM_WRITE);
        accept_next();
        @(negedge clk);
        present(1'b0, 1'b1, 16'h1000, 8'hd6, 8'h00, 1'b0, RAM_WRITE);
        retire_next();
        accept_next();
        @(negedge clk);
        req_valid = 1'b0;
        retire_next();
        write_byte(1'b0, 16'h1fff, 8'h83, RAM_WRITE);
        read_byte(1'b0, 16'h1000, 8'hd6);
        read_byte(1'b0, 16'h1fff, 8'h83);
        check_leds(8'h00);
        reject_access(1'b0, 1'b0, 16'h2000);
        reject_access(1'b0, 1'b1, 16'h2000);
        reject_access(1'b0, 1'b0, 16'hffff);
        reject_access(1'b0, 1'b0, 16'hff00);
        reject_access(1'b0, 1'b1, 16'hff00);

        // Only I/O addresses with low byte 00 alias, even over RAM addresses.
        write_byte(1'b1, 16'hff00, 8'h29, LED_WRITE);
        check_leds(8'h29);
        read_byte(1'b1, 16'h0000, 8'h29);
        read_byte(1'b1, 16'h1000, 8'h29);
        read_byte(1'b0, 16'h1000, 8'hd6);
        reject_access(1'b1, 1'b0, 16'h0001);
        reject_access(1'b1, 1'b1, 16'hff01);
        reject_access(1'b1, 1'b0, 16'h00ff);
        reject_access(1'b1, 1'b1, 16'hffff);

        // X/Z in decode controls or either address byte must not wildcard-match.
        reject_access(1'bx, 1'b1, 16'h1000);
        reject_access(1'bz, 1'b1, 16'h1000);
        reject_access(1'b0, 1'bx, 16'h1000);
        reject_access(1'b1, 1'bz, 16'h0000);
        reject_access(1'b0, 1'b0, 16'h0x00);
        reject_access(1'b0, 1'b1, 16'h100z);
        reject_access(1'b1, 1'b1, 16'hx000);
        reject_access(1'b1, 1'b0, 16'h0z00);
        reject_access(1'b1, 1'b0, 16'h00x0);
        reject_access(1'b1, 1'b1, 16'h000z);
        read_byte(1'b0, 16'h1000, 8'hd6);
        read_byte(1'b1, 16'hff00, 8'h29);
        check_leds(8'h29);

        // Hold a nonzero error response while a different request queues.
        @(negedge clk);
        rsp_ready = 1'b0;
        present(1'b0, 1'b0, 16'h2000, 8'h00, 8'hff, 1'b1, NO_WRITE);
        accept_next();
        @(negedge clk);
        present(1'b1, 1'b1, 16'ha500, 8'h74, 8'h00, 1'b0, LED_WRITE);
        repeat (3) begin
            @(posedge clk);
            #1;
            check_leds(8'h29);
        end
        @(negedge clk);
        rsp_ready = 1'b1;
        retire_next();
        check_leds(8'h29); // No write or turnover at the retirement edge.
        accept_next();
        #1;
        check_leds(8'h74); // The queued write takes effect at acceptance.
        @(negedge clk);
        req_valid = 1'b0;
        retire_next();

        // Reset cancels the stalled response, not the already accepted write.
        // A replacement write and rsp_ready are both high during reset.
        @(negedge clk);
        rsp_ready = 1'b0;
        present(1'b0, 1'b1, 16'h1000, 8'h56, 8'h00, 1'b0, RAM_WRITE);
        accept_next();
        @(negedge clk);
        req_valid = 1'b0;
        repeat (3) @(posedge clk); // A held write response must not repeat the write.
        @(negedge clk);
        rst = 1'b1;
        rsp_ready = 1'b1;
        present(1'b0, 1'b1, 16'h1000, 8'had, 8'h00, 1'b0, RAM_WRITE);
        #1;
        if ({req_ready, rsp_valid} !== 2'b00)
            $fatal(1, "Reset did not mask the handshakes before the rising edge");
        repeat (2) begin
            @(posedge clk);
            #1;
            check_leds(8'h00);
        end
        @(negedge clk);
        rst = 1'b0;
        req_valid = 1'b0;
        read_byte(1'b0, 16'h1000, 8'h56);
        read_byte(1'b0, 16'h1fff, 8'h83);
        read_byte(1'b1, 16'hff00, 8'h00);

        // Synthetic master: fetch and check opcodes, then emulate their bus
        // effects using the observed operand bytes. No CPU is instantiated.
        read_byte(1'b0, 16'h0000, 8'h3e); // LD A,n
        read_byte(1'b0, 16'h0001, 8'ha5);
        accumulator = last_response;
        read_byte(1'b0, 16'h0002, 8'h32); // LD (nn),A
        read_byte(1'b0, 16'h0003, 8'h00);
        operand_addr[7:0] = last_response;
        read_byte(1'b0, 16'h0004, 8'h10);
        operand_addr[15:8] = last_response;
        write_byte(1'b0, operand_addr, accumulator, RAM_WRITE);

        read_byte(1'b0, 16'h0005, 8'h3a); // LD A,(nn)
        read_byte(1'b0, 16'h0006, 8'h00);
        operand_addr[7:0] = last_response;
        read_byte(1'b0, 16'h0007, 8'h10);
        operand_addr[15:8] = last_response;
        read_byte(1'b0, operand_addr, 8'ha5);
        accumulator = last_response;

        read_byte(1'b0, 16'h0008, 8'hd3); // OUT (n),A, with A on A15:A8
        read_byte(1'b0, 16'h0009, 8'h00);
        write_byte(1'b1, {accumulator, last_response}, accumulator, LED_WRITE);
        read_byte(1'b0, 16'h000a, 8'h76); // HALT
        read_byte(1'b1, 16'h0000, 8'ha5);
        check_leds(8'ha5);

        if (pending || discards != 1 || accepts != completions + discards)
            $fatal(1, "Expected one discard and no outstanding work: accept=%0d complete=%0d discard=%0d",
                   accepts, completions, discards);
        if (ram_enables != 5 || led_enables != 3)
            $fatal(1, "Expected 5 RAM writes and 3 LED writes, got %0d and %0d",
                   ram_enables, led_enables);
        $display("PASS: boot fabric and synthetic bus sequence (accept=%0d complete=%0d discard=%0d ram_write=%0d led_write=%0d)",
                 accepts, completions, discards, ram_enables, led_enables);
        $finish;
    end

    initial begin
        #10000;
        $fatal(1, "tb_boot watchdog expired");
    end
endmodule
