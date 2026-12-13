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

module linked_list_fifo #(
    parameter int WIDTH                    = 8,
    parameter int DEPTH                    = 32,
    parameter int FIFOS                    = 8,
    parameter int GEN_COUNTERS             = 1,
    parameter int GEN_EMPTY_CHECK          = 1,
    parameter int GEN_OVERFLOW_PROTECTION  = 1,
    parameter int GEN_UNDERFLOW_PROTECTION = 1,
    parameter int PREFETCH_POP_HEAD        = 0,
    localparam int LOG2_FIFOS              = $clog2(FIFOS),
    localparam int LOG2_DEPTH              = $clog2(DEPTH)
) (
    input  logic                                rst,
    input  logic                                clk,
    input  logic                                push,
    input  logic [LOG2_FIFOS-1:0]               push_fifo,
    input  logic                                pop,
    input  logic [LOG2_FIFOS-1:0]               pop_fifo,
    input  logic [WIDTH-1:0]                    d,
    output logic [WIDTH-1:0]                    q,
    output logic                                empty,
    output logic                                full,
    output logic [FIFOS-1:0][LOG2_DEPTH-1:0]    count,
    output logic                                almost_full,
    output logic [LOG2_DEPTH:0]                 free_count,
    input  logic [LOG2_FIFOS-1:0]               empty_check_fifo,
    output logic                                empty_check2
);

    typedef enum logic [1:0] {
        RST_PTRS = 2'd0,
        RST_FREE = 2'd1,
        STEADY   = 2'd2
    } state_t;

    localparam int                     INIT_FREE     = DEPTH - FIFOS;
    localparam logic [LOG2_DEPTH-1:0]  FREE_INIT_TOP = FIFOS[LOG2_DEPTH-1:0];
    localparam logic [LOG2_DEPTH-1:0]  FREE_INIT_BASE = FREE_INIT_TOP + LOG2_DEPTH'(1);
    localparam logic [LOG2_DEPTH-1:0]  RST_FREE_LAST = (INIT_FREE > 1) ? LOG2_DEPTH'(INIT_FREE - 2) : '0;
    localparam logic [LOG2_FIFOS-1:0]  RST_PTRS_LAST = LOG2_FIFOS'(FIFOS - 1);
    localparam logic [LOG2_DEPTH:0]    ONE_COUNT     = {{LOG2_DEPTH{1'b0}}, 1'b1};
    localparam logic [LOG2_DEPTH:0]    TWO_COUNT     = {{(LOG2_DEPTH-1){1'b0}}, 2'd2};

    if ((PREFETCH_POP_HEAD != 0) && (GEN_EMPTY_CHECK == 0)) begin : chk_prefetch
        $error("linked_list_fifo: PREFETCH_POP_HEAD != 0 requires GEN_EMPTY_CHECK != 0");
    end

    state_t               state;
    logic [LOG2_FIFOS-1:0] rst_cnt;
    logic                 r_full;
    logic                 r_almost_full;

    logic steady;
    assign steady = !rst && (state == STEADY);

    logic pop_internal;
    logic push_internal;

    if (GEN_UNDERFLOW_PROTECTION != 0) begin : gen_underflow_protection
        assign pop_internal = steady && pop && !empty;
    end else begin : gen_no_underflow_protection
        assign pop_internal = steady && pop;
    end

    if (GEN_OVERFLOW_PROTECTION != 0) begin : gen_overflow_protection
        assign push_internal = steady && push && !r_full;
    end else begin : gen_no_overflow_protection
        assign push_internal = steady && push;
    end

    if (GEN_COUNTERS != 0) begin : assign_count0
        logic [LOG2_DEPTH-1:0] count_internal [0:FIFOS-1];

        for (genvar g = 0; g < FIFOS; g++) begin : assign_count
            assign count[g] = count_internal[g];
        end

        initial begin
            for (int i = 0; i < FIFOS; i++) begin
                count_internal[i] = '0;
            end
        end

        always_ff @(posedge clk) begin
            if (rst) begin
                // Cleared progressively during RST_PTRS
            end else if (state == RST_PTRS) begin
                count_internal[rst_cnt] <= '0;
            end else if (state == STEADY) begin
                if (pop_internal && push_internal && (push_fifo == pop_fifo)) begin
                    // Net count unchanged
                end else begin
                    if (pop_internal) begin
                        count_internal[pop_fifo] <= count_internal[pop_fifo] - 1'b1;
                    end
                    if (push_internal) begin
                        count_internal[push_fifo] <= count_internal[push_fifo] + 1'b1;
                    end
                end
            end
        end
    end else begin : assign_count_zero
        assign count = '0;
    end

    // Main payload RAM: infer BRAM (write-only on push, direct beg_curr read)
    logic [WIDTH-1:0] ram [0:DEPTH-1];
    logic [WIDTH-1:0] ram_q;

    // Link RAM: next slot pointer per occupied node (no reset scrub needed)
    (* ram_style = "distributed" *) logic [LOG2_DEPTH-1:0] linked_ram [0:DEPTH-1];

    // Free-slot stack: register-cached top + distributed RAM backing stack
    (* ram_style = "distributed" *) logic [LOG2_DEPTH-1:0] free_ram [0:DEPTH-1];

    // Per-color head (beg) and tail (end) pointer tables
    (* ram_style = "distributed" *) logic [LOG2_DEPTH-1:0] r_beg [0:FIFOS-1];
    (* ram_style = "distributed" *) logic [LOG2_DEPTH-1:0] r_end [0:FIFOS-1];

    logic [LOG2_DEPTH-1:0] beg_curr;
    logic [LOG2_DEPTH-1:0] end_curr;
    logic [LOG2_DEPTH-1:0] empty_check;
    logic [LOG2_DEPTH-1:0] linked_ram_q;

    logic [LOG2_DEPTH-1:0] free_top;
    logic [LOG2_DEPTH-1:0] free_sp;
    logic [LOG2_DEPTH-1:0] free_rd_idx;
    logic [LOG2_DEPTH-1:0] free_ram_q;
    logic                  free_ram_we;
    logic [LOG2_DEPTH-1:0] free_ram_d;

    logic [LOG2_DEPTH-1:0] alloc_slot;
    logic                  beg_we;
    logic                  end_we;
    logic [LOG2_FIFOS-1:0] beg_waddr;
    logic [LOG2_FIFOS-1:0] end_waddr;
    logic [LOG2_DEPTH-1:0] beg_next;
    logic [LOG2_DEPTH-1:0] end_next;
    logic [LOG2_DEPTH-1:0] rst_slot;

    if (PREFETCH_POP_HEAD != 0) begin : gen_prefetch_head
        logic [LOG2_DEPTH-1:0] r_beg_prefetch;
        initial r_beg_prefetch = '0;
        always_ff @(posedge clk) begin
            r_beg_prefetch <= r_beg[empty_check_fifo];
        end
        assign beg_curr = r_beg_prefetch;

`ifndef SYNTHESIS
        logic [LOG2_FIFOS-1:0] prev_empty_check_fifo;
        always_ff @(posedge clk) begin
            prev_empty_check_fifo <= empty_check_fifo;
            if (steady && pop_internal && (pop_fifo != prev_empty_check_fifo)) begin
                $display("ERROR: %0t %m PREFETCH_POP_HEAD pop_fifo=%0d != prev empty_check_fifo=%0d",
                         $time, pop_fifo, prev_empty_check_fifo);
                $fatal(1);
            end
            if (steady && pop_internal && (r_beg_prefetch != r_beg[pop_fifo])) begin
                $display("ERROR: %0t %m PREFETCH_POP_HEAD stale head=%0d != r_beg[%0d]=%0d",
                         $time, r_beg_prefetch, pop_fifo, r_beg[pop_fifo]);
                $fatal(1);
            end
        end
`endif
    end else begin : gen_direct_head
        assign beg_curr = r_beg[pop_fifo];
    end

    assign end_curr     = r_end[push_fifo];
    assign empty_check  = r_end[pop_fifo];
    assign linked_ram_q = linked_ram[beg_curr];
    assign free_ram_q   = free_ram[free_rd_idx];
    assign alloc_slot   = pop_internal ? beg_curr : free_top;

    assign free_ram_we  = (state == RST_FREE) ||
                          (steady && pop_internal && !push_internal && !r_full);
    assign free_ram_d   = (state == RST_FREE) ? (FREE_INIT_BASE + free_sp) : beg_curr;

    assign rst_slot     = {{(LOG2_DEPTH-LOG2_FIFOS){1'b0}}, rst_cnt};
    assign beg_we       = (!rst && (state == RST_PTRS)) || pop_internal;
    assign end_we       = (!rst && (state == RST_PTRS)) || push_internal;
    assign beg_waddr    = (state == RST_PTRS) ? rst_cnt : pop_fifo;
    assign end_waddr    = (state == RST_PTRS) ? rst_cnt : push_fifo;
    assign beg_next     = (state == RST_PTRS) ? rst_slot : linked_ram_q;
    assign end_next     = (state == RST_PTRS) ? rst_slot : alloc_slot;

    initial begin
        state         = RST_PTRS;
        rst_cnt       = '0;
        r_full        = 1'b1;
        r_almost_full = 1'b1;
        free_top      = FREE_INIT_TOP;
        free_sp       = '0;
        free_rd_idx   = '0;
        free_count    = INIT_FREE[LOG2_DEPTH:0];
        ram_q         = '0;
        for (int i = 0; i < DEPTH; i++) begin
            linked_ram[i] = '0;
            free_ram[i]   = '0;
        end
        for (int i = 0; i < FIFOS; i++) begin
            r_beg[i] = i[LOG2_DEPTH-1:0];
            r_end[i] = i[LOG2_DEPTH-1:0];
        end
    end

    always_ff @(posedge clk) begin
        if (rst || (state == RST_PTRS)) begin
            free_count <= INIT_FREE[LOG2_DEPTH:0];
        end else if (push_internal ^ pop_internal) begin
            free_count <= push_internal ? (free_count - 1'b1) : (free_count + 1'b1);
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            state         <= RST_PTRS;
            rst_cnt       <= '0;
            r_full        <= 1'b1;
            r_almost_full <= 1'b1;
            free_top      <= FREE_INIT_TOP;
            free_sp       <= '0;
            free_rd_idx   <= '0;
        end else begin
            unique case (state)
                RST_PTRS: begin
                    r_full        <= 1'b1;
                    r_almost_full <= 1'b1;
                    free_top      <= FREE_INIT_TOP;
                    free_sp       <= '0;
                    free_rd_idx   <= '0;
                    if (rst_cnt == RST_PTRS_LAST) begin
                        rst_cnt <= '0;
                        if (INIT_FREE > 1) begin
                            state <= RST_FREE;
                        end else begin
                            state         <= STEADY;
                            r_full        <= 1'b0;
                            r_almost_full <= 1'b1;
                        end
                    end else begin
                        rst_cnt <= rst_cnt + 1'b1;
                    end
                end
                RST_FREE: begin
                    free_sp     <= free_sp + 1'b1;
                    free_rd_idx <= free_sp;
                    if (free_sp == RST_FREE_LAST) begin
                        state         <= STEADY;
                        r_full        <= 1'b0;
                        r_almost_full <= (INIT_FREE < 2);
                    end else begin
                        r_full        <= 1'b1;
                        r_almost_full <= 1'b1;
                    end
                end
                default: begin
                    if (push_internal && !pop_internal) begin
                        r_full        <= (free_count == ONE_COUNT);
                        r_almost_full <= (free_count <= TWO_COUNT);
                        if (!r_almost_full) begin
                            free_top    <= free_ram_q;
                            free_sp     <= free_sp - 1'b1;
                            free_rd_idx <= free_rd_idx - 1'b1;
                        end
                    end else if (pop_internal && !push_internal) begin
                        r_full        <= 1'b0;
                        r_almost_full <= r_full;
                        if (r_full) begin
                            free_top <= beg_curr;
                        end else begin
                            free_sp     <= free_sp + 1'b1;
                            free_rd_idx <= free_sp;
                        end
                    end
                end
            endcase
        end
    end

    always_ff @(posedge clk) begin
        if (push_internal) begin
            ram[end_curr] <= d;
        end
        ram_q <= ram[beg_curr];
    end
    assign q = ram_q;

    always_ff @(posedge clk) begin
        if (push_internal) begin
            linked_ram[end_curr] <= alloc_slot;
        end
    end

    always_ff @(posedge clk) begin
        if (free_ram_we) begin
            free_ram[free_sp] <= free_ram_d;
        end
    end

    always_ff @(posedge clk) begin
        if (beg_we) begin
            r_beg[beg_waddr] <= beg_next;
        end
        if (end_we) begin
            r_end[end_waddr] <= end_next;
        end
    end

    assign empty       = !steady || (empty_check == beg_curr);
    assign full        = rst || r_full;
    assign almost_full = rst || r_almost_full;

    if (GEN_EMPTY_CHECK != 0) begin : gen_empty_check
        logic [LOG2_DEPTH-1:0] empty_check_2_beg;
        logic [LOG2_DEPTH-1:0] empty_check_2_end;
        assign empty_check_2_beg = r_beg[empty_check_fifo];
        assign empty_check_2_end = r_end[empty_check_fifo];
        assign empty_check2      = !steady || (empty_check_2_beg == empty_check_2_end);
    end else begin : gen_no_empty_check
        assign empty_check2 = 1'b1;
    end

`ifndef SYNTHESIS
    always_ff @(posedge clk) begin
        if (steady && push && r_full) begin
            $display("ERROR: %0t Overflow at %m", $time);
            $fatal(1);
        end
    end
`endif

endmodule
