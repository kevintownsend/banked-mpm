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
            .almost_empty(),
            /* verilator lint_on PINCONNECTEMPTY */
            .almost_full(almost_full[lane])
        );
    end

    localparam logic [PORTS-1:0] ONE = {{(PORTS-1){1'b0}}, 1'b1};

    logic [PORTS-1:0]            rr_mask;
    logic [PORTS-1:0]            req;
    logic [PORTS-1:0]            masked_req;
    logic [PORTS-1:0]            masked_grant_oh;
    logic [PORTS-1:0]            unmasked_grant_oh;
    logic [PORTS-1:0]            grant_oh;
    logic [PORTS-1:0]            next_rr_mask;
    logic [PORTS_ADDR_WIDTH-1:0] grant_idx;
    logic [PORTS_ADDR_WIDTH-1:0] prev_grant_idx;

    assign req               = ~empty;
    assign masked_req        = req & rr_mask;
    assign masked_grant_oh   = masked_req & (~masked_req + ONE);
    assign unmasked_grant_oh = req        & (~req        + ONE);
    assign grant_oh          = (|masked_req) ? masked_grant_oh : unmasked_grant_oh;
    assign pop               = stall ? '0 : grant_oh;
    assign next_rr_mask      = ~(grant_oh | (grant_oh - ONE));

    always_comb begin
        grant_idx = '0;
        for (int i = 0; i < PORTS; i++) begin
            if (grant_oh[i]) begin
                grant_idx = i[PORTS_ADDR_WIDTH-1:0];
            end
        end
    end

    logic r_valid;
    logic r_valid2;

    always_ff @(posedge clk) begin
        if (rst) begin
            rr_mask        <= '1;
            prev_grant_idx <= '0;
            r_valid        <= 1'b0;
            r_valid2       <= 1'b0;
            q              <= '0;
        end else begin
            if (!stall && (|req)) begin
                rr_mask <= next_rr_mask;
            end
            prev_grant_idx <= grant_idx;
            q              <= fifo_q[prev_grant_idx];
            r_valid        <= |pop;
            r_valid2       <= r_valid;
        end
    end

    assign valid = r_valid2;

endmodule
