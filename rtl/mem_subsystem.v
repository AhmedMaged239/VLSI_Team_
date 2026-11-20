// ============================================================================
// Module: mem_subsystem
// Style:  Verilog-2005
//
// Recommended starter map (6 KB total, under the 8 KB cap):
//   SRAM 0 (2 KB): image bytes 0..2047   (rows 0..31 if N=64, 4 bytes/word)
//   SRAM 1 (2 KB): image bytes 2048..4095
//   SRAM 2 (2 KB): words 0..63 = kernel (256 B); words 64..511 = K>8 psums
//
// sky130_sram_2kbyte_1rw1r_32x512_8:
//   Port 0 R/W, Port 1 RO. csb/web active-LOW. 1-cycle read latency.
// ============================================================================
module mem_subsystem (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        wr_valid,
    input  wire        wr_is_kernel,
    input  wire [11:0] wr_byte_addr,
    input  wire [7:0]  wr_byte_data,
    output wire        wr_ready,

    input  wire        kern_rd_en,
    input  wire [7:0]  kern_rd_byte_addr,
    output wire [7:0]  kern_rd_data,

    input  wire        img_rd_en,
    input  wire [11:0] img_rd_byte_addr,
    output wire [7:0]  img_rd_data,

    input  wire        psum_rd_en,
    input  wire [5:0]  psum_rd_idx,
    output wire [23:0] psum_rd_data,
    input  wire        psum_wr_en,
    input  wire [5:0]  psum_wr_idx,
    input  wire [23:0] psum_wr_data
);

    // TODO: decode byte addr -> SRAM select, word addr [8:0], byte offset,
    // active-low wmask0, and 1-cycle delayed mux of dout bytes.
    // wr_ready must drop on true port contention.
    assign wr_ready = 1'b1;

    wire        sram0_csb0, sram0_web0;
    wire [3:0]  sram0_wmask0;
    wire [8:0]  sram0_addr0;
    wire [31:0] sram0_din0, sram0_dout0;
    wire        sram0_csb1;
    wire [8:0]  sram0_addr1;
    wire [31:0] sram0_dout1;

    wire        sram1_csb0, sram1_web0;
    wire [3:0]  sram1_wmask0;
    wire [8:0]  sram1_addr0;
    wire [31:0] sram1_din0, sram1_dout0;
    wire        sram1_csb1;
    wire [8:0]  sram1_addr1;
    wire [31:0] sram1_dout1;

    wire        sram2_csb0, sram2_web0;
    wire [3:0]  sram2_wmask0;
    wire [8:0]  sram2_addr0;
    wire [31:0] sram2_din0, sram2_dout0;
    wire        sram2_csb1;
    wire [8:0]  sram2_addr1;
    wire [31:0] sram2_dout1;

    assign sram0_csb0 = 1'b1; assign sram0_web0 = 1'b1; assign sram0_wmask0 = 4'h0;
    assign sram0_addr0 = 9'd0; assign sram0_din0 = 32'd0;
    assign sram0_csb1 = 1'b1; assign sram0_addr1 = 9'd0;

    assign sram1_csb0 = 1'b1; assign sram1_web0 = 1'b1; assign sram1_wmask0 = 4'h0;
    assign sram1_addr0 = 9'd0; assign sram1_din0 = 32'd0;
    assign sram1_csb1 = 1'b1; assign sram1_addr1 = 9'd0;

    assign sram2_csb0 = 1'b1; assign sram2_web0 = 1'b1; assign sram2_wmask0 = 4'h0;
    assign sram2_addr0 = 9'd0; assign sram2_din0 = 32'd0;
    assign sram2_csb1 = 1'b1; assign sram2_addr1 = 9'd0;

    assign kern_rd_data = 8'd0;
    assign img_rd_data  = 8'd0;
    assign psum_rd_data = 24'd0;

    sky130_sram_2kbyte_1rw1r_32x512_8 u_sram_img_low (
`ifdef USE_POWER_PINS
        .vccd1  (1'b1),
        .vssd1  (1'b0),
`endif
        .clk0   (clk),
        .csb0   (sram0_csb0),
        .web0   (sram0_web0),
        .wmask0 (sram0_wmask0),
        .addr0  (sram0_addr0),
        .din0   (sram0_din0),
        .dout0  (sram0_dout0),
        .clk1   (clk),
        .csb1   (sram0_csb1),
        .addr1  (sram0_addr1),
        .dout1  (sram0_dout1)
    );

    sky130_sram_2kbyte_1rw1r_32x512_8 u_sram_img_high (
`ifdef USE_POWER_PINS
        .vccd1  (1'b1),
        .vssd1  (1'b0),
`endif
        .clk0   (clk),
        .csb0   (sram1_csb0),
        .web0   (sram1_web0),
        .wmask0 (sram1_wmask0),
        .addr0  (sram1_addr0),
        .din0   (sram1_din0),
        .dout0  (sram1_dout0),
        .clk1   (clk),
        .csb1   (sram1_csb1),
        .addr1  (sram1_addr1),
        .dout1  (sram1_dout1)
    );

    sky130_sram_2kbyte_1rw1r_32x512_8 u_sram_kern_psum (
`ifdef USE_POWER_PINS
        .vccd1  (1'b1),
        .vssd1  (1'b0),
`endif
        .clk0   (clk),
        .csb0   (sram2_csb0),
        .web0   (sram2_web0),
        .wmask0 (sram2_wmask0),
        .addr0  (sram2_addr0),
        .din0   (sram2_din0),
        .dout0  (sram2_dout0),
        .clk1   (clk),
        .csb1   (sram2_csb1),
        .addr1  (sram2_addr1),
        .dout1  (sram2_dout1)
    );

endmodule
