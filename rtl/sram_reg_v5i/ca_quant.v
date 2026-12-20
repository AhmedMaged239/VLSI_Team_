// ---------------------------------------------------------------------------
// ca_quant : one rescaling unit, 2-stage pipeline
//   out = min( (acc*M + (s>0 ? 2^(s-1) : 0)) >> s , 255 )
//   input at cycle t  ->  q valid at cycle t+2
// m and s are job constants (latched by the controller), so no valid is needed.
//
// TIMING/POWER (v4): m, s and the rounding constant are copied into registers LOCAL to this unit
// (one copy per quantiser lane, (* keep *) so synthesis does not merge the 4 identical copies).
// Before, one shift_amount / scale_factor flop drove the shifters and multipliers of all 4 lanes
// through a long buffer tree (~1.7 ns), and the rounding constant 2^(s-1) was decoded in the data
// path.  The copies follow m / s one cycle later; m and s are constant for the whole job and the
// first data reaches this unit many cycles after a job is accepted, so the results are identical.
// ---------------------------------------------------------------------------
module ca_quant (
    input  wire        clk,
    input  wire [23:0] acc,
    input  wire [7:0]  m,
    input  wire [4:0]  s,
    input  wire        en_cfg,              // POWER (v5g): load M / s copies (the cycle after a job accept)
    input  wire        en1, en2,            // POWER (v5g): a value enters stage 1 / 2 this cycle
    output reg  [7:0]  q
);
    reg  [7:0]  m_l;                                    // local copy of M
    reg  [4:0]  s_l;                                    // local copy of s
    reg  [32:0] rnd_l;                                  // local copy of the rounding constant
    // POWER (v5g): every register group is clocked only when it takes a new value (ICG, no hold mux)
    wire clk_cfg, clk_1, clk_2;
    ca_icg u_icg_cfg (.clk(clk), .en(en_cfg), .gclk(clk_cfg));
    ca_icg u_icg_1   (.clk(clk), .en(en1),    .gclk(clk_1));
    ca_icg u_icg_2   (.clk(clk), .en(en2),    .gclk(clk_2));
    (* keep *)
    always @(posedge clk_cfg) begin
        m_l   <= m;
        s_l   <= s;
        rnd_l <= (s == 5'd0) ? 33'd0 : (33'd1 << (s - 5'd1));
    end

    reg  [31:0] prod;                                   // stage 1: acc * M (< 2^32)
    wire [32:0] sum = {1'b0, prod} + rnd_l;             // 33-bit sum
    wire [32:0] sh  = sum >> s_l;

    always @(posedge clk_1) prod <= acc * m_l;                             // stage 1
    always @(posedge clk_2) q    <= (|sh[32:8]) ? 8'hFF : sh[7:0];         // stage 2: round, shift, clamp
endmodule
