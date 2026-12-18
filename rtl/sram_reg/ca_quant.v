// ---------------------------------------------------------------------------
// ca_quant : one rescaling unit, 2-stage pipeline
//   out = min( (acc*M + (s>0 ? 2^(s-1) : 0)) >> s , 255 )
//   input at cycle t  ->  q valid at cycle t+2
// m and s are job constants (latched by the controller), so no valid is needed.
// ---------------------------------------------------------------------------
module ca_quant (
    input  wire        clk,
    input  wire [23:0] acc,
    input  wire [7:0]  m,
    input  wire [4:0]  s,
    output reg  [7:0]  q
);
    reg  [31:0] prod;                                   // stage 1: acc * M (< 2^32)
    wire [32:0] rnd = (s == 5'd0) ? 33'd0 : (33'd1 << (s - 5'd1));
    wire [32:0] sum = {1'b0, prod} + rnd;               // 33-bit sum
    wire [32:0] sh  = sum >> s;

    always @(posedge clk) begin
        prod <= acc * m;                                // stage 1
        q    <= (|sh[32:8]) ? 8'hFF : sh[7:0];          // stage 2: round, shift, clamp
    end
endmodule
