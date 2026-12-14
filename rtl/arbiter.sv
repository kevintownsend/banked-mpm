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

module arbiter #(
    parameter int WIDTH                    = 8,
    parameter int PORTS                    = 8,
    parameter int FIFO_DEPTH               = 32,
    parameter int ALMOST_FULL_THRESHOLD    = 1,
    parameter int FIFO_USE_DISTRIBUTED_RAM = (FIFO_DEPTH <= 64) ? 1 : 0,
    localparam int PORTS_ADDR_WIDTH        = $clog2(PORTS)
) (
    input  logic                         rst,
    input  logic                         clk,
    input  logic [PORTS-1:0]             push,
    input  logic [PORTS-1:0][WIDTH-1:0]  d,
    output logic [PORTS-1:0]             full,
    output logic [WIDTH-1:0]             q,
    input  logic                         stall,
    output logic                         valid,
    output logic [PORTS-1:0]             almost_full
);

    if (PORTS < 2) begin : chk_ports
        $error("arbiter: PORTS (%0d) must be >= 2", PORTS);
    end

    logic [PORTS-1:0] pop;
    logic [PORTS-1:0] empty;
    logic [PORTS-1:0] almost_empty;
    logic [WIDTH-1:0] fifo_q [0:PORTS-1];

    for (genvar lane = 0; lane < PORTS; lane++) begin : fifo_generate
        std_fifo #(
            .WIDTH(WIDTH),
            .DEPTH(FIFO_DEPTH),
            .ALMOST_EMPTY_COUNT(1),
            .ALMOST_FULL_COUNT(ALMOST_FULL_THRESHOLD),
            .USE_DISTRIBUTED_RAM(FIFO_USE_DISTRIBUTED_RAM)
        ) fifo (
            .rst(rst),
            .clk(clk),
            .push(push[lane]),
            .pop(pop[lane]),
            .d(d[lane]),
            .q(fifo_q[lane]),
            .full(full[lane]),
            .empty(empty[lane]),
            /* verilator lint_off PINCONNECTEMPTY */
            .count(),
            /* verilator lint_on PINCONNECTEMPTY */
            .almost_empty(almost_empty[lane]),
            .almost_full(almost_full[lane])
        );
    end

    logic [PORTS-1:0]            rr_mask;
    logic [PORTS-1:0]            r_pop_oh;
    logic [PORTS-1:0]            req;
    logic [PORTS-1:0]            masked_req;
    logic [PORTS-1:0]            masked_prior;
    logic [PORTS-1:0]            unmasked_prior;
    logic                        any_masked;
    logic                        any_req;
    logic [PORTS-1:0]            masked_grant_oh;
    logic [PORTS-1:0]            unmasked_grant_oh;
    logic [PORTS-1:0]            grant_oh;
    logic [PORTS-1:0]            next_rr_mask;
    logic [PORTS_ADDR_WIDTH-1:0] pop_idx;
    logic [PORTS_ADDR_WIDTH-1:0] prev_grant_idx;

    for (genvar lane = 0; lane < PORTS; lane++) begin : gen_req
        // Lookahead eligibility: if this lane is popping right now (r_pop_oh[lane]),
        // check !almost_empty (count >= 2) to sustain 1-item/cycle streaming without underflow.
        assign req[lane]        = r_pop_oh[lane] ? !almost_empty[lane] : !empty[lane];
        assign masked_req[lane] = req[lane] & rr_mask[lane];
    end

    always_comb begin
        logic m_seen;
        logic u_seen;
        m_seen = 1'b0;
        u_seen = 1'b0;
        for (int i = 0; i < PORTS; i++) begin
            masked_prior[i]   = m_seen;
            unmasked_prior[i] = u_seen;
            m_seen            = m_seen | masked_req[i];
            u_seen            = u_seen | req[i];
        end
        any_masked = m_seen;
        any_req    = u_seen;
    end

    assign masked_grant_oh   = masked_req & ~masked_prior;
    assign unmasked_grant_oh = req        & ~unmasked_prior;
    assign grant_oh          = any_masked ? masked_grant_oh : unmasked_grant_oh;
    assign next_rr_mask      = any_masked ? masked_prior    : unmasked_prior;
    assign pop               = r_pop_oh;

    always_comb begin
        pop_idx = '0;
        for (int i = 0; i < PORTS; i++) begin
            if (r_pop_oh[i]) begin
                pop_idx = i[PORTS_ADDR_WIDTH-1:0];
            end
        end
    end

    logic r_valid;
    logic r_valid2;

    always_ff @(posedge clk) begin
        if (rst) begin
            rr_mask        <= '1;
            r_pop_oh       <= '0;
            prev_grant_idx <= '0;
            r_valid        <= 1'b0;
            r_valid2       <= 1'b0;
            q              <= '0;
        end else begin
            r_pop_oh <= stall ? '0 : grant_oh;
            if (!stall && any_req) begin
                rr_mask <= next_rr_mask;
            end
            prev_grant_idx <= pop_idx;
            q              <= fifo_q[prev_grant_idx];
            r_valid        <= |r_pop_oh;
            r_valid2       <= r_valid;
        end
    end

    assign valid = r_valid2;

endmodule
