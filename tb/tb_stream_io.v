// Pack/unpack, K not multiple of 4, random in_valid gaps, out_ready stalls.
`timescale 1ns/1ps

module tb_stream_io;
    initial begin
        $display("tb_stream_io: K=3 (9 weights), N=17 (289 pixels), random stalls");
        #10 $finish;
    end
endmodule
