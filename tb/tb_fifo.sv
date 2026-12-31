`timescale 1ns/1ps

module tb_fifo;
    localparam int NUM_CASES = 8;
    localparam logic [NUM_CASES*8-1:0] CASE_WIDTHS = {
        8'd32, 8'd8, 8'd16, 8'd12, 8'd8, 8'd4, 8'd1, 8'd8
    };
    localparam logic [NUM_CASES*8-1:0] CASE_DEPTHS = {
        8'd16, 8'd16, 8'd8, 8'd5, 8'd4, 8'd3, 8'd2, 8'd1
    };

    logic [NUM_CASES-1:0] done;
    int                   case_errors [NUM_CASES];
    logic                 start;

    genvar gi;
    generate
        for (gi = 0; gi < NUM_CASES; gi = gi + 1) begin : gen_case
            localparam int WIDTH = int'(CASE_WIDTHS[gi*8 +: 8]);
            localparam int DEPTH = int'(CASE_DEPTHS[gi*8 +: 8]);

            logic             clk;
            logic             rst_n;
            logic             wvalid;
            logic             wready;
            logic [WIDTH-1:0] wdata;
            logic             rvalid;
            logic             rready;
            logic [WIDTH-1:0] rdata;

            fifo #(
                .WIDTH(WIDTH),
                .DEPTH(DEPTH)
            ) dut (
                .i_clk   (clk   ),
                .i_rst_n (rst_n ),
                .i_wvalid(wvalid),
                .o_wready(wready),
                .i_wdata (wdata ),
                .o_rvalid(rvalid),
                .i_rready(rready),
                .o_rdata (rdata )
            );

            logic [WIDTH-1:0] ref_mem [DEPTH];
            int               ref_head;
            int               ref_tail;
            int               ref_count;
            int               errors;

            function automatic logic [WIDTH-1:0] make_data(input int seq);
                return WIDTH'((32'(seq) * 32'h9E37_79B1) ^ 32'hA5A5_5A5A ^ 32'(seq));
            endfunction

            task automatic check_state(input string label);
                logic exp_wready;
                logic exp_rvalid;
                #1;
                exp_wready = (ref_count < DEPTH);
                exp_rvalid = (ref_count > 0);

                if (wready !== exp_wready) begin
                    $display("[FAIL][W=%0d][D=%0d][%s] o_wready expected=%b got=%b (ref_count=%0d)",
                             WIDTH, DEPTH, label, exp_wready, wready, ref_count);
                    errors++;
                end
                if (rvalid !== exp_rvalid) begin
                    $display("[FAIL][W=%0d][D=%0d][%s] o_rvalid expected=%b got=%b (ref_count=%0d)",
                             WIDTH, DEPTH, label, exp_rvalid, rvalid, ref_count);
                    errors++;
                end
                if (exp_rvalid && (rdata !== ref_mem[ref_head])) begin
                    $display("[FAIL][W=%0d][D=%0d][%s] o_rdata expected=%h got=%h (head=%0d count=%0d)",
                             WIDTH, DEPTH, label, ref_mem[ref_head], rdata, ref_head, ref_count);
                    errors++;
                end
            endtask

            task automatic step_cycle(
                input logic             wv,
                input logic [WIDTH-1:0] wd,
                input logic             rr,
                input string            label
            );
                logic do_write;
                logic do_read;

                wvalid = wv;
                wdata  = wd;
                rready = rr;
                check_state(label);

                do_write = wv & (ref_count < DEPTH);
                do_read  = rr & (ref_count > 0);

                #4;
                clk = 1'b1;
                #5;
                clk = 1'b0;

                if (do_write) begin
                    ref_mem[ref_tail] = wd;
                    ref_tail          = (ref_tail + 1) % DEPTH;
                end
                if (do_read) begin
                    ref_head = (ref_head + 1) % DEPTH;
                end
                ref_count = ref_count + (do_write ? 1 : 0) - (do_read ? 1 : 0);
            endtask

            task automatic do_async_reset();
                rst_n     = 1'b0;
                wvalid    = 1'b0;
                wdata     = '0;
                rready    = 1'b0;
                ref_head  = 0;
                ref_tail  = 0;
                ref_count = 0;
                for (int i = 0; i < DEPTH; i++) begin
                    ref_mem[i] = '0;
                end
                #2;
                rst_n = 1'b1;
                #2;
            endtask

            initial begin
                int               seq;
                logic [63:0]      prng;
                logic             rand_wv;
                logic             rand_rr;
                logic [WIDTH-1:0] rand_wd;

                clk             = 1'b0;
                rst_n           = 1'b0;
                wvalid          = 1'b0;
                wdata           = '0;
                rready          = 1'b0;
                ref_head        = 0;
                ref_tail        = 0;
                ref_count       = 0;
                errors          = 0;
                seq             = 1;
                done[gi]        = 1'b0;
                case_errors[gi] = 0;

                wait (start);

                // 1. Reset state check
                do_async_reset();
                check_state("post_reset");

                // 2. Empty read attempts must not underflow count or advance rd_ptr
                for (int c = 0; c < 4; c++) begin
                    step_cycle(1'b0, '0, 1'b1, "empty_read_stall");
                end
                check_state("after_empty_read_stall");

                // 3. Basic fill to full and drain to empty
                for (int i = 0; i < DEPTH; i++) begin
                    step_cycle(1'b1, make_data(seq), 1'b0, "basic_fill");
                    seq++;
                end
                check_state("basic_full");
                for (int i = 0; i < DEPTH; i++) begin
                    step_cycle(1'b0, '0, 1'b1, "basic_drain");
                end
                check_state("basic_empty");

                // 4. Full stall: holding i_wvalid == 1 while o_wready == 0 must not
                //    increment count or overwrite existing entries
                for (int i = 0; i < DEPTH; i++) begin
                    step_cycle(1'b1, make_data(seq), 1'b0, "full_stall_fill");
                    seq++;
                end
                for (int c = 0; c < DEPTH + 8; c++) begin
                    step_cycle(1'b1, ~make_data(seq + c), 1'b0, "full_stall_wvalid_hold");
                end
                for (int i = 0; i < DEPTH; i++) begin
                    step_cycle(1'b0, '0, 1'b1, "full_stall_drain_verify");
                end
                check_state("after_full_stall_drain");

                // 5. Full with simultaneous i_wvalid == 1 & i_rready == 1:
                //    o_wready == 0 so read fires and write must be ignored
                for (int i = 0; i < DEPTH; i++) begin
                    step_cycle(1'b1, make_data(seq), 1'b0, "full_rw_fill");
                    seq++;
                end
                step_cycle(1'b1, ~make_data(seq), 1'b1, "full_simul_rw");
                check_state("after_full_simul_rw");
                for (int i = 0; i < DEPTH - 1; i++) begin
                    step_cycle(1'b0, '0, 1'b1, "full_rw_drain");
                end
                check_state("after_full_rw_drain");

                // 6. Empty with simultaneous i_wvalid == 1 & i_rready == 1:
                //    o_rvalid == 0 so write fires and read must be ignored
                step_cycle(1'b1, make_data(seq), 1'b1, "empty_simul_rw");
                seq++;
                check_state("after_empty_simul_rw");
                step_cycle(1'b0, '0, 1'b1, "empty_simul_rw_drain");
                check_state("after_empty_simul_rw_drain");

                // 7. Simultaneous read & write while partially full (0 < count < DEPTH)
                if (DEPTH >= 2) begin
                    step_cycle(1'b1, make_data(seq), 1'b0, "simul_rw_prime");
                    seq++;
                    for (int c = 0; c < 3 * DEPTH; c++) begin
                        step_cycle(1'b1, make_data(seq), 1'b1, "simul_rw_stream");
                        seq++;
                    end
                    step_cycle(1'b0, '0, 1'b1, "simul_rw_drain_last");
                    check_state("after_simul_rw_stream");

                    // Also test simultaneous read & write at count == DEPTH - 1
                    for (int i = 0; i < DEPTH - 1; i++) begin
                        step_cycle(1'b1, make_data(seq), 1'b0, "near_full_prime");
                        seq++;
                    end
                    for (int c = 0; c < 2 * DEPTH; c++) begin
                        step_cycle(1'b1, make_data(seq), 1'b1, "near_full_simul_rw");
                        seq++;
                    end
                    for (int i = 0; i < DEPTH - 1; i++) begin
                        step_cycle(1'b0, '0, 1'b1, "near_full_drain");
                    end
                    check_state("after_near_full_drain");
                end

                // 8. Wrap-around full-stall check at non-zero pointer index
                for (int round = 0; round < 3; round++) begin
                    // Advance pointers by 1 (or partial) before refilling to full
                    step_cycle(1'b1, make_data(seq), 1'b0, "wrap_seed_w");
                    seq++;
                    step_cycle(1'b0, '0, 1'b1, "wrap_seed_r");

                    for (int i = 0; i < DEPTH; i++) begin
                        step_cycle(1'b1, make_data(seq), 1'b0, "wrap_fill");
                        seq++;
                    end
                    for (int c = 0; c < 5; c++) begin
                        step_cycle(1'b1, ~make_data(seq + c), 1'b0, "wrap_full_stall");
                    end
                    for (int i = 0; i < DEPTH; i++) begin
                        step_cycle(1'b0, '0, 1'b1, "wrap_drain");
                    end
                end
                check_state("after_wrap_rounds");

                // 9. Mid-run async reset without clock edge
                for (int i = 0; i < DEPTH; i++) begin
                    step_cycle(1'b1, make_data(seq), 1'b0, "pre_mid_reset_fill");
                    seq++;
                end
                do_async_reset();
                check_state("post_mid_reset");
                step_cycle(1'b1, make_data(seq), 1'b0, "post_mid_reset_write");
                seq++;
                step_cycle(1'b0, '0, 1'b1, "post_mid_reset_read");
                check_state("post_mid_reset_empty");

                // 10. Deterministic pseudo-random stress test (LCG) with burst phases
                prng = 64'hD1B5_4A32_D192_ED03 ^ (64'(WIDTH) << 8) ^ 64'(DEPTH);
                for (int c = 0; c < 500; c++) begin
                    prng    = prng * 64'd6364136223846793005 + 64'd1442695040888963407;
                    rand_wd = prng[WIDTH-1:0];
                    if ((c % 64) < 20) begin
                        // Write-heavy burst to exercise full + i_wvalid == 1 frequently
                        rand_wv = prng[63] | prng[62];
                        rand_rr = prng[61] & prng[60];
                    end else if ((c % 64) < 40) begin
                        // Read-heavy burst to exercise empty + i_rready == 1 frequently
                        rand_wv = prng[63] & prng[62];
                        rand_rr = prng[61] | prng[60];
                    end else begin
                        // Balanced simultaneous read/write traffic
                        rand_wv = prng[63];
                        rand_rr = prng[62];
                    end
                    step_cycle(rand_wv, rand_wd, rand_rr, "prng");
                end
                check_state("post_prng");

                // Drain whatever remains after PRNG
                while (ref_count > 0) begin
                    step_cycle(1'b0, '0, 1'b1, "prng_final_drain");
                end
                check_state("final_empty");

                case_errors[gi] = errors;
                done[gi]        = 1'b1;
            end
        end
    endgenerate

    initial begin
        int total_errors;
        start = 1'b0;
        #1;
        start = 1'b1;

        wait (&done);
        #1;

        total_errors = 0;
        for (int i = 0; i < NUM_CASES; i++) begin
            total_errors += case_errors[i];
        end

        if (total_errors == 0) begin
            $display("PASS: tb_fifo (%0d configurations, 0 errors)", NUM_CASES);
        end else begin
            $display("FAIL: tb_fifo (%0d total errors)", total_errors);
            $fatal(1, "tb_fifo failed");
        end
        $finish;
    end
endmodule
