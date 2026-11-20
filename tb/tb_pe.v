// Unit testbench: single PE MAC, weight shift, stall freeze.
// Owner: Member 1. Compile with iverilog -g2005.
`timescale 1ns/1ps

module tb_pe;
    reg        clk, rst_n, stall, weight_shift_en;
    reg  [7:0] w_in, act_in;
    reg        act_valid_in;
    reg [23:0] psum_in;
    wire [7:0] w_out, act_out;
    wire       act_valid_out;
    wire [23:0] psum_out;

    pe dut (
        .clk(clk), .rst_n(rst_n), .stall(stall), .weight_shift_en(weight_shift_en),
        .w_in(w_in), .w_out(w_out),
        .act_valid_in(act_valid_in), .act_in(act_in),
        .act_valid_out(act_valid_out), .act_out(act_out),
        .psum_in(psum_in), .psum_out(psum_out)
    );

    always #5 clk = ~clk;

    initial begin
        clk = 0; rst_n = 0; stall = 0; weight_shift_en = 0;
        w_in = 0; act_in = 0; act_valid_in = 0; psum_in = 0;
        #20 rst_n = 1;

        // TODO: load weight 2, MAC 3*2 + 1 = 7, then assert stall and check freeze.
        $display("tb_pe: fill in directed cases against hand-computed MACs");
        #100 $finish;
    end
endmodule
