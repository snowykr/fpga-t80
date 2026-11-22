// Interrupt coverage for T80s + t80s_bus_adapter + boot_fabric running
// rom/interrupt.hex (source: rom/interrupt.asm). The bench drives INT_n while
// the CPU is halted and while a polling read is held in a wait state, holds
// INT_n low under DI, and pulses NMI_n. An interconnect between the adapter
// and the fabric injects deterministic request and response stalls.
//
// Independently of the adapter, it tracks every qualified CPU data cycle on
// the T80s pins (MREQ without RFSH, or IORQ without M1, with exactly one of
// RD/WR) and requires exactly one matching downstream request per cycle, no
// request outside such a cycle (so none during refresh), and neither a
// request nor WAIT during an interrupt acknowledge (M1 with IORQ). It also
// keeps a shadow of accepted RAM writes to check every RAM read, the pushed
// and popped return addresses, and the opcode fetch after each entry/return.
module tb_t80s_interrupt;
    timeunit 1ns;
    timeprecision 1ps;

    localparam logic [15:0] INT_VECTOR = 16'h0038, NMI_VECTOR = 16'h0066;
    localparam logic [15:0] RET_HI = 16'h1fff, RET_LO = 16'h1ffe; // SP = 0x2000 outside handlers
    localparam int LED_STEPS = 7;
    localparam logic [8*LED_STEPS-1:0] LED_SEQUENCE = // first write in the top byte
        {8'h11, 8'h81, 8'h22, 8'h82, 8'h33, 8'h41, 8'h5a};

    logic clk = 0, rst = 1, int_n = 1, nmi_n = 1;
    wire core_reset_n = !rst;
    logic cpu_m1_n, cpu_mreq_n, cpu_iorq_n, cpu_rd_n, cpu_wr_n, cpu_rfsh_n;
    logic cpu_halt_n, cpu_wait_n;
    logic [15:0] cpu_addr;
    logic [7:0] cpu_do, cpu_di, leds;
    // Adapter side of the stall interconnect.
    logic req_valid, req_ready, req_io, req_write;
    logic [15:0] req_addr;
    logic [7:0] req_wdata;
    logic rsp_valid, rsp_ready, rsp_error;
    logic [7:0] rsp_rdata;
    // Fabric side of the stall interconnect.
    logic fab_req_valid, fab_req_ready, fab_rsp_valid, fab_rsp_ready;
    logic hold_req = 0, hold_rsp = 0;
    logic [15:0] lfsr = 16'hace1;

    T80s core (
        .RESET_n(core_reset_n), .CLK(clk), .CEN(1'b1), .WAIT_n(cpu_wait_n),
        .INT_n(int_n), .NMI_n(nmi_n), .BUSRQ_n(1'b1), .OUT0(1'b0),
        .M1_n(cpu_m1_n), .MREQ_n(cpu_mreq_n), .IORQ_n(cpu_iorq_n),
        .RD_n(cpu_rd_n), .WR_n(cpu_wr_n), .RFSH_n(cpu_rfsh_n),
        .HALT_n(cpu_halt_n), .BUSAK_n(), .A(cpu_addr), .DI(cpu_di), .DO(cpu_do)
    );
    t80s_bus_adapter adapter (.*);
    boot_fabric #(.ROM_FILE("rom/interrupt.hex")) fabric (
        .clk, .rst, .req_valid(fab_req_valid), .req_ready(fab_req_ready),
        .req_io, .req_write, .req_addr, .req_wdata,
        .rsp_valid(fab_rsp_valid), .rsp_ready(fab_rsp_ready),
        .rsp_rdata, .rsp_error, .leds
    );

    // A hold masks both sides of one handshake, so neither endpoint sees a
    // transfer the other missed. The adapter keeps req_valid and its fields
    // stable; the fabric keeps its response stable until rsp_ready.
    assign fab_req_valid = req_valid && !hold_req;
    assign req_ready     = fab_req_ready && !hold_req;
    assign rsp_valid     = fab_rsp_valid && !hold_rsp;
    assign fab_rsp_ready = rsp_ready && !hold_rsp;

    always #5 clk = ~clk;
    always @(posedge clk) begin
        lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
        hold_req <= (lfsr[1:0] == 2'b00);
        hold_rsp <= (lfsr[4:3] == 2'b00);
    end

    // Pin classification on the values T80s presented before this edge.
    wire mem_strobe = !cpu_mreq_n && cpu_rfsh_n;
    wire io_strobe  = !cpu_iorq_n && cpu_m1_n;
    wire cpu_access = (mem_strobe || io_strobe) && (cpu_rd_n != cpu_wr_n);
    wire inta       = !cpu_m1_n && !cpu_iorq_n;
    wire refresh    = !cpu_mreq_n && !cpu_rfsh_n;
    wire accept     = req_valid && req_ready;
    wire response   = rsp_valid && rsp_ready;

    // Totals.
    int cycles = 0, accepts = 0, responses = 0, acks = 0, int_entries = 0;
    int nmi_entries = 0, returns = 0, wait_edges = 0, refresh_edges = 0, inta_edges = 0;
    int req_stalls = 0, rsp_stalls = 0, stack_stalls = 0, led_writes = 0;
    int halted_acks = 0, wait_acks = 0;
    // The CPU data cycle in progress.
    bit in_cycle = 0, cyc_io, cyc_write, cyc_m1, cyc_rsp;
    logic [15:0] cyc_addr;
    logic [7:0] cyc_wdata, cyc_rdata;
    int cyc_accepts;
    // Control-flow expectations derived from the pins.
    bit inta_prev = 0, last_m1_inta = 0, halt_seen = 0, halted_at_ack = 0, expect_fetch = 0;
    bit int_prev = 1, int_fell_in_wait = 0;
    bit push_hi_seen = 0;
    logic [15:0] last_m1_addr, halt_addr, expected_fetch, ret_addr;
    logic [7:0] shadow [0:4095];
    bit shadow_set [0:4095];

    task automatic m1_fetch(input logic [15:0] addr);
        if (expect_fetch && addr !== expected_fetch)
            $fatal(1, "Opcode fetch at %h, expected %h", addr, expected_fetch);
        expect_fetch = 0;
        if (addr == INT_VECTOR) int_entries++;
        if (addr == NMI_VECTOR) nmi_entries++;
        last_m1_addr = addr;
        last_m1_inta = 0;
    endtask

    task automatic accepted_write(input logic [15:0] addr, input logic [7:0] data);
        if (push_hi_seen && addr != RET_LO)
            $fatal(1, "Return-address push split: write %h after the high byte", addr);
        if (addr[15:12] == 4'h1) begin
            shadow[addr[11:0]] = data;
            shadow_set[addr[11:0]] = 1;
        end
        if (addr == RET_HI) begin
            ret_addr[15:8] = data;
            push_hi_seen = 1;
        end else if (addr == RET_LO && push_hi_seen) begin
            ret_addr[7:0] = data;
            push_hi_seen = 0;
            // The pushed PC is the address the acknowledge (or the NMI's
            // discarded opcode fetch) presented. A halted CPU resumes after HALT.
            if (ret_addr !== last_m1_addr || ret_addr >= 16'h1000)
                $fatal(1, "Pushed return %h, acknowledge was at %h", ret_addr, last_m1_addr);
            if (halted_at_ack && ret_addr !== halt_addr + 16'd1)
                $fatal(1, "Return from HALT at %h pushed as %h", halt_addr, ret_addr);
            expected_fetch = last_m1_inta ? INT_VECTOR : NMI_VECTOR;
            expect_fetch = 1;
            $display("%s entry: return %h pushed to %h/%h, t=%0t", last_m1_inta ? "INT" : "NMI",
                     ret_addr, RET_HI, RET_LO, $time);
        end
    endtask

    task automatic read_response(input logic [15:0] addr, input logic m1, input logic [7:0] data);
        if (addr[15:12] == 4'h1) begin
            if (!shadow_set[addr[11:0]] || data !== shadow[addr[11:0]])
                $fatal(1, "RAM read %h returned %h, last write %h (set=%b)",
                       addr, data, shadow[addr[11:0]], shadow_set[addr[11:0]]);
            if (addr == RET_HI) begin
                // Last pop of RETI/RETN: the next fetch is the popped PC.
                expected_fetch = {shadow[RET_HI[11:0]], shadow[RET_LO[11:0]]};
                expect_fetch = 1;
                returns++;
                $display("Return %0d popped %h, t=%0t", returns, expected_fetch, $time);
            end
        end
        if (m1 && data == 8'h76)
            halt_addr = addr;
    endtask

    always @(posedge clk) if (!rst) begin
        if (!cpu_mreq_n && !cpu_iorq_n)
            $fatal(1, "MREQ and IORQ both active at %h", cpu_addr);
        if (!cpu_rd_n && !cpu_wr_n)
            $fatal(1, "RD and WR both active at %h", cpu_addr);
        if (!cpu_wait_n) wait_edges++;
        // HALT_n rises once the interrupt cycle starts, before IORQ_n falls.
        if (!cpu_halt_n) halt_seen = 1;

        if (refresh) begin
            refresh_edges++;
            if (req_valid) $fatal(1, "Request during refresh of %h", cpu_addr);
        end
        if (inta) begin
            inta_edges++;
            if (req_valid || !cpu_wait_n)
                $fatal(1, "Interrupt acknowledge at %h produced req_valid=%b WAIT_n=%b",
                       cpu_addr, req_valid, cpu_wait_n);
            if (!inta_prev) begin
                acks++;
                halted_at_ack = halt_seen;
                if (halt_seen) halted_acks++;
                else if (int_fell_in_wait) wait_acks++;
                last_m1_addr = cpu_addr;
                last_m1_inta = 1;
                $display("INTA %0d at A=%h, halted=%b, DI=%h (ignored in IM 1), t=%0t",
                         acks, cpu_addr, halted_at_ack, cpu_di, $time);
            end
        end
        inta_prev = inta;

        // One CPU data cycle spans the edges on which its strobes are active.
        if (cpu_access && !in_cycle) begin
            in_cycle = 1;
            cycles++;
            {cyc_io, cyc_write, cyc_m1} = {io_strobe, !cpu_wr_n, !cpu_m1_n};
            {cyc_addr, cyc_wdata} = {cpu_addr, cpu_do};
            {cyc_accepts, cyc_rsp} = '0;
            if (cyc_m1) begin
                if (cyc_io || cyc_write) $fatal(1, "M1 with an I/O or write strobe at %h", cpu_addr);
                if (cpu_halt_n) halt_seen = 0; // an executed fetch, not a HALT refetch
                m1_fetch(cpu_addr);
            end
        end else if (in_cycle && !cpu_access) begin
            if (cyc_accepts != 1 || !cyc_rsp)
                $fatal(1, "CPU cycle io=%b wr=%b at %h ended with %0d requests, response=%b",
                       cyc_io, cyc_write, cyc_addr, cyc_accepts, cyc_rsp);
            in_cycle = 0;
        end
        if (in_cycle) begin
            if ({io_strobe, !cpu_wr_n, !cpu_m1_n, cpu_addr} !== {cyc_io, cyc_write, cyc_m1, cyc_addr} ||
                (cyc_write && cpu_do !== cyc_wdata))
                $fatal(1, "CPU cycle at %h changed while active", cyc_addr);
            // T80s samples DI on the first edge with WAIT_n high.
            if (cpu_wait_n && (!cyc_rsp || (!cyc_write && cpu_di !== cyc_rdata)))
                $fatal(1, "WAIT released at %h before data: response=%b DI=%h expected %h",
                       cyc_addr, cyc_rsp, cpu_di, cyc_rdata);
        end
        if (req_valid && !in_cycle)
            $fatal(1, "req_valid for %h outside any CPU data cycle", req_addr);
        // Whether INT_n fell while a CPU data cycle was held by WAIT.
        if (int_prev && !int_n)
            int_fell_in_wait = in_cycle && !cpu_wait_n;
        int_prev = int_n;

        if (req_valid && fab_req_ready && hold_req) begin
            req_stalls++;
            if (!req_io && req_addr >= 16'h1ff0) stack_stalls++;
        end
        if (fab_rsp_valid && rsp_ready && hold_rsp) begin
            rsp_stalls++;
            if (!cyc_io && cyc_addr >= 16'h1ff0) stack_stalls++;
        end

        if (accept) begin
            if (cyc_accepts != 0)
                $fatal(1, "Second request for one CPU cycle at %h", cyc_addr);
            if ({req_io, req_write, req_addr} !== {cyc_io, cyc_write, cyc_addr} ||
                (req_write && req_wdata !== cyc_wdata))
                $fatal(1, "Request io=%b wr=%b %h=%h does not match CPU cycle io=%b wr=%b %h=%h",
                       req_io, req_write, req_addr, req_wdata, cyc_io, cyc_write, cyc_addr, cyc_wdata);
            cyc_accepts++;
            accepts++;
            if (req_write && !req_io)
                accepted_write(req_addr, req_wdata);
            else if (push_hi_seen)
                $fatal(1, "Return-address push split by a request to %h", req_addr);
            if (req_write && req_io && req_addr[7:0] == 8'h00) begin
                if (led_writes >= LED_STEPS ||
                    req_wdata !== LED_SEQUENCE[8*(LED_STEPS-1-led_writes) +: 8])
                    $fatal(1, "LED write %0d is %h; ROM check failed or sequence broke",
                           led_writes, req_wdata);
                led_writes++;
            end
        end
        if (response) begin
            if (rsp_error) $fatal(1, "Fabric error for CPU cycle at %h", cyc_addr);
            if (cyc_rsp || cyc_accepts != 1) $fatal(1, "Unrequested response at %h", cyc_addr);
            cyc_rsp = 1;
            cyc_rdata = rsp_rdata;
            responses++;
            if (!cyc_write && !cyc_io)
                read_response(cyc_addr, cyc_m1, rsp_rdata);
        end
    end

    task automatic acknowledge(input int number);
        int_n = 0;
        wait (acks == number);
        @(negedge clk);
        int_n = 1; // the device withdraws its request once acknowledged
    endtask

    initial begin
        // Force a reset edge even for asynchronously reset generated logic.
        rst = 0;
        #1 rst = 1;
        repeat (4) @(negedge clk);
        rst = 0;

        // INT 1: while halted; HALT keeps refetching HALT + 1 meanwhile.
        wait (leds === 8'h11 && cpu_halt_n === 1'b0);
        repeat (40) @(negedge clk);
        acknowledge(1);

        // INT 2: while a polling RAM read is held by WAIT.
        wait (leds === 8'h22);
        do @(negedge clk);
        while (cpu_wait_n || cpu_mreq_n || cpu_rd_n || cpu_addr != 16'h1000);
        acknowledge(2);

        // DI: hold INT_n low (it must stay masked), then pulse NMI_n.
        wait (leds === 8'h33);
        @(negedge clk);
        int_n = 0;
        repeat (60) @(negedge clk);
        nmi_n = 0;
        repeat (3) @(negedge clk);
        nmi_n = 1;

        wait (leds === 8'h5a && cpu_halt_n === 1'b0);
        repeat (100) @(negedge clk); // INT_n is still low; the final HALT must hold.
        while (in_cycle) @(negedge clk);

        for (int i = 0; i < 4096; i++)
            if (shadow_set[i] && fabric.ram[i] !== shadow[i])
                $fatal(1, "RAM %h holds %h, accepted write was %h", 16'h1000 + i, fabric.ram[i], shadow[i]);
        if (cpu_halt_n !== 1'b0 || leds !== 8'h5a || led_writes != LED_STEPS ||
            acks != 2 || halted_acks != 1 || wait_acks != 1 ||
            int_entries != 2 || nmi_entries != 1 || returns != 3 ||
            cycles != accepts || accepts != responses || expect_fetch || push_hi_seen ||
            fabric.ram[12'h000] !== 8'd2 || fabric.ram[12'h001] !== 8'd1 ||
            {fabric.ram[12'hffb], fabric.ram[12'hffa]} !== 16'h5aa5 ||
            wait_edges == 0 || refresh_edges == 0 || req_stalls == 0 || rsp_stalls == 0 ||
            stack_stalls == 0) begin
            $display("HALT_n=%b LED=%h LED writes=%0d INTA=%0d (%0d halted, %0d raised in WAIT)",
                     cpu_halt_n, leds, led_writes, acks, halted_acks, wait_acks);
            $display("INT/NMI entries=%0d/%0d returns=%0d", int_entries, nmi_entries, returns);
            $display("cycles/requests/responses=%0d/%0d/%0d stalls req/rsp/stack=%0d/%0d/%0d",
                     cycles, accepts, responses, req_stalls, rsp_stalls, stack_stalls);
            $fatal(1, "Bad interrupt diagnostic completion");
        end
        $display("PASS tb_t80s_interrupt: IM 1 INT in HALT and in a wait state, masked INT, NMI; LED=%h, HALT",
                 leds);
        $display("  INTA=%0d (%0d halted, %0d raised in WAIT; %0d edges, no request or WAIT), RETI/RETN=%0d",
                 acks, halted_acks, wait_acks, inta_edges, returns);
        $display("  CPU data cycles=%0d requests=%0d responses=%0d", cycles, accepts, responses);
        $display("  WAIT=%0d RFSH=%0d edges; injected stalls req/rsp=%0d/%0d (%0d on stack accesses)",
                 wait_edges, refresh_edges, req_stalls, rsp_stalls, stack_stalls);
        $finish;
    end

    initial begin
        #200_000;
        $fatal(1, "Interrupt watchdog: A=%h LED=%h HALT_n=%b INTA=%0d LED writes=%0d",
               cpu_addr, leds, cpu_halt_n, acks, led_writes);
    end
endmodule
