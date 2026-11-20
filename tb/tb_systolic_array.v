// Unit testbench: 8x8 array vs a small Python/hand matrix product or 8x8 conv.
`timescale 1ns/1ps

module tb_systolic_array;
    // TODO: instantiate systolic_array, stream skewed activations, check sum_out.
    initial begin
        $display("tb_systolic_array: compare one 8x8 tile against a software reference");
        #10 $finish;
    end
endmodule
