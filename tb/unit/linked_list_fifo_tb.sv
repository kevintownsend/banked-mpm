/**
 * Copyright 2026 Kevin Townsend
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *      http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */
`timescale 1ns/1ps

module linked_list_fifo_tb;
    localparam int WIDTH      = 16;
    localparam int DEPTH      = 32;
    localparam int FIFOS      = 8;
    localparam int LOG2_FIFOS = $clog2(FIFOS);
    localparam int LOG2_DEPTH = $clog2(DEPTH);

    logic                             rst;
    logic                             clk;
    logic                             push;
    logic [LOG2_FIFOS-1:0]            push_fifo;
    logic                             pop;
    logic [LOG2_FIFOS-1:0]            pop_fifo;
    logic [WIDTH-1:0]                 d;
    logic [WIDTH-1:0]                 q;
    logic                             empty;
    logic                             full;
    logic [FIFOS-1:0][LOG2_DEPTH-1:0] count;
    logic                             almost_full;
    logic [LOG2_DEPTH:0]              free_count;
    logic [LOG2_FIFOS-1:0]            empty_check_fifo;
    logic                             empty_check2;

    logic                             pf_push;
    logic [LOG2_FIFOS-1:0]            pf_push_fifo;
    logic                             pf_pop;
    logic [LOG2_FIFOS-1:0]            pf_pop_fifo;
    logic [WIDTH-1:0]                 pf_d;
    logic [WIDTH-1:0]                 pf_q;
    logic                             pf_full;
    logic                             pf_almost_full;
    logic [LOG2_FIFOS-1:0]            pf_empty_check_fifo;
    logic                             pf_empty_check2;

    linked_list_fifo #(
        .WIDTH(WIDTH),
        .DEPTH(DEPTH),
        .FIFOS(FIFOS),
        .GEN_COUNTERS(1),
        .GEN_EMPTY_CHECK(1),
        .GEN_OVERFLOW_PROTECTION(1),
        .GEN_UNDERFLOW_PROTECTION(1)
    ) dut (
        .rst(rst),
        .clk(clk),
        .push(push),
        .push_fifo(push_fifo),
        .pop(pop),
        .pop_fifo(pop_fifo),
        .d(d),
        .q(q),
        .empty(empty),
        .full(full),
        .count(count),
        .almost_full(almost_full),
        .free_count(free_count),
        .empty_check_fifo(empty_check_fifo),
        .empty_check2(empty_check2)
    );

    /* verilator lint_off PINCONNECTEMPTY */
    linked_list_fifo #(
        .WIDTH(WIDTH),
        .DEPTH(DEPTH),
        .FIFOS(FIFOS),
        .GEN_COUNTERS(0),
        .GEN_EMPTY_CHECK(1),
        .GEN_OVERFLOW_PROTECTION(0),
        .GEN_UNDERFLOW_PROTECTION(0),
        .PREFETCH_POP_HEAD(1)
    ) dut_pf (
        .rst(rst),
        .clk(clk),
        .push(pf_push),
        .push_fifo(pf_push_fifo),
        .pop(pf_pop),
        .pop_fifo(pf_pop_fifo),
        .d(pf_d),
        .q(pf_q),
        .empty(),
        .full(pf_full),
        .count(),
        .almost_full(pf_almost_full),
        .free_count(),
        .empty_check_fifo(pf_empty_check_fifo),
        .empty_check2(pf_empty_check2)
    );
    /* verilator lint_on PINCONNECTEMPTY */

    initial begin
        clk = 1'b0;
        forever #5 clk = ~clk;
    end

    logic [WIDTH-1:0] ref_q[FIFOS][$];
    logic [WIDTH-1:0] pf_ref_q[FIFOS][$];
    int total_ops;

    initial begin
        #500000;
        $display("ERROR: linked_list_fifo_tb watchdog timeout");
        $fatal(1);
    end

    initial begin
        rst              = 1'b1;
        push                = 1'b0;
        push_fifo           = '0;
        pop                 = 1'b0;
        pop_fifo            = '0;
        d                   = '0;
        empty_check_fifo    = '0;
        pf_push             = 1'b0;
        pf_push_fifo        = '0;
        pf_pop              = 1'b0;
        pf_pop_fifo         = '0;
        pf_d                = '0;
        pf_empty_check_fifo = '0;
        total_ops           = 0;

        repeat (4) @(negedge clk);
        if (!full || !almost_full || !empty) begin
            $display("ERROR: linked_list_fifo flags should block during reset");
            $fatal(1);
        end
        rst = 1'b0;
        while (full) @(negedge clk);

        if (int'(free_count) != (DEPTH - FIFOS)) begin
            $display("ERROR: expected free_count=%0d got=%0d", DEPTH - FIFOS, free_count);
            $fatal(1);
        end

        // Fill across colors to capacity (DEPTH - FIFOS)
        for (int i = 0; i < DEPTH - FIFOS; i++) begin
            logic [LOG2_FIFOS-1:0] c;
            c         = LOG2_FIFOS'(i % FIFOS);
            push      = 1'b1;
            push_fifo = c;
            d         = i[WIDTH-1:0] + 16'h0100;
            ref_q[c].push_back(d);
            @(negedge clk);
        end
        push = 1'b0;
        if (!full || (free_count != 0)) begin
            $display("ERROR: expected full after filling DEPTH-FIFOS=%0d items", DEPTH - FIFOS);
            $fatal(1);
        end

        // Drain all colors and check data + empty_check2 + count[c]
        for (int c = 0; c < FIFOS; c++) begin
            empty_check_fifo = c[LOG2_FIFOS-1:0];
            pop_fifo         = c[LOG2_FIFOS-1:0];
            #1;
            if (int'(count[c]) != ref_q[c].size()) begin
                $display("ERROR: count[%0d]=%0d expected=%0d", c, count[c], ref_q[c].size());
                $fatal(1);
            end
            while (!empty) begin
                logic [WIDTH-1:0] exp_val;
                if (empty_check2) begin
                    $display("ERROR: empty_check2 disagrees with empty for color %0d", c);
                    $fatal(1);
                end
                pop     = 1'b1;
                exp_val = ref_q[c].pop_front();
                @(negedge clk);
                if (q !== exp_val) begin
                    $display("ERROR: color %0d drain mismatch got=%0h exp=%0h", c, q, exp_val);
                    $fatal(1);
                end
                total_ops++;
            end
            pop = 1'b0;
            #1;
            if (!empty_check2) begin
                $display("ERROR: empty_check2 not asserted when color %0d drained", c);
                $fatal(1);
            end
        end

        // Randomized concurrent push/pop including same-color push+pop with 1 item
        for (int step = 0; step < 500; step++) begin
            logic [LOG2_FIFOS-1:0] p_c, g_c;
            logic do_push, do_pop;
            logic [WIDTH-1:0] exp_val;
            p_c       = LOG2_FIFOS'($urandom_range(0, FIFOS - 1));
            g_c       = LOG2_FIFOS'($urandom_range(0, FIFOS - 1));
            push_fifo = p_c;
            pop_fifo  = g_c;
            #1;
            do_push = !full && (($urandom() & 1) != 0);
            do_pop  = !empty && (($urandom() & 1) != 0);
            push    = do_push;
            pop     = do_pop;
            d       = step[WIDTH-1:0] + 16'h5000;
            if (do_push) begin
                ref_q[p_c].push_back(d);
            end
            if (do_pop) begin
                exp_val = ref_q[g_c].pop_front();
            end
            @(negedge clk);
            if (do_pop) begin
                if (q !== exp_val) begin
                    $display("ERROR: random step=%0d color=%0d mismatch got=%0h exp=%0h", step, g_c, q, exp_val);
                    $fatal(1);
                end
                total_ops++;
            end
        end
        push = 1'b0;
        pop  = 1'b0;

        // Mid-run reset check
        rst = 1'b1;
        repeat (3) @(negedge clk);
        rst = 1'b0;
        while (full) @(negedge clk);
        for (int c = 0; c < FIFOS; c++) begin
            ref_q[c].delete();
        end
        if (int'(free_count) != (DEPTH - FIFOS)) begin
            $display("ERROR: post-reset free_count=%0d expected=%0d", free_count, DEPTH - FIFOS);
            $fatal(1);
        end

        // Boundary checks: free_count 2 -> 1 -> 0 -> 1 -> 0 -> 1 -> 2, and repeated fill/drain cycles
        for (int cycle = 0; cycle < 3; cycle++) begin
            for (int i = 0; i < DEPTH - FIFOS - 2; i++) begin
                logic [LOG2_FIFOS-1:0] c;
                c         = LOG2_FIFOS'((i + cycle) % FIFOS);
                push      = 1'b1;
                push_fifo = c;
                d         = i[WIDTH-1:0] + 16'(cycle * 16'h0200 + 16'h1000);
                ref_q[c].push_back(d);
                @(negedge clk);
                if (almost_full || full) begin
                    $display("ERROR: premature full/almost_full at free_count=%0d", free_count);
                    $fatal(1);
                end
            end

            // free_count == 2 -> 1 (almost_full must assert, full must remain 0)
            push      = 1'b1;
            push_fifo = LOG2_FIFOS'(cycle % FIFOS);
            d         = 16'hBEEF ^ WIDTH'(cycle);
            ref_q[push_fifo].push_back(d);
            @(negedge clk);
            if (!almost_full || full || (int'(free_count) != 1)) begin
                $display("ERROR: expected almost_full=1 full=0 free_count=1 got af=%0b full=%0b fc=%0d",
                         almost_full, full, free_count);
                $fatal(1);
            end

            // free_count == 1 -> 0 (push-only while almost_full=1, then full must assert)
            push      = 1'b1;
            push_fifo = LOG2_FIFOS'((cycle + 1) % FIFOS);
            d         = 16'hCAFE ^ WIDTH'(cycle);
            ref_q[push_fifo].push_back(d);
            @(negedge clk);
            push = 1'b0;
            if (!full || !almost_full || (free_count != 0)) begin
                $display("ERROR: expected full=1 almost_full=1 free_count=0 got af=%0b full=%0b fc=%0d",
                         almost_full, full, free_count);
                $fatal(1);
            end

            // Pop-only from full (0 -> 1), immediate push-only (1 -> 0), then pop 2 (0 -> 1 -> 2)
            pop_fifo = LOG2_FIFOS'(cycle % FIFOS);
            #1;
            if (empty) begin
                $display("ERROR: expected non-empty queue %0d when full", pop_fifo);
                $fatal(1);
            end
            begin
                logic [WIDTH-1:0] exp_val;
                pop     = 1'b1;
                exp_val = ref_q[pop_fifo].pop_front();
                @(negedge clk);
                pop = 1'b0;
                if (q !== exp_val) begin
                    $display("ERROR: pop from full mismatch got=%0h exp=%0h", q, exp_val);
                    $fatal(1);
                end
                total_ops++;
            end
            if (full || !almost_full || (int'(free_count) != 1)) begin
                $display("ERROR: expected full=0 almost_full=1 fc=1 after 1 pop, got full=%0b af=%0b fc=%0d",
                         full, almost_full, free_count);
                $fatal(1);
            end

            push      = 1'b1;
            push_fifo = LOG2_FIFOS'((cycle + 2) % FIFOS);
            d         = 16'hFACE ^ WIDTH'(cycle);
            ref_q[push_fifo].push_back(d);
            @(negedge clk);
            push = 1'b0;
            if (!full || !almost_full || (free_count != 0)) begin
                $display("ERROR: expected re-fill to full=1, got full=%0b af=%0b fc=%0d",
                         full, almost_full, free_count);
                $fatal(1);
            end

            // Pop 2 consecutive items (0 -> 1 -> 2): almost_full must clear at free_count=2
            for (int p = 0; p < 2; p++) begin
                logic [WIDTH-1:0] exp_val;
                pop_fifo = LOG2_FIFOS'((cycle + p) % FIFOS);
                #1;
                pop     = 1'b1;
                exp_val = ref_q[pop_fifo].pop_front();
                @(negedge clk);
                pop = 1'b0;
                if (q !== exp_val) begin
                    $display("ERROR: pop %0d mismatch got=%0h exp=%0h", p, q, exp_val);
                    $fatal(1);
                end
                total_ops++;
            end
            if (full || almost_full || (int'(free_count) != 2)) begin
                $display("ERROR: expected full=0 almost_full=0 fc=2 after 2 pops, got full=%0b af=%0b fc=%0d",
                         full, almost_full, free_count);
                $fatal(1);
            end

            // Drain everything completely
            for (int c = 0; c < FIFOS; c++) begin
                pop_fifo         = LOG2_FIFOS'(c);
                empty_check_fifo = LOG2_FIFOS'(c);
                #1;
                while (!empty) begin
                    logic [WIDTH-1:0] exp_val;
                    pop     = 1'b1;
                    exp_val = ref_q[c].pop_front();
                    @(negedge clk);
                    if (q !== exp_val) begin
                        $display("ERROR: cycle %0d drain mismatch color=%0d got=%0h exp=%0h", cycle, c, q, exp_val);
                        $fatal(1);
                    end
                    total_ops++;
                end
                pop = 1'b0;
            end
            #1;
            if (full || almost_full || (int'(free_count) != (DEPTH - FIFOS))) begin
                $display("ERROR: cycle %0d post-drain free_count=%0d full=%0b af=%0b",
                         cycle, free_count, full, almost_full);
                $fatal(1);
            end
        end

        // Omega-style rotating 1-cycle-ahead lookahead schedule on PREFETCH_POP_HEAD=1 instance
        while (pf_full) @(negedge clk);
        begin
            logic [LOG2_FIFOS-1:0] rot;
            logic                  exp_pop_next;
            logic [LOG2_FIFOS-1:0] pop_color_next;
            logic                  check_pop_q;
            logic [WIDTH-1:0]      exp_pf_val;

            rot            = '0;
            exp_pop_next   = 1'b0;
            pop_color_next = '0;
            check_pop_q    = 1'b0;

            for (int step = 0; step < 300; step++) begin
                logic [LOG2_FIFOS-1:0] next_check_color;
                next_check_color    = rot;
                pf_empty_check_fifo = next_check_color;
                pf_pop              = exp_pop_next;
                pf_pop_fifo         = pop_color_next;

                if ((step < 240) && !pf_almost_full && (($urandom() & 1) != 0)) begin
                    pf_push      = 1'b1;
                    pf_push_fifo = LOG2_FIFOS'($urandom_range(0, FIFOS - 1));
                    pf_d         = step[WIDTH-1:0] + 16'hA000;
                end else begin
                    pf_push = 1'b0;
                end

                #1;
                check_pop_q = exp_pop_next;
                if (check_pop_q) begin
                    exp_pf_val = pf_ref_q[pop_color_next].pop_front();
                end
                if (pf_push) begin
                    pf_ref_q[pf_push_fifo].push_back(pf_d);
                end
                exp_pop_next   = !pf_empty_check2;
                pop_color_next = next_check_color;

                @(negedge clk);
                if (check_pop_q) begin
                    if (pf_q !== exp_pf_val) begin
                        $display("ERROR: PREFETCH_POP_HEAD step=%0d color=%0d got=%0h exp=%0h",
                                 step, pop_color_next, pf_q, exp_pf_val);
                        $fatal(1);
                    end
                    total_ops++;
                end
                rot = rot + 1'b1;
            end
            pf_push = 1'b0;
            pf_pop  = 1'b0;
            for (int c = 0; c < FIFOS; c++) begin
                if (pf_ref_q[c].size() != 0) begin
                    $display("ERROR: PREFETCH_POP_HEAD undrained color=%0d rem=%0d", c, pf_ref_q[c].size());
                    $fatal(1);
                end
            end
        end

        $display("PASS: linked_list_fifo_tb (%0d pops verified)", total_ops);
        $finish;
    end

endmodule
