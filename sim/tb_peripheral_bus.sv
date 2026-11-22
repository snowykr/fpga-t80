`timescale 1ns/1ps

module tb_peripheral_bus;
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

    logic sdram_req_valid, sdram_req_ready, sdram_req_write;
    logic [25:0] sdram_req_addr;
    logic [7:0] sdram_req_wdata;
    logic sdram_rsp_valid, sdram_rsp_ready;
    logic [7:0] sdram_rsp_rdata;

    logic sd_rd_valid, sd_rd_ready;
    logic [31:0] sd_rd_lba;
    logic sd_initialized, sd_busy, sd_sector_valid, sd_error;
    logic [8:0] sd_buf_addr;
    logic [7:0] sd_buf_data;

    peripheral_bus dut (.*);
    always #5 clk = ~clk;

    // Independent SDRAM host mock: initialization gate, byte storage, fixed
    // service time, and a response that stays pending until retirement.
    localparam int DRAM_DELAY = 3;
    logic dram_online = 1'b0;
    logic [7:0] dram_bytes [0:32767];
    int dram_left;
    logic [7:0] dram_result;

    assign sdram_req_ready = !rst && dram_online && dram_left == 0 && !sdram_rsp_valid;

    always @(posedge clk) begin
        if (rst) begin
            dram_left <= 0;
            sdram_rsp_valid <= 1'b0;
        end else if (sdram_req_valid && sdram_req_ready) begin
            if (sdram_req_write)
                dram_bytes[sdram_req_addr[14:0]] <= sdram_req_wdata;
            dram_result <= sdram_req_write ? 8'h00 : dram_bytes[sdram_req_addr[14:0]];
            dram_left <= DRAM_DELAY;
        end else if (dram_left != 0) begin
            dram_left <= dram_left - 1;
            if (dram_left == 1) begin
                sdram_rsp_valid <= 1'b1;
                sdram_rsp_rdata <= dram_result;
            end
        end else if (sdram_rsp_valid && sdram_rsp_ready)
            sdram_rsp_valid <= 1'b0;
    end

    // Independent SDHC host mock: asynchronous buffer, delayed completion,
    // and an injectable read error. A new command invalidates the old sector.
    logic card_online = 1'b0;
    logic card_fail = 1'b0;
    logic read_fails;
    logic [31:0] card_lba;
    int card_left;

    assign sd_initialized = !rst && card_online;
    assign sd_busy = !rst && (!card_online || card_left != 0);
    assign sd_rd_ready = sd_initialized && !sd_busy;
    // Registered like sdhc_reader's block-RAM buffer: one clock of latency.
    always @(posedge clk)
        sd_buf_data <= sd_buf_addr[7:0] ^ (sd_buf_addr[8] ? 8'ha5 : 8'h00) ^ card_lba[7:0];

    always @(posedge clk) begin
        if (rst) begin
            card_left <= 0;
            card_lba <= '0;
            sd_error <= 1'b0;
            sd_sector_valid <= 1'b0;
        end else if (sd_rd_valid && sd_rd_ready) begin
            card_left <= 24;
            card_lba <= sd_rd_lba;
            read_fails <= card_fail;
            sd_error <= 1'b0;
            sd_sector_valid <= 1'b0;
        end else if (card_left != 0) begin
            card_left <= card_left - 1;
            if (card_left == 1) begin
                sd_error <= read_fails;
                sd_sector_valid <= !read_fails;
            end
        end
    end

    // Scoreboard checks ownership and every downstream request, including
    // cycles in which a changed/queued request must have no effect.
    typedef enum logic [1:0] {LOCAL, DRAM, CMD17} target_t;
    target_t request_target = LOCAL;
    logic outstanding = 1'b0;
    logic dram_owned = 1'b0;
    int accepted = 0;
    int retired = 0;
    int flushed = 0;
    int dram_requests = 0;
    int dram_writes = 0;
    int card_requests = 0;

    always @(posedge clk) begin : scoreboard
        logic take;
        take = req_valid && req_ready;
        if (rst) begin
            if ({req_ready, rsp_valid, sdram_req_valid, sdram_rsp_ready, sd_rd_valid} !== 5'b0)
                $fatal(1, "Unmasked handshake during reset");
            if (outstanding) flushed++;
            outstanding = 1'b0;
            dram_owned = 1'b0;
        end else begin
            if (outstanding && req_ready !== 1'b0)
                $fatal(1, "Turnover before the outstanding response retired");
            if (rsp_valid && !outstanding)
                $fatal(1, "Response without an accepted request");
            if (sdram_rsp_ready !== (dram_owned && rsp_ready))
                $fatal(1, "SDRAM response ready did not follow ownership");
            if (sdram_req_valid !== (!outstanding && req_valid && request_target == DRAM) ||
                sd_rd_valid !== (take && request_target == CMD17))
                $fatal(1, "Unexpected request forwarding: address=%h", req_addr);
            if (sdram_req_valid && {sdram_req_write, sdram_req_addr, sdram_req_wdata} !==
                {req_write, 11'b0, req_addr[14:0], req_wdata})
                $fatal(1, "Incorrect SDRAM request payload");
            if ((sdram_req_valid && sdram_req_ready) !== (take && request_target == DRAM))
                $fatal(1, "SDRAM and host handshake edges differ");
            if (sdram_req_valid && sdram_req_ready) begin
                dram_requests++;
                if (sdram_req_write) dram_writes++;
            end
            if (sd_rd_valid) begin
                if (!sd_rd_ready) $fatal(1, "CMD17 while reader was not ready");
                card_requests++;
            end
            if (rsp_valid && rsp_ready) begin
                retired++;
                outstanding = 1'b0;
                dram_owned = 1'b0;
            end
            if (take) begin
                accepted++;
                outstanding = 1'b1;
                dram_owned = request_target == DRAM;
            end
        end
        if (accepted != retired + flushed + int'(outstanding))
            $fatal(1, "Bus transaction accounting mismatch");
    end

    // Drive on falling edges and sample handshakes on rising edges.
    task automatic present(input logic io, input logic wr, input logic [15:0] addr,
                           input logic [7:0] wdata, input target_t target);
        req_valid = 1'b1;
        req_io = io;
        req_write = wr;
        req_addr = addr;
        req_wdata = wdata;
        request_target = target;
    endtask

    task automatic accept_next;
        @(posedge clk);
        if ({req_ready, rsp_valid} !== 2'b10)
            $fatal(1, "Request %h not accepted from idle", req_addr);
        #1;
    endtask

    task automatic response_next(input logic [7:0] data, input logic error, input logic ready);
        @(posedge clk);
        if ({req_ready, rsp_valid, rsp_ready, rsp_error, rsp_rdata} !== {1'b0, 1'b1, ready, error, data})
            $fatal(1, "Response expected valid=%b error=%b data=%h, got valid=%b error=%b data=%h",
                   1'b1, error, data, rsp_valid, rsp_error, rsp_rdata);
        #1;
    endtask

    task automatic wait_response(input int cycles);
        repeat (cycles) begin
            @(posedge clk);
            if ({req_ready, rsp_valid} !== 2'b00)
                $fatal(1, "Outstanding request not held during downstream latency");
        end
    endtask

    task automatic access_bus(input logic io, input logic wr, input logic [15:0] addr,
                              input logic [7:0] wdata, input logic [7:0] data,
                              input logic error, input target_t target = LOCAL);
        @(negedge clk);
        rsp_ready = 1'b1;
        present(io, wr, addr, wdata, target);
        accept_next();
        @(negedge clk);
        req_valid = 1'b0;
        if (target == DRAM) wait_response(DRAM_DELAY);
        response_next(data, error, 1'b1);
    endtask

    task automatic reject_access(input logic io, input logic wr, input logic [15:0] addr,
                                 input logic [7:0] wdata);
        access_bus(io, wr, addr, wdata, 8'hff, 1'b1);
    endtask

    task automatic check_pointer(input logic [8:0] expected);
        if (sd_buf_addr !== expected)
            $fatal(1, "Buffer pointer expected %h, got %h", expected, sd_buf_addr);
    endtask

    // Called at a negedge with a request present, allowing reset to prove that
    // neither a pending response nor the queued request transfers.
    task automatic reset_bus;
        rst = 1'b1;
        rsp_ready = 1'b1;
        #1;
        if ({req_ready, rsp_valid, sdram_req_valid, sdram_rsp_ready, sd_rd_valid} !== 5'b0)
            $fatal(1, "Reset handshakes not masked before the clock edge");
        @(posedge clk);
        #1;
        if (leds !== 8'h00 || sd_rd_lba !== 32'b0) $fatal(1, "Registers not reset");
        check_pointer(9'h000);
        @(negedge clk);
        req_valid = 1'b0;
        rst = 1'b0;
        #1;
        if (rsp_valid !== 1'b0) $fatal(1, "Flushed response reappeared");
    endtask

    initial begin : stimulus
        @(negedge clk);
        rst = 1'b0;

        access_bus(0, 0, 16'h0000, 8'h00, 8'h3e, 0);
        access_bus(0, 0, 16'h0fff, 8'h00, 8'h00, 0);
        reject_access(0, 1, 16'h0000, 8'hff);
        access_bus(0, 1, 16'h1000, 8'h5a, 8'h00, 0);
        access_bus(0, 1, 16'h1fff, 8'h83, 8'h00, 0);
        access_bus(0, 0, 16'h1000, 8'h00, 8'h5a, 0);
        access_bus(0, 0, 16'h1fff, 8'h00, 8'h83, 0);
        reject_access(0, 0, 16'h2000, 8'h00);
        reject_access(0, 1, 16'h7fff, 8'hff);
        access_bus(1, 1, 16'hff00, 8'h29, 8'h00, 0);
        access_bus(1, 0, 16'h0000, 8'h00, 8'h29, 0);
        reject_access(1, 1, 16'h800f, 8'h01);
        reject_access(1, 0, 16'hff16, 8'h00);

        // Fail closed even when an unknown bit is outside the I/O alias mask.
        reject_access(1'bx, 1, 16'h8010, 8'h01);
        reject_access(1'bz, 1, 16'h1000, 8'h77);
        reject_access(0, 1'bx, 16'hffff, 8'hff);
        reject_access(0, 1, 16'h8z00, 8'hff);
        reject_access(1, 1'bz, 16'h0010, 8'h01);
        reject_access(1, 1, 16'hx010, 8'h01);
        reject_access(1, 1, 16'hz011, 8'hff);
        reject_access(1, 1, 16'hx000, 8'h77);
        reject_access(1, 1, 16'h001x, 8'h01);
        access_bus(0, 0, 16'h1000, 8'h00, 8'h5a, 0);
        access_bus(1, 0, 16'hff00, 8'h00, 8'h29, 0);
        access_bus(1, 0, 16'h8011, 8'h00, 8'h00, 0);

        // Stall a first-upper-byte write during SDRAM init, then queue an
        // unrelated LED write throughout SDRAM latency and backpressure.
        @(negedge clk);
        rsp_ready = 1'b0;
        present(0, 1, 16'h8000, 8'h4b, DRAM);
        wait_response(4);
        @(negedge clk);
        dram_online = 1'b1;
        accept_next();
        @(negedge clk);
        present(1, 1, 16'h8000, 8'h76, LOCAL);
        wait_response(DRAM_DELAY);
        repeat (3) response_next(8'h00, 0, 0);
        if (leds !== 8'h29 || dram_writes != 1) $fatal(1, "Premature or duplicate write");
        @(negedge clk);
        rsp_ready = 1'b1;
        response_next(8'h00, 0, 1);
        if (leds !== 8'h29) $fatal(1, "Queued request executed on retirement");
        accept_next();
        if (leds !== 8'h76) $fatal(1, "Queued write did not execute on acceptance");
        @(negedge clk);
        req_valid = 1'b0;
        response_next(8'h00, 0, 1);

        access_bus(0, 1, 16'hffff, 8'h99, 8'h00, 0, DRAM);
        access_bus(0, 0, 16'h8000, 8'h00, 8'h4b, 0, DRAM);
        access_bus(0, 0, 16'hffff, 8'h00, 8'h99, 0, DRAM);

        access_bus(1, 0, 16'hab10, 8'h00, 8'h02, 0);
        reject_access(1, 1, 16'hab10, 8'h01);
        reject_access(1, 0, 16'hff15, 8'h00);
        reject_access(1, 1, 16'hff15, 8'hff);
        check_pointer(9'h000);
        @(negedge clk);
        card_online = 1'b1;
        access_bus(1, 0, 16'h0010, 8'h00, 8'h01, 0);
        reject_access(1, 1, 16'h0010, 8'h00);
        reject_access(1, 1, 16'h0010, 8'h03);
        reject_access(1, 1, 16'h0010, 8'hx1);
        access_bus(1, 1, 16'h8011, 8'h67, 8'h00, 0);
        access_bus(1, 1, 16'hfe12, 8'h45, 8'h00, 0);
        access_bus(1, 1, 16'h0013, 8'h23, 8'h00, 0);
        access_bus(1, 1, 16'h7f14, 8'h81, 8'h00, 0);
        access_bus(1, 0, 16'hff11, 8'h00, 8'h67, 0);
        access_bus(1, 0, 16'hff12, 8'h00, 8'h45, 0);
        access_bus(1, 0, 16'hff13, 8'h00, 8'h23, 0);
        access_bus(1, 0, 16'hff14, 8'h00, 8'h81, 0);

        @(negedge clk);
        card_fail = 1'b1;
        access_bus(1, 1, 16'h5510, 8'h01, 8'h00, 0, CMD17);
        if (card_lba !== 32'h81234567) $fatal(1, "Wrong CMD17 LBA ordering or scaling");
        access_bus(1, 0, 16'h0010, 8'h00, 8'h03, 0);
        reject_access(1, 1, 16'h0010, 8'h01);
        reject_access(1, 0, 16'h0015, 8'h00);
        check_pointer(9'h000);
        // Hold a snapshot of busy status even as the SD endpoint reports error.
        @(negedge clk);
        rsp_ready = 1'b0;
        present(1, 0, 16'hff10, 8'h00, LOCAL);
        accept_next();
        @(negedge clk);
        req_valid = 1'b0;
        while (!sd_error) response_next(8'h03, 0, 0);
        response_next(8'h03, 0, 0);
        @(negedge clk);
        rsp_ready = 1'b1;
        response_next(8'h03, 0, 1);
        access_bus(1, 0, 16'h0010, 8'h00, 8'h09, 0);
        reject_access(1, 0, 16'h0015, 8'h00);
        check_pointer(9'h000);

        // Hold the successful command response with the command still on the
        // request pins, even after the card is ready to accept another command.
        @(negedge clk);
        card_fail = 1'b0;
        rsp_ready = 1'b0;
        present(1, 1, 16'hff10, 8'h01, CMD17);
        accept_next();
        while (!sd_sector_valid) response_next(8'h00, 0, 0);
        response_next(8'h00, 0, 0);
        if (card_requests != 2) $fatal(1, "A held command executed more than once");
        @(negedge clk);
        req_valid = 1'b0;
        rsp_ready = 1'b1;
        response_next(8'h00, 0, 1);
        access_bus(1, 0, 16'h0010, 8'h00, 8'h05, 0);

        @(negedge clk);
        rsp_ready = 1'b0;
        present(1, 0, 16'hcc15, 8'h00, LOCAL);
        accept_next();
        repeat (3) begin
            response_next(8'h67, 0, 0);
            check_pointer(9'h001);
        end
        @(negedge clk);
        req_valid = 1'b0;
        rsp_ready = 1'b1;
        response_next(8'h67, 0, 1);
        reject_access(1, 1, 16'h0015, 8'hd8);
        reject_access(1, 1, 16'h0010, 8'h80);
        reject_access(1, 0, 16'hx015, 8'h00);
        reject_access(1, 1, 16'hz014, 8'hff);
        check_pointer(9'h001);
        access_bus(1, 0, 16'h0014, 8'h00, 8'h81, 0);
        access_bus(1, 0, 16'h0010, 8'h00, 8'h05, 0);

        for (int i = 1; i < 512; i++) begin
            check_pointer(9'(i));
            access_bus(1, 0, 16'hfe15, 8'h00,
                       i[7:0] ^ (i[8] ? 8'ha5 : 8'h00) ^ 8'h67, 0);
        end
        check_pointer(9'h000);
        access_bus(1, 0, 16'h0015, 8'h00, 8'h67, 0);
        check_pointer(9'h001);
        access_bus(1, 1, 16'h0010, 8'h01, 8'h00, 0, CMD17);
        check_pointer(9'h000);
        reject_access(1, 0, 16'h0015, 8'h00);
        check_pointer(9'h000);
        wait (sd_sector_valid);
        access_bus(1, 0, 16'h0015, 8'h00, 8'h67, 0);
        check_pointer(9'h001);

        // Reset flushes each owner and cancels queued side effects. An already
        // accepted RAM write persists; accepted SDRAM writes are not replayed.
        @(negedge clk);
        rsp_ready = 1'b0;
        present(1, 0, 16'h0015, 8'h00, LOCAL);
        accept_next();
        response_next(8'h66, 0, 0);
        check_pointer(9'h002);
        @(negedge clk);
        present(1, 1, 16'h0010, 8'h01, CMD17);
        reset_bus();
        access_bus(1, 0, 16'h0011, 8'h00, 8'h00, 0);
        access_bus(1, 0, 16'h0014, 8'h00, 8'h00, 0);
        reject_access(1, 0, 16'h0015, 8'h00);

        @(negedge clk);
        rsp_ready = 1'b0;
        present(0, 1, 16'h1000, 8'h6a, LOCAL);
        accept_next();
        @(negedge clk);
        present(0, 1, 16'h1000, 8'hff, LOCAL);
        reset_bus();
        access_bus(0, 0, 16'h1000, 8'h00, 8'h6a, 0);

        @(negedge clk);
        rsp_ready = 1'b0;
        present(0, 0, 16'hffff, 8'h00, DRAM);
        accept_next();
        @(negedge clk);
        present(0, 1, 16'hffff, 8'h00, DRAM);
        wait_response(DRAM_DELAY);
        response_next(8'h99, 0, 0);
        @(negedge clk);
        reset_bus();
        access_bus(0, 0, 16'hffff, 8'h00, 8'h99, 0, DRAM);

        if (outstanding || flushed != 3 || dram_requests != 6 || dram_writes != 2 || card_requests != 3)
            $fatal(1, "Unexpected final counts: flush=%0d SDRAM req/write=%0d/%0d CMD17=%0d",
                   flushed, dram_requests, dram_writes, card_requests);
        $display("PASS: peripheral bus (accepted=%0d retired=%0d reset-flushed=%0d)", accepted, retired, flushed);
        $finish;
    end

    initial begin
        #30000;
        $fatal(1, "tb_peripheral_bus watchdog expired");
    end
endmodule
