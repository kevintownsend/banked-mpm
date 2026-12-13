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

module std_fifo #(
    parameter int WIDTH               = 8,
    parameter int DEPTH               = 32,
    parameter int ALMOST_EMPTY_COUNT  = 1,
    parameter int ALMOST_FULL_COUNT   = 1,
    parameter int USE_DISTRIBUTED_RAM = (DEPTH <= 64) ? 1 : 0,
    localparam int DEPTH_ADDR_WIDTH   = $clog2(DEPTH)
) (
    input  logic                      rst,
    input  logic                      clk,
    input  logic                      push,
    input  logic                      pop,
    input  logic [WIDTH-1:0]          d,
    output logic [WIDTH-1:0]          q,
    output logic                      full,
    output logic                      empty,
    output logic [DEPTH_ADDR_WIDTH:0] count,
    output logic                      almost_empty,
    output logic                      almost_full
);

    localparam int AE_THRESH_INT = 1 + ALMOST_EMPTY_COUNT;
    localparam int AF_THRESH_INT = DEPTH - 1 - ALMOST_FULL_COUNT;
    localparam logic [DEPTH_ADDR_WIDTH:0] ZERO       = '0;
    localparam logic [DEPTH_ADDR_WIDTH:0] ONE        = {{DEPTH_ADDR_WIDTH{1'b0}}, 1'b1};
    localparam logic [DEPTH_ADDR_WIDTH:0] FULL_COUNT = DEPTH[DEPTH_ADDR_WIDTH:0];
    localparam logic [DEPTH_ADDR_WIDTH:0] AE_THRESH  = AE_THRESH_INT[DEPTH_ADDR_WIDTH:0];
    localparam logic [DEPTH_ADDR_WIDTH:0] AF_THRESH  = AF_THRESH_INT[DEPTH_ADDR_WIDTH:0];

    logic [DEPTH_ADDR_WIDTH-1:0] r_end;
    logic [DEPTH_ADDR_WIDTH-1:0] r_beg;
    logic [DEPTH_ADDR_WIDTH:0]   r_count;
    logic                        r_empty;
    logic                        r_full;
    logic                        r_almost_empty;
    logic                        r_almost_full;

    always_ff @(posedge clk) begin
        if (rst) begin
            r_end          <= '0;
            r_beg          <= '0;
            r_count        <= '0;
            r_empty        <= 1'b1;
            r_full         <= 1'b0;
            r_almost_empty <= (ZERO < AE_THRESH);
            r_almost_full  <= (ZERO > AF_THRESH);
        end else begin
            if (pop) begin
                r_end <= r_end + 1'b1;
            end
            if (push) begin
                r_beg <= r_beg + 1'b1;
            end
            if (push && !pop) begin
                r_count        <= r_count + ONE;
                r_empty        <= 1'b0;
                r_full         <= (r_count == (FULL_COUNT - ONE));
                r_almost_empty <= r_almost_empty && (r_count != (AE_THRESH - ONE));
                r_almost_full  <= r_almost_full  || (r_count == AF_THRESH);
            end else if (!push && pop) begin
                r_count        <= r_count - ONE;
                r_empty        <= (r_count == ONE);
                r_full         <= 1'b0;
                r_almost_empty <= r_almost_empty || (r_count == AE_THRESH);
                r_almost_full  <= r_almost_full  && (r_count != (AF_THRESH + ONE));
            end
        end
    end

    if (USE_DISTRIBUTED_RAM != 0) begin : gen_dist_ram
        (* ram_style = "distributed" *) logic [WIDTH-1:0] ram [0:DEPTH-1];
        logic [WIDTH-1:0] ram_rdata;

        always_ff @(posedge clk) begin
            if (!rst && push) begin
                ram[r_beg] <= d;
            end
        end

        assign ram_rdata = ram[r_end];

        always_ff @(posedge clk) begin
            if (rst) begin
                q <= '0;
            end else begin
                q <= ram_rdata;
            end
        end
    end else begin : gen_auto_ram
        logic [WIDTH-1:0] ram [0:DEPTH-1];

        always_ff @(posedge clk) begin
            if (rst) begin
                q <= '0;
            end else begin
                q <= ram[r_end];
                if (push) begin
                    ram[r_beg] <= d;
                end
            end
        end
    end

    assign empty        = r_empty;
    assign full         = r_full;
    assign count        = r_count;
    assign almost_empty = r_almost_empty;
    assign almost_full  = r_almost_full;

`ifndef SYNTHESIS
    always_ff @(posedge clk) begin
        if (!rst) begin
            if (full && push) begin
                $display("ERROR: %0t Overflow at %m", $time);
                $fatal(1);
            end
            if (empty && pop) begin
                $display("ERROR: %0t Underflow at %m", $time);
                $fatal(1);
            end
        end
    end
`endif

endmodule
