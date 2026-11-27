`timescale 1ns/1ps
// =====================================================================================================
// tb_input_path.v  --  integration testbench: conv_accel (top) + ca_input_side + SRAM macros
//                      (Icarus, Verilog-2005)
// -----------------------------------------------------------------------------------------------------
// Device under test: the real top module rtl/conv_accel.v (integration stage 1) with the TEMPORARY
// controller (rtl/controller_temp.v), the input side and the five PDK SRAM macro models inside it.
// Jobs and the input stream go in through the TOP-LEVEL PORTS, like the course kit testbench: start is
// held with a stable configuration until ready; the configuration changes to random values after
// acceptance; inputs change on falling edges; random gaps on in_valid; junk on in_data while
// in_valid = 0 and after the last word.  The temporary controller pulses done when the input is stored.
//
// The blocks not built yet are played by this testbench, which drives their (tied-off) wires inside the
// top with force:
//   * LOADER     : a second read on port 0 of a random image bank (port0_read_percent % of the cycles),
//                  which also makes the input side wait (p0_busy): real port conflicts
//   * READ-BACK  : port 1 reads every word of every completed image row (image_rows_stored),
//                  AUX port 1 reads every kernel word after kernel_stored
// Every word read through an SRAM port is compared with the expected pixels / kernel words.
//
// Checks (each error prints the time and the job number):
//   * reset         : in_ready, out_valid, ready, done are 0 while rst_n = 0
//   * job control   : ready = 0 from acceptance to done (base design); done exactly one cycle, once per
//                     job, only after every input word was taken and the kernel and every row are stored
//   * input stream  : in_ready never X, never 1 outside a job, no word taken after the job's last word,
//                     a waiting word is held until it is taken (stream rule)
//   * port 0 rule   : the input side never writes a bank whose port 0 the loader reads in that cycle
//   * read data     : every port-0, port-1 and AUX read of a stored word returns the right bytes
//   * completeness  : every job gets its done within the time limit, and every pixel of the job is read
//                     back through port 1 and every kernel word through AUX port 1
//
// usage (from the repository root):  sh scripts/sim/run_tb_input_path.sh  [+seed=<n>] [+vcd]
// =====================================================================================================
module tb_input_path;
    // ---------------------------------------------------------------- clock, reset
    reg     clk = 1'b0, rst_n = 1'b0;
    always #5 clk = ~clk;                           // 10 ns period (the macro model's read delay is 3 ns)
    integer cycle_count = 0;
    always @(posedge clk) cycle_count <= cycle_count + 1;

    // ---------------------------------------------------------------- top-level ports
    reg  [6:0]  cfg_image_size  = 7'd0;
    reg  [4:0]  cfg_kernel_size = 5'd0;
    reg  [7:0]  cfg_scale       = 8'd0;
    reg  [4:0]  cfg_shift       = 5'd0;
    reg         start           = 1'b0;
    wire        ready, done;
    reg  [31:0] in_data         = 32'd0;
    reg         in_valid        = 1'b0;
    wire        in_ready;
    wire [31:0] out_data;
    wire        out_valid;
    reg         out_ready       = 1'b1;

    conv_accel dut (
        .clk(clk), .rst_n(rst_n),
        .cfg_image_size(cfg_image_size), .cfg_kernel_size(cfg_kernel_size),
        .cfg_scale(cfg_scale), .cfg_shift(cfg_shift),
        .start(start), .ready(ready), .done(done),
        .in_data(in_data), .in_valid(in_valid), .in_ready(in_ready),
        .out_data(out_data), .out_valid(out_valid), .out_ready(out_ready));

    // silence the per-access prints of the SRAM models
    defparam dut.g_img[0].u_img.VERBOSE = 0;
    defparam dut.g_img[1].u_img.VERBOSE = 0;
    defparam dut.g_img[2].u_img.VERBOSE = 0;
    defparam dut.g_img[3].u_img.VERBOSE = 0;
    defparam dut.u_aux.VERBOSE = 0;

    // ---------------------------------------------------------------- the testbench's copies of the
    //                                                                  signals of the blocks not built yet
    reg  [3:0]  drive_port0_read_enable    = 4'd0;
    reg  [31:0] drive_port0_read_address   = 32'd0;
    reg  [3:0]  drive_port1_read_enable    = 4'd0;
    reg  [31:0] drive_port1_read_address   = 32'd0;
    reg         drive_aux_read_enable      = 1'b0;
    reg  [8:0]  drive_aux_read_address     = 9'd0;
    initial begin
        force dut.loader_port0_read_enable  = drive_port0_read_enable;
        force dut.loader_port0_read_address = drive_port0_read_address;
        force dut.loader_port1_read_enable  = drive_port1_read_enable;
        force dut.loader_port1_read_address = drive_port1_read_address;
        force dut.aux_port1_read_enable     = drive_aux_read_enable;
        force dut.aux_port1_read_address    = drive_aux_read_address;
    end

    // ---------------------------------------------------------------- test data of the current job
    reg  [7:0]  kernel_weights     [0:255];         // K*K weights, row-major
    reg  [7:0]  image_pixels       [0:4095];        // N*N pixels, row-major
    reg  [31:0] input_stream_words [0:1087];        // the packed input stream: kernel words, then image words
    integer     image_size_N, kernel_size_K;
    integer     kernel_words, total_input_words, sram_words_per_row;
    integer     random_seed, input_gap_percent, port0_read_percent;
    integer     job_number = 0;

    function [7:0] pick_value(input integer pattern, input integer index);
        begin
            case (pattern)
                0:       pick_value = $random(random_seed);   // random 0..255
                1:       pick_value = index;                  // ramp: pixel index (easy to read in waveforms)
                2:       pick_value = 8'hFF;                  // all 255
                default: pick_value = 8'h00;                  // all 0 (after an all-255 job: finds missing writes)
            endcase
        end
    endfunction

    task make_job(input integer N, input integer K, input integer pattern);
        integer i;
        begin
            for (i = 0; i < K*K; i = i + 1) kernel_weights[i] = pick_value(pattern, i);
            for (i = 0; i < N*N; i = i + 1) image_pixels[i]   = pick_value(pattern, i);
            kernel_words       = (K*K + 3) / 4;
            total_input_words  = kernel_words + (N*N + 3) / 4;
            sram_words_per_row = (N + 3) / 4;
            for (i = 0; i < total_input_words; i = i + 1) input_stream_words[i] = 32'd0;  // unused bytes = 0
            for (i = 0; i < K*K; i = i + 1)
                input_stream_words[i/4][8*(i%4) +: 8] = kernel_weights[i];
            for (i = 0; i < N*N; i = i + 1)
                input_stream_words[kernel_words + i/4][8*(i%4) +: 8] = image_pixels[i];
        end
    endtask

    function integer random_below(input integer limit);          // 0 .. limit-1
        begin
            random_below = ($random(random_seed) & 32'h7fffffff) % limit;
        end
    endfunction

    // expected byte number byte_index of SRAM word (bank, address) of the current job, or -1 if that byte
    // is not an image pixel.  address = {y[5:2], x[5:2]}, byte = x & 3, bank = (y + (y>>2)) & 3,
    // so y[1:0] = (bank - y[3:2]) & 3
    function integer expected_byte(input integer bank, input integer address, input integer byte_index);
        integer row_y, column_x;
        begin
            row_y    = (address >> 4) * 4 + ((bank - ((address >> 4) & 3)) & 3);
            column_x = (address & 15) * 4 + byte_index;
            if (column_x < image_size_N && row_y < image_size_N)
                expected_byte = image_pixels[row_y * image_size_N + column_x];
            else
                expected_byte = -1;
        end
    endfunction

    // ---------------------------------------------------------------- error reporting
    integer error_count = 0;
    task automatic report_error(input [8*80-1:0] message);
        begin
            error_count = error_count + 1;
            if (error_count <= 25)
                $display("  ERROR t=%0t cycle %0d job %0d: %0s", $time, cycle_count, job_number, message);
            if (error_count == 25) begin
                $display("too many errors, stopping");
                $display("RESULT: FAIL");
                $finish;
            end
        end
    endtask

    // ---------------------------------------------------------------- drivers (falling edges)
    integer next_word_index      = 0;               // next input word to send
    reg     stream_active        = 1'b0;            // the current job's words are being offered
    reg     word_taken_last_edge = 1'b0;            // a word was transferred at the last rising edge
    reg     loader_reads_active  = 1'b0;            // loader stand-in on (port-0 reads)
    reg     readback_active      = 1'b0;            // port-1 / AUX read-back on
    integer readback_row = 0, readback_word = 0, readback_kernel_word = 0;
    integer port0_read_bank = 0, port1_read_bank = 0;
    reg     port0_read_is_checked = 1'b0, port1_read_is_checked = 1'b0, aux_read_is_checked = 1'b0;
    integer pick_row, pick_word, pick_bank;
    always @(posedge clk) word_taken_last_edge <= in_valid && in_ready;
    always @(negedge clk) begin
        // ---- input stream (top-level ports)
        if (stream_active) begin
            if (word_taken_last_edge) next_word_index = next_word_index + 1;
            if (next_word_index < total_input_words) begin
                if (!(in_valid && !word_taken_last_edge)) begin          // no word is waiting: choose
                    if (random_below(100) < input_gap_percent) begin
                        in_valid = 1'b0; in_data = $random(random_seed); // gap: data has no meaning
                    end else begin
                        in_valid = 1'b1; in_data = input_stream_words[next_word_index];
                    end
                end                                                      // else: keep the waiting word
            end else begin
                in_valid = 1'b1; in_data = $random(random_seed);         // junk after the last word
            end
        end else begin
            in_valid = 1'b0; in_data = $random(random_seed);
        end

        // ---- loader stand-in, port 0: a second read of a random row (checked if the row is stored)
        drive_port0_read_enable = 4'd0; drive_port0_read_address = 32'd0; port0_read_is_checked = 1'b0;
        if (loader_reads_active && random_below(100) < port0_read_percent) begin
            if (dut.image_rows_stored > 0) begin
                pick_row = random_below(dut.image_rows_stored);           // a stored row: data is checked
                port0_read_is_checked = 1'b1;
            end else
                pick_row = random_below(image_size_N);                    // nothing stored yet: conflict only
            pick_word = random_below(sram_words_per_row);
            pick_bank = (pick_row + (pick_row >> 2)) & 3;
            drive_port0_read_enable[pick_bank] = 1'b1;
            drive_port0_read_address[8*pick_bank +: 8] = (pick_row >> 2) * 16 + pick_word;
            port0_read_bank = pick_bank;
        end

        // ---- read-back, port 1: every word of every stored row, in order
        drive_port1_read_enable = 4'd0; drive_port1_read_address = 32'd0; port1_read_is_checked = 1'b0;
        if (readback_active && readback_row < image_size_N && readback_row < dut.image_rows_stored) begin
            pick_bank = (readback_row + (readback_row >> 2)) & 3;
            drive_port1_read_enable[pick_bank] = 1'b1;
            drive_port1_read_address[8*pick_bank +: 8] = (readback_row >> 2) * 16 + readback_word;
            port1_read_bank = pick_bank; port1_read_is_checked = 1'b1;
            readback_word = readback_word + 1;
            if (readback_word == sram_words_per_row) begin
                readback_word = 0; readback_row = readback_row + 1;
            end
        end

        // ---- read-back, AUX port 1: every kernel word once the kernel is stored
        drive_aux_read_enable = 1'b0; drive_aux_read_address = 9'd0; aux_read_is_checked = 1'b0;
        if (readback_active && dut.kernel_stored && readback_kernel_word < kernel_words) begin
            drive_aux_read_enable = 1'b1; drive_aux_read_address = readback_kernel_word;
            aux_read_is_checked = 1'b1;
            readback_kernel_word = readback_kernel_word + 1;
        end
    end

    // ---------------------------------------------------------------- monitor (rising edges)
    // A read is sampled by the macro at rising edge E; its data is on the read-data output from the
    // falling edge after E until 1 ns after edge E+1, so it is checked at E+1.
    reg         port0_check_now = 1'b0, port1_check_now = 1'b0, aux_check_now = 1'b0;
    integer     port0_check_bank, port0_check_address, port1_check_bank, port1_check_address;
    integer     aux_check_address;
    reg         word_waiting = 1'b0;
    reg  [31:0] waiting_word_data;
    integer     input_stall_cycles = 0, port0_reads = 0, port1_reads = 0, aux_reads = 0;
    integer     writes_waiting_for_port0 = 0;
    reg         job_in_progress = 1'b0;             // between the accept edge and done
    integer     done_pulses = 0, accept_cycle = 0, done_cycle = 0;
    integer     byte_index, expected;
    reg  [31:0] read_word;
    always @(posedge clk) begin
        if (!rst_n) begin
            if (in_ready !== 1'b0 || out_valid !== 1'b0 || ready !== 1'b0 || done !== 1'b0)
                report_error("in_ready / out_valid / ready / done not 0 during reset");
        end else begin
            // ---- data of the reads sampled at the previous edge
            if (port0_check_now) begin
                read_word = dut.image_bank_port0_read_data[32*port0_check_bank +: 32];
                for (byte_index = 0; byte_index < 4; byte_index = byte_index + 1) begin
                    expected = expected_byte(port0_check_bank, port0_check_address, byte_index);
                    if (expected >= 0 && read_word[8*byte_index +: 8] !== expected)
                        report_error("port 0 read returned a wrong pixel");
                end
            end
            if (port1_check_now) begin
                read_word = dut.image_bank_port1_read_data[32*port1_check_bank +: 32];
                for (byte_index = 0; byte_index < 4; byte_index = byte_index + 1) begin
                    expected = expected_byte(port1_check_bank, port1_check_address, byte_index);
                    if (expected >= 0 && read_word[8*byte_index +: 8] !== expected)
                        report_error("port 1 read returned a wrong pixel");
                end
            end
            if (aux_check_now && dut.aux_port1_read_data !== input_stream_words[aux_check_address])
                report_error("AUX port 1 read returned a wrong kernel word");
            // ---- the reads sampled at this edge (checked at the next one)
            port0_check_now     = port0_read_is_checked && (drive_port0_read_enable != 4'd0);
            port0_check_bank    = port0_read_bank;
            port0_check_address = drive_port0_read_address[8*port0_read_bank +: 8];
            port1_check_now     = port1_read_is_checked;
            port1_check_bank    = port1_read_bank;
            port1_check_address = drive_port1_read_address[8*port1_read_bank +: 8];
            aux_check_now       = aux_read_is_checked;
            aux_check_address   = drive_aux_read_address;
            if (drive_port0_read_enable != 4'd0) port0_reads = port0_reads + 1;
            if (port1_read_is_checked)           port1_reads = port1_reads + 1;
            if (aux_read_is_checked)             aux_reads   = aux_reads + 1;
            // ---- port 0 rule: the loader has priority; the input side must not write that bank
            if ((dut.input_side_image_write_enable & drive_port0_read_enable) != 4'd0)
                report_error("input side wrote a bank whose port 0 the loader reads");
            if ((dut.u_in.q0_valid && drive_port0_read_enable[dut.u_in.q0_bank]) ||
                (dut.u_in.q1_valid && drive_port0_read_enable[dut.u_in.q1_bank]))
                writes_waiting_for_port0 = writes_waiting_for_port0 + 1;
            // ---- input stream
            if (in_ready !== 1'b0 && in_ready !== 1'b1) report_error("in_ready is X or Z");
            if (in_ready && !dut.job_running)         report_error("in_ready = 1 while no job is running");
            if (stream_active && in_valid && in_ready && next_word_index >= total_input_words)
                report_error("a word was taken after the last input word of the job");
            if (word_waiting && (!in_valid || in_data !== waiting_word_data))
                report_error("testbench broke the stream rule (internal error)");
            word_waiting      = in_valid && !in_ready && stream_active && next_word_index < total_input_words;
            waiting_word_data = in_data;
            if (word_waiting) input_stall_cycles = input_stall_cycles + 1;
            // ---- job control (top-level ready / done)
            if (job_in_progress && ready) report_error("ready = 1 while a job is running (base design)");
            if (start && ready) begin job_in_progress = 1'b1; accept_cycle = cycle_count; end
            if (done !== 1'b0 && done !== 1'b1) report_error("done is X or Z");
            if (done) begin
                if (!job_in_progress)                       report_error("done with no job running");
                if (next_word_index < total_input_words)    report_error("done before every input word was taken");
                if (dut.image_rows_stored != image_size_N || !dut.kernel_stored)
                    report_error("done before the kernel and every image row are stored");
                done_pulses = done_pulses + 1; done_cycle = cycle_count;
                job_in_progress = 1'b0;
            end
        end
    end

    // ---------------------------------------------------------------- one job
    integer jobs_failed = 0;
    task run_job(input integer N, input integer K, input integer pattern,
                 input integer gap_percent, input integer read_percent);
        integer wait_cycles, errors_before, stalls_before, port0_before, port1_before, waits_before;
        integer done_before;
        begin
            job_number    = job_number + 1;
            errors_before = error_count;   stalls_before = input_stall_cycles;
            port0_before  = port0_reads;   port1_before  = port1_reads;
            waits_before  = writes_waiting_for_port0;  done_before = done_pulses;
            make_job(N, K, pattern);
            image_size_N = N; kernel_size_K = K;
            input_gap_percent = gap_percent; port0_read_percent = read_percent;
            // request the job through the ports, like the kit testbench: start held with a stable
            // configuration until the job is accepted (start = ready = 1 at a rising edge)
            @(negedge clk);
            repeat (random_below(4)) @(negedge clk);                 // random start delay
            cfg_image_size = N; cfg_kernel_size = K;
            cfg_scale = $random(random_seed); cfg_shift = $random(random_seed);
            start = 1'b1;
            @(posedge clk);
            while (ready !== 1'b1) @(posedge clk);                   // accepted on this edge
            @(negedge clk);
            start = 1'b0;
            cfg_image_size = $random(random_seed); cfg_kernel_size = $random(random_seed);  // may change now
            cfg_scale = $random(random_seed); cfg_shift = $random(random_seed);
            next_word_index = 0; readback_row = 0; readback_word = 0; readback_kernel_word = 0;
            stream_active = 1'b1; loader_reads_active = 1'b1; readback_active = 1'b1;
            // wait for done (the temporary controller pulses it when the input is stored)
            wait_cycles = 0;
            while (done_pulses == done_before && wait_cycles < 100000) begin
                @(negedge clk); wait_cycles = wait_cycles + 1;
            end
            if (wait_cycles >= 100000) report_error("timeout: no done");
            loader_reads_active = 1'b0;
            // wait for the read-back of the last rows and of the kernel
            wait_cycles = 0;
            while ((readback_row < image_size_N || readback_kernel_word < kernel_words) &&
                   wait_cycles < 10000) begin
                @(negedge clk); wait_cycles = wait_cycles + 1;
            end
            if (wait_cycles >= 10000) report_error("timeout: read-back did not finish");
            repeat (3) @(negedge clk);              // last read checked; junk still offered
            stream_active = 1'b0; readback_active = 1'b0;
            if (done_pulses != done_before + 1) report_error("done did not pulse exactly once for the job");
            if (error_count != errors_before) jobs_failed = jobs_failed + 1;
            $display("job %3d  N=%2d K=%2d  data=%s  gaps=%2d%%  port0-reads=%2d%%  words=%4d  accept->done=%5d  stalls=%4d  p0=%4d  p1=%4d  waits=%4d  %s",
                     job_number, N, K, (pattern == 0) ? "random" : (pattern == 1) ? "ramp  " :
                     (pattern == 2) ? "all255" : "all0  ", gap_percent, read_percent, total_input_words,
                     done_cycle - accept_cycle, input_stall_cycles - stalls_before,
                     port0_reads - port0_before, port1_reads - port1_before,
                     writes_waiting_for_port0 - waits_before,
                     (error_count == errors_before) ? "PASS" : "FAIL");
        end
    endtask

    // ---------------------------------------------------------------- test plan
    integer n, k;
    initial begin
        if (!$value$plusargs("seed=%d", random_seed)) random_seed = 1;
        if ($test$plusargs("vcd")) begin
            $dumpfile("tb/results/integration/tb_input_path.vcd");
            $dumpvars(0, tb_input_path);
        end
        $display("tb_input_path: seed %0d", random_seed);
        repeat (3) @(posedge clk);                  // outputs checked while rst_n = 0
        #2 rst_n = 1'b1;                            // released between clock edges

        // A: reference shapes, no input gaps, no port-0 reads
        run_job(16,  2, 0, 0, 0);
        run_job(64,  3, 0, 0, 0);
        run_job(64, 16, 0, 0, 0);
        run_job(19,  3, 1, 0, 0);
        // B: every N from 16 to 64 (every N mod 4, every row length), K cycling 2..16,
        //    input gaps 30 %, loader second read on port 0 in 20 % of the cycles
        for (n = 16; n <= 64; n = n + 1) run_job(n, 2 + (n % 15), 0, 30, 20);
        // C: every K from 2 to 16 at N = 17 and N = 63, input gaps 50 %, port-0 reads 40 %
        for (k = 2; k <= 16; k = k + 1) begin
            run_job(17, k, 0, 50, 40);
            run_job(63, k, 0, 50, 40);
        end
        // D: stale data: all-255 job, then all-0 job of the same size
        run_job(37,  5, 2, 20, 20);
        run_job(37,  5, 3, 20, 20);
        run_job(64, 16, 2,  0,  0);
        run_job(64, 16, 3, 10, 10);
        // E: port-0 reads in 90 % of the cycles, no input gaps: the most port conflicts
        run_job(19,  4, 0, 0, 90);
        run_job(23,  7, 0, 0, 90);
        run_job(18, 16, 0, 0, 90);
        run_job(64,  2, 0, 0, 90);

        $display("-----------------------------------------------------------------------------------------");
        $display("jobs: %0d   failed: %0d   errors: %0d   port-0 reads: %0d   port-1 reads: %0d   AUX reads: %0d   input stalls: %0d   writes waiting for port 0: %0d",
                 job_number, jobs_failed, error_count, port0_reads, port1_reads, aux_reads,
                 input_stall_cycles, writes_waiting_for_port0);
        if (error_count == 0) $display("RESULT: PASS");
        else                  $display("RESULT: FAIL");
        $finish;
    end

    // ---------------------------------------------------------------- watchdog
    initial begin
        #300_000_000;
        $display("ERROR: global timeout");
        $display("RESULT: FAIL");
        $finish;
    end
endmodule
