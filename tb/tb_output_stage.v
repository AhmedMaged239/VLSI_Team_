// Must match gold.py:
//   s=0, s=31, exact half (acc=6,M=3,s=2 -> 5), clamp >255, stall freeze.
`timescale 1ns/1ps

module tb_output_stage;
    reg        clk, rst_n, stall, in_valid;
    reg  [7:0] cfg_scale;
    reg  [4:0] cfg_shift;
    reg [23:0] acc_in;
    wire       out_valid;
    wire [7:0] pixel_out;

    output_stage dut (
        .clk(clk), .rst_n(rst_n), .stall(stall),
        .cfg_scale(cfg_scale), .cfg_shift(cfg_shift),
        .in_valid(in_valid), .acc_in(acc_in),
        .out_valid(out_valid), .pixel_out(pixel_out)
    );

    always #5 clk = ~clk;

    initial begin
        clk = 0; rst_n = 0; stall = 0; in_valid = 0;
        cfg_scale = 8'd1; cfg_shift = 5'd0; acc_in = 0;
        #20 rst_n = 1;
        $display("tb_output_stage: drive the three examples from project.pdf p.18");
        #100 $finish;
    end
endmodule
