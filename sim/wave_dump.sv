// Optional waveform capture for any bench. Compile this file as an extra
// top-level root (`iverilog -s <bench> -s wave_dump ...`) and run with
// `vvp <bench>.vvp [-fst] +dumpfile=<path>` to write a VCD (or FST) for
// GTKWave. Without the plusarg it does nothing, so regression results are
// unaffected. `make <target> WAVES=vcd|fst` passes the plusarg for you.
module wave_dump;
    timeunit 1ns;
    timeprecision 1ps;

    string path;

    initial begin
        if ($value$plusargs("dumpfile=%s", path)) begin
            $display("wave_dump: writing %0s", path);
            $dumpfile(path);
            $dumpvars;
        end
    end
endmodule
