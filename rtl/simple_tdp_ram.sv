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

module simple_tdp_ram #(
    parameter int WIDTH       = 64,
    parameter int DEPTH       = 1024,
    parameter int OUTPUT_REG  = 0,
    localparam int ADDR_WIDTH = $clog2(DEPTH)
) (
    input  logic                  clk,
    input  logic                  wr_en_a,
    input  logic [WIDTH-1:0]      d_a,
    input  logic [ADDR_WIDTH-1:0] addr_a,
    output logic [WIDTH-1:0]      q_a,
    input  logic                  wr_en_b,
    input  logic [WIDTH-1:0]      d_b,
    input  logic [ADDR_WIDTH-1:0] addr_b,
    output logic [WIDTH-1:0]      q_b
);

    /* verilator lint_off MULTIDRIVEN */
    logic [WIDTH-1:0] ram [0:DEPTH-1];
    /* verilator lint_on MULTIDRIVEN */
    logic [WIDTH-1:0] ram_q_a;
    logic [WIDTH-1:0] ram_q_b;

    always @(posedge clk) begin
        if (wr_en_a) begin
            ram[addr_a] <= d_a;
        end
        ram_q_a <= ram[addr_a];
    end

    always @(posedge clk) begin
        if (wr_en_b) begin
            ram[addr_b] <= d_b;
        end
        ram_q_b <= ram[addr_b];
    end

    if (OUTPUT_REG != 0) begin : gen_output_reg
        // Resetless output registers allow Vivado to pack DOA_REG/DOB_REG inside TDP BRAM
        always_ff @(posedge clk) begin
            q_a <= ram_q_a;
            q_b <= ram_q_b;
        end
    end else begin : gen_no_output_reg
        assign q_a = ram_q_a;
        assign q_b = ram_q_b;
    end

endmodule
