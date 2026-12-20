// =====================================================================================================
// ca_icg.v  --  integrated clock gate (POWER, v11)
// gclk = clk while en was 1 at the last falling edge of clk (glitch-free latch + AND).
// Synthesis: the sky130 ICG cell sky130_fd_sc_hd__dlclkp_1.  Simulation: the same latch + AND model.
// =====================================================================================================
module ca_icg (
    input  wire clk,
    input  wire en,
    output wire gclk
);
`ifdef SYNTHESIS
    sky130_fd_sc_hd__dlclkp_1 u_cg (.CLK(clk), .GATE(en), .GCLK(gclk));
`else
    reg en_l;
    /* verilator lint_off LATCH */
    always @(clk or en)
        if (!clk) en_l = en;
    /* verilator lint_on LATCH */
    assign gclk = clk & en_l;
`endif
endmodule
