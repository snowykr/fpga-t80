module tb_de0cv_boot;
    timeunit 1ns;
    timeprecision 1ps;

    logic CLOCK_50 = 0, KEY0 = 1;
    logic [7:0] LEDR;
    // Run from quartus/ to exercise the board wrapper's production ROM path.
    de0cv_boot dut (.*);
    always #10 CLOCK_50 = ~CLOCK_50;

    task automatic await_signature;
        wait (LEDR === 8'ha5);
        @(negedge CLOCK_50);
    endtask

    initial begin
        // A released button at power-up must still produce a boot.
        await_signature();
        KEY0 = 0;
        #1;
        if (dut.rst !== 1'b1) $fatal(1, "KEY0 did not assert reset immediately");
        repeat (3) @(negedge CLOCK_50);
        if (LEDR !== 8'h00) $fatal(1, "LED not cleared while in reset");

        KEY0 = 1;
        @(negedge CLOCK_50);
        if (dut.rst !== 1'b1) $fatal(1, "Reset released on the first clock");
        @(negedge CLOCK_50);
        if (dut.rst !== 1'b0) $fatal(1, "Reset did not release on the second clock");
        await_signature();
        $display("PASS tb_de0cv_boot: power-up and KEY0 reset both reach LED 0xA5");
        $finish;
    end

    initial begin
        #20000;
        $fatal(1, "DE0-CV boot watchdog expired, LED=%h", LEDR);
    end
endmodule
