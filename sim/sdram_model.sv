module sdram_model #(
    parameter integer RAS = 3,
    parameter integer WORDS = 512
) (
    input  logic        clk,
    input  logic        rst,
    input  logic        init_done,
    input  logic        req_valid,
    input  logic        rsp_valid,
    input  logic        rsp_ready,

    input  logic        sdram_cke,
    input  logic        sdram_cs_n,
    input  logic        sdram_ras_n,
    input  logic        sdram_cas_n,
    input  logic        sdram_we_n,
    input  logic [12:0] sdram_addr,
    input  logic [1:0]  sdram_ba,
    input  logic [1:0]  sdram_dqm,
    input  logic [15:0] sdram_dq_out,
    input  logic        sdram_dq_oe,
    output logic [15:0] sdram_dq_in
);
    timeunit 1ns;
    timeprecision 1ps;

    // Independent model requirements for the illustrative 50 MHz configuration.
    localparam integer POWERUP = 10000, RCD = 2, WR = 3, RP = 2;
    localparam integer RFC = 5, MRD = 2, RC = 4, CL = 2;
    localparam integer REF_LIMIT = 390; // 7.8 us at 50 MHz
    localparam integer RAS_MAX = 5000;  // 100 us at 50 MHz: longest a row may stay open
    localparam integer RECOVERY_BOUND = 365 + ((RAS > 5) ? RAS - 5 : 0);
    localparam logic [3:0] NOP = 4'b0111, ACT = 4'b0011, RD = 4'b0101;
    localparam logic [3:0] WR_CMD = 4'b0100, PRE = 4'b0010, REF = 4'b0001, MRS = 4'b0000;
    wire [3:0] command = sdram_cs_n ? NOP :
        {sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n};

    // Sparse x16 array keyed by the actual pin-level bank, open row and column.
    logic [24:0] word_addr [0:WORDS-1];
    logic [15:0] word_data [0:WORDS-1];
    int word_count = 0;
    function automatic integer find_word(input logic [24:0] key);
        find_word = -1;
        for (int i = 0; i < word_count; i++)
            if (word_addr[i] == key) find_word = i;
    endfunction

    // Testbench observer: {bank, row, column, byte lane}.
    function automatic logic [7:0] peek_byte(input logic [25:0] addr);
        int index;
        index = find_word(addr[25:1]);
        peek_byte = index < 0 ? 8'hxx :
                    (addr[0] ? word_data[index][15:8] : word_data[index][7:0]);
    endfunction

    logic [3:0] bank_open = 4'b0000;
    logic [12:0] open_row [0:3];
    int activated_at [0:3];
    int wrote_at [0:3];
    int bank_ready_at [0:3];
    initial begin
        for (int b = 0; b < 4; b++) begin
            activated_at[b] = -RC;
            wrote_at[b] = -WR;
            bank_ready_at[b] = 0;
        end
    end
    int tick = 0;
    int enabled_nops = 0;
    int init_step = 0;
    int global_ready_at = 0;
    int mode_at = 0;
    int refreshed_at = 0;
    logic refresh_prepared = 1'b0;
    int read_at = -1;
    logic [15:0] read_word;
    logic [1:0] dqm_d1 = '0;
    logic model_dq_oe = 1'b0;
    logic [15:0] model_dq;
    int initializations = 0;
    int idle_refreshes = 0, traffic_refreshes = 0, stalled_refreshes = 0;
    int max_refresh_gap = 0;

    assign sdram_dq_in = model_dq_oe ? model_dq : 16'hzzzz;

    // At the rising edge, sample command/write pins as the memory does. Read
    // data is launched after edge READ+CL-1, is valid only at edge READ+CL,
    // and is otherwise undriven (Z), so a late capture reads Z. DQM sampled
    // at the READ edge masks that data (two-cycle read-DQM latency).
    always @(posedge clk) begin : device
        int index;
        int bank;
        logic [24:0] key;

        tick = tick + 1;
        dqm_d1 <= sdram_dqm;
        model_dq_oe <= 1'b0;
        if ((sdram_cke !== 1'b0 && sdram_cke !== 1'b1) || (!sdram_cke && !rst) ||
            sdram_dq_oe !== (command == WR_CMD) || (model_dq_oe && sdram_dq_oe))
            $fatal(1, "CKE / DQ direction error at cycle %0d", tick);
        for (int b = 0; b < 4; b++)
            if (bank_open[b] && tick - activated_at[b] > RAS_MAX)
                $fatal(1, "Bank %0d row open longer than tRAS(max) at cycle %0d", b, tick);

        // The device sees only its pins. The controller may hold CKE low only
        // for a reset before its first initialization completes; this model
        // then requires the whole power-up sequence again. With CKE high,
        // reset is invisible here and every timing rule keeps applying,
        // including the refresh deadline.
        if (!sdram_cke) begin
            if (command !== NOP) $fatal(1, "SDRAM command with CKE low");
            if (|bank_open) $fatal(1, "CKE dropped with an open row");
            enabled_nops = 0;
            init_step = 0;
            read_at = -1;
            refresh_prepared = 1'b0;
        end else begin
            if (tick == read_at) begin
                model_dq_oe <= 1'b1;
                model_dq <= {dqm_d1[1] ? 8'hzz : read_word[15:8],
                             dqm_d1[0] ? 8'hzz : read_word[7:0]};
            end

            if (init_done && (init_step != 4 || tick - mode_at < MRD))
                $fatal(1, "init_done before SDRAM initialization");
            if (init_step == 4 && (tick - refreshed_at + RFC > REF_LIMIT ||
                                  tick - refreshed_at + RFC > RECOVERY_BOUND))
                $fatal(1, "Refresh deadline missed at cycle %0d (last REF %0d)", tick, refreshed_at);

            if (command == NOP) begin
                enabled_nops = enabled_nops + 1;
            end else begin
                if ((^{command, sdram_addr, sdram_ba, sdram_dqm}) === 1'bx)
                    $fatal(1, "Unknown SDRAM pins on active command");
                if (tick < global_ready_at)
                    $fatal(1, "Command %b violated tRFC/tMRD at cycle %0d", command, tick);
                if (init_step != 4) begin
                    case (init_step)
                        0: if (enabled_nops < POWERUP || command != PRE || !sdram_addr[10])
                               $fatal(1, "Expected power-up NOPs followed by PRE-all");
                        1, 2: if (command != REF)
                                  $fatal(1, "Expected initialization refresh %0d", init_step);
                        3: if (command != MRS)
                               $fatal(1, "Expected mode register set");
                        default: $fatal(1, "Unexpected initialization phase");
                    endcase
                end

                bank = int'(sdram_ba);
                case (command)
                    ACT: begin
                        if (refresh_prepared) $fatal(1, "ACT interrupted PRE-all/REF sequence");
                        if (|bank_open || tick < bank_ready_at[bank] || tick - activated_at[bank] < RC)
                            $fatal(1, "ACT with open bank or violated tRP/tRC, bank %0d", bank);
                        bank_open[bank] = 1'b1;
                        open_row[bank] = sdram_addr;
                        activated_at[bank] = tick;
                    end
                    RD, WR_CMD: begin
                        if (!bank_open[bank] || tick - activated_at[bank] < RCD || sdram_addr[12:10] != 0)
                            $fatal(1, "Invalid READ/WRITE (row/column mode/tRCD), bank %0d", bank);
                        key = {sdram_ba, open_row[bank], sdram_addr[9:0]};
                        index = find_word(key);
                        if (command == RD) begin
                            read_at = tick + CL - 1;
                            read_word = index < 0 ? 16'hxxxx : word_data[index];
                        end else begin
                            if (index < 0) begin
                                if (word_count == WORDS) $fatal(1, "Sparse SDRAM model is full");
                                index = word_count;
                                word_count = word_count + 1;
                                word_addr[index] = key;
                                word_data[index] = 16'hxxxx;
                            end
                            if (!sdram_dqm[0]) word_data[index][7:0] = sdram_dq_out[7:0];
                            if (!sdram_dqm[1]) word_data[index][15:8] = sdram_dq_out[15:8];
                            wrote_at[bank] = tick;
                        end
                    end
                    PRE: begin
                        if (sdram_addr[10] && init_step == 4) begin
                            if (refresh_prepared || |bank_open)
                                $fatal(1, "Periodic PRE-all interrupted an open transaction/refresh");
                            refresh_prepared = 1'b1;
                        end
                        if (!sdram_addr[10] && !bank_open[bank])
                            $fatal(1, "Unexpected single-bank PRE of closed bank");
                        for (int b = 0; b < 4; b++) begin
                            if (sdram_addr[10] || b == bank) begin
                                if (tick < bank_ready_at[b] || (bank_open[b] &&
                                    (tick - activated_at[b] < RAS || tick - wrote_at[b] < WR || tick <= read_at)))
                                    $fatal(1, "PRE violated tRP/tRAS/tWR/read burst timing, bank %0d", b);
                                bank_open[b] = 1'b0;
                                bank_ready_at[b] = tick + RP;
                            end
                        end
                    end
                    REF, MRS: begin
                        if (|bank_open) $fatal(1, "REF/MRS with an open bank");
                        for (int b = 0; b < 4; b++)
                            if (tick < bank_ready_at[b]) $fatal(1, "REF/MRS violated tRP");
                        if (command == REF) begin
                            if (init_step == 4) begin
                                if (!refresh_prepared) $fatal(1, "Periodic REF without PRE-all");
                                refresh_prepared = 1'b0;
                                if (tick - refreshed_at > max_refresh_gap)
                                    max_refresh_gap = tick - refreshed_at;
                                if (rsp_valid && !rsp_ready) stalled_refreshes = stalled_refreshes + 1;
                                else if (req_valid) traffic_refreshes = traffic_refreshes + 1;
                                else idle_refreshes = idle_refreshes + 1;
                            end
                            refreshed_at = tick;
                            global_ready_at = tick + RFC;
                        end else begin
                            if (init_step != 3 || sdram_addr != 13'h020 || sdram_ba != 2'b00)
                                $fatal(1, "Unexpected MRS: BA=%b A=%h; expected BL=1, CL=2", sdram_ba, sdram_addr);
                            mode_at = tick;
                            global_ready_at = tick + MRD;
                            initializations = initializations + 1;
                        end
                    end
                    default: $fatal(1, "Unknown or unsupported SDRAM command %b", command);
                endcase
                if (init_step != 4) init_step = init_step + 1;
            end
        end
    end
endmodule
