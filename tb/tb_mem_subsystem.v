// Simulate with the PDK Verilog model of sky130_sram_2kbyte_1rw1r_32x512_8.
// Check 1-cycle read latency, byte wmask, kernel vs image vs psum maps.
`timescale 1ns/1ps

module tb_mem_subsystem;
    initial begin
        $display("tb_mem_subsystem: compile with PDK SRAM .v (not listed in rtl/files.f)");
        #10 $finish;
    end
endmodule
