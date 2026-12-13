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

module simple_ram #(
    parameter int WIDTH      = 64,
    parameter int DEPTH      = 512,
    parameter int OUTPUT_REG = 0,
    localparam int ADDR_WIDTH = $clog2(DEPTH)
) (
    input  logic                  clk,
    input  logic                  wr_en,
    input  logic [WIDTH-1:0]      d,
    input  logic [ADDR_WIDTH-1:0] addr,
    output logic [WIDTH-1:0]      q
);

    logic [WIDTH-1:0] ram [0:DEPTH-1];
    logic [WIDTH-1:0] ram_q;

    always_ff @(posedge clk) begin
        if (wr_en) begin
            ram[addr] <= d;
        end
        ram_q <= ram[addr];
    end

    if (OUTPUT_REG != 0) begin : gen_output_reg
        // Resetless output register allows Vivado to pack DOA_REG inside BRAM
        always_ff @(posedge clk) begin
            q <= ram_q;
        end
    end else begin : gen_no_output_reg
        assign q = ram_q;
    end

endmodule
