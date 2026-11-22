module tb_sdram #(
    parameter integer RAS = 3  // Override to exercise tRAS-dominated PRE scheduling
);
    timeunit 1ns;
    timeprecision 1ps;

    localparam logic [3:0] NOP = 4'b0111, ACT = 4'b0011, RD = 4'b0101;
    localparam logic [3:0] WR_CMD = 4'b0100, PRE = 4'b0010;

    logic clk = 1'b0;
    logic rst = 1'b1;
    logic req_valid = 1'b0;
    logic req_ready;
    logic req_write = 1'b0;
    logic [25:0] req_addr = '0;
    logic [7:0] req_wdata = '0;
    logic rsp_valid;
    logic rsp_ready = 1'b1;
    logic [7:0] rsp_rdata;
    logic init_done;
    logic sdram_cke, sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n;
    logic [12:0] sdram_addr;
    logic [1:0] sdram_ba, sdram_dqm;
    logic [15:0] sdram_dq_in, sdram_dq_out;
    logic sdram_dq_oe;
    wire [3:0] command = sdram_cs_n ? NOP :
        {sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n};

    sdram_ctrl #(.T_RAS_CYCLES(RAS)) dut (.*);
    sdram_model #(.RAS(RAS)) model (.*);

    always #10 clk = ~clk;
    initial begin
        #1500000;
        $fatal(1, "SDRAM watchdog: test or transaction hung");
    end

    // Host scoreboard: independent requested address/data/operation, exactly
    // one ACT/access/PRE sequence per acceptance, and one response per
    // acceptance unless a reset discards it. A reset never cuts the device
    // sequence short: `sequencing` tracks it separately from `in_flight`.
    logic [7:0] expect_data;
    logic in_flight = 1'b0, sequencing = 1'b0, saved_write, was_stalled = 1'b0;
    logic [25:0] saved_addr;
    logic [7:0] saved_wdata, expected_rsp, stalled_data;
    int stage = 0;
    int accepts = 0, completes = 0, discards = 0, accesses = 0;

    always @(posedge clk) begin : host_monitor
        logic accept;
        accept = req_valid && req_ready;
        if (rst) begin
            if ({req_ready, rsp_valid, init_done} !== 3'b000)
                $fatal(1, "Reset did not mask host interface");
            if (in_flight) discards = discards + 1;
            in_flight = 1'b0;
            was_stalled = 1'b0;
        end else begin
            if (!init_done && {req_ready, rsp_valid} !== 2'b00)
                $fatal(1, "Host ready/response before initialization");
            if (was_stalled && (rsp_valid !== 1'b1 || rsp_rdata !== stalled_data))
                $fatal(1, "Stalled response changed or disappeared");
            was_stalled = rsp_valid && !rsp_ready;
            if (was_stalled) stalled_data = rsp_rdata;

            if (in_flight && req_ready !== 1'b0)
                $fatal(1, "New request ready before outstanding request retired");
            if ((sequencing || !init_done) && req_ready !== 1'b0)
                $fatal(1, "Request ready during a device sequence or before initialization");
            if (accept) begin
                accepts = accepts + 1;
                in_flight = 1'b1;
                sequencing = 1'b1;
                saved_write = req_write;
                saved_addr = req_addr;
                saved_wdata = req_wdata;
                expected_rsp = expect_data;
                stage = 0;
            end
        end

        // Device commands are checked in and out of reset.
        case (command)
            ACT: begin
                if (!sequencing || stage != 0 || {sdram_ba, sdram_addr} !== saved_addr[25:11])
                    $fatal(1, "Unexpected ACT for host address %h", saved_addr);
                stage = 1;
            end
            RD, WR_CMD: begin
                if (!sequencing || stage != 1 || saved_write != (command == WR_CMD) ||
                    {sdram_ba, sdram_addr[9:0]} !== {saved_addr[25:24], saved_addr[10:1]})
                    $fatal(1, "Unexpected READ/WRITE for host address %h", saved_addr);
                if (saved_write && (sdram_dqm !== (saved_addr[0] ? 2'b01 : 2'b10) ||
                    (saved_addr[0] ? sdram_dq_out[15:8] : sdram_dq_out[7:0]) !== saved_wdata))
                    $fatal(1, "Wrong DQM or write data for address %h", saved_addr);
                stage = 2;
                accesses = accesses + 1;
            end
            PRE: if (!sdram_addr[10]) begin
                if (!sequencing || stage != 2 || sdram_ba !== saved_addr[25:24])
                    $fatal(1, "Unexpected single-bank PRE");
                stage = 3;
                sequencing = 1'b0;
            end
            default: ;
        endcase

        if (!rst) begin
            if (rsp_valid) begin
                if (!in_flight || stage != 3 || rsp_rdata !== expected_rsp)
                    $fatal(1, "Bad response for %h: expected %h, got %h (stage=%0d)",
                           saved_addr, expected_rsp, rsp_rdata, stage);
                if (rsp_ready) begin
                    completes = completes + 1;
                    in_flight = 1'b0;
                end
            end
        end
        if (accepts != completes + discards + int'(in_flight))
            $fatal(1, "Host accounting failure");
    end

    // Enter/leave on falling edges; consecutive offers keep VALID asserted
    // while altering request pins after an acceptance (not during a stall).
    task automatic offer(input logic wr, input logic [25:0] addr, input logic [7:0] data);
        req_valid = 1'b1;
        req_addr = addr;
        req_write = wr;
        req_wdata = wr ? data : ~data;
        expect_data = wr ? 8'h00 : data;
        do @(posedge clk); while (req_ready !== 1'b1);
        @(negedge clk);
    endtask

    task automatic check_word(input logic [25:0] base, input logic [7:0] lo, hi);
        offer(1'b1, base, lo);
        offer(1'b1, base + 1, hi);
        offer(1'b0, base, lo);
        offer(1'b0, base + 1, hi);
    endtask

    task automatic drain;
        req_valid = 1'b0;
        while (in_flight) @(negedge clk);
    endtask

    task automatic reset_controller;
        rst = 1'b1;
        req_valid = 1'b0;
        repeat (3) @(negedge clk);
        rst = 1'b0;
    endtask

    localparam logic [25:0] BASE = {2'd0, 13'h075A, 10'h151, 1'b0};
    localparam logic [25:0] ROW_END = 26'h00007FE, BANK_END = 26'h0FFFFFE;
    localparam logic [25:0] BANK2_ALIAS = BASE | 26'h2000000, TOP = 26'h3FFFFFE;

    initial begin : stimulus
        logic [7:0] lo, hi;
        int refreshes_before;
        reset_controller();
        // A second reset before the first initialization completes is a cold
        // restart: the model demands the whole power-up delay again.
        repeat (200) @(negedge clk);
        if (sdram_cke !== 1'b1) $fatal(1, "CKE low outside reset");
        reset_controller();
        // First offer starts before initialization and must not be lost.
        check_word(BASE, 8'h13, 8'hD7);
        check_word(BASE + 2, 8'h65, 8'h91);
        check_word(ROW_END, 8'h11, 8'h22);
        check_word(ROW_END + 2, 8'h33, 8'h44);
        check_word(BANK_END, 8'h55, 8'h66);
        check_word(BANK_END + 2, 8'h77, 8'h88);
        check_word(BANK2_ALIAS, 8'h99, 8'hAA);
        check_word(TOP, 8'hBB, 8'hCC);
        // Cross-check earlier words once all possible aliases have been written.
        offer(1'b0, BASE + 1, 8'hD7);
        offer(1'b0, BASE + 2, 8'h65);
        offer(1'b0, ROW_END, 8'h11);
        offer(1'b0, ROW_END + 2, 8'h33);
        offer(1'b0, BANK_END, 8'h55);
        offer(1'b0, BANK_END + 2, 8'h77);
        offer(1'b0, BANK2_ALIAS, 8'h99);
        offer(1'b0, TOP + 1, 8'hCC);

        hi = 8'hD7;
        for (int i = 0; i < 96; i++) begin
            lo = 8'h40 ^ 8'(i);
            offer(1'b1, BASE, lo);
            offer(1'b0, BASE + 1, hi);  // Lower-lane write preserved upper byte
            hi = 8'hE1 ^ 8'(i);
            offer(1'b1, BASE + 1, hi);
            offer(1'b0, BASE, lo);      // Upper-lane write preserved lower byte
            offer(1'b0, BASE + 1, hi);
        end
        drain();
        repeat (860) @(negedge clk);
        if (model.idle_refreshes < 2 || model.traffic_refreshes < 2)
            $fatal(1, "Insufficient idle / continuously offered refresh coverage");

        rsp_ready = 1'b0;
        offer(1'b0, BASE + 1, hi);
        req_valid = 1'b1;
        req_write = 1'b1;
        req_addr = TOP;
        req_wdata = 8'hEF;
        expect_data = 8'h00;
        // Offer a second transaction throughout the stall, then let the
        // response retire and verify that the waiting write executes once.
        repeat (860) @(negedge clk);
        if (model.stalled_refreshes < 2 || rsp_valid !== 1'b1 || rsp_rdata !== hi)
            $fatal(1, "Insufficient refresh coverage during stalled response");
        rsp_ready = 1'b1;
        do @(posedge clk); while (req_ready !== 1'b1);
        @(negedge clk);
        offer(1'b0, TOP, 8'hEF);
        drain();

        // Reset discards a different blocked response; the waiting write never
        // handshook and cannot overwrite the value from the previous test.
        rsp_ready = 1'b0;
        offer(1'b0, BASE, lo);
        req_valid = 1'b1;
        req_write = 1'b1;
        req_addr = TOP;
        req_wdata = 8'hB1;
        expect_data = 8'h00;
        while (rsp_valid !== 1'b1) @(negedge clk);
        reset_controller();
        rsp_ready = 1'b1;
        offer(1'b0, TOP, 8'hEF);
        offer(1'b0, BASE + 1, hi);
        drain();

        // Reset after ACT but before READ. The device sequence still runs to
        // its PRE (the model checks tRAS max), and only the response is lost.
        offer(1'b0, BANK_END, 8'h55);
        req_valid = 1'b0;
        while (stage == 0) @(negedge clk);
        if (stage != 1 || model.bank_open == 0) $fatal(1, "Failed to reset after ACT");
        reset_controller();
        offer(1'b0, BANK_END, 8'h55);
        offer(1'b0, BASE, lo);
        drain();

        // An accepted write takes effect even if reset arrives on any of the
        // edges before its WRITE command, or right after it.
        for (int k = 0; k < 6; k++) begin
            offer(1'b1, ROW_END + 1, 8'hA0 + 8'(k));
            req_valid = 1'b0;
            repeat (k) @(negedge clk);
            reset_controller();
            offer(1'b0, ROW_END + 1, 8'hA0 + 8'(k));
            offer(1'b0, ROW_END, 8'h11); // Other lane untouched
        end
        drain();

        // Refresh keeps its deadline through a long warm reset, the host side
        // stays masked, and data survives.
        refreshes_before = model.idle_refreshes;
        rst = 1'b1;
        repeat (1200) @(negedge clk);
        rst = 1'b0;
        if (model.idle_refreshes < refreshes_before + 3)
            $fatal(1, "Refresh stopped during a held reset");
        offer(1'b0, ROW_END + 1, 8'hA5);
        offer(1'b0, TOP, 8'hEF);
        drain();

        if (model.initializations != 1 || discards != 8 || accesses != completes + 8)
            $fatal(1, "Restart/accounting coverage: init=%0d discard=%0d access=%0d complete=%0d",
                   model.initializations, discards, accesses, completes);
        $display("PASS tb_sdram: %0d responses, %0d resets discarded requests, max refresh gap %0d cycles",
                 completes, discards, model.max_refresh_gap);
        $finish;
    end
endmodule
