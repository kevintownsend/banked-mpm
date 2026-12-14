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

module dp_fully_connected_multi_port_memory #(
    parameter int PORTS                       = 8,
    parameter int WIDTH                       = 64,
    parameter int FRAGMENT_DEPTH              = 512,
    parameter int REORDER_DEPTH               = 32,
    parameter int FIFO_DEPTH                  = 32,
    parameter int FIFO_USE_DISTRIBUTED_RAM    = (FIFO_DEPTH <= 64) ? 1 : 0,
    parameter int REORDER_USE_DISTRIBUTED_RAM = (REORDER_DEPTH <= 64) ? 1 : 0,
    parameter int BANK_OUTPUT_REG             = 1,
    localparam int DEPTH                      = FRAGMENT_DEPTH * PORTS,
    localparam int ADDR_WIDTH                 = $clog2(DEPTH)
) (
    input  logic                            rst,
    input  logic                            clk,
    input  logic [PORTS-1:0]                rd_en,
    input  logic [PORTS-1:0]                wr_en,
    input  logic [PORTS-1:0][WIDTH-1:0]     d,
    output logic [PORTS-1:0][WIDTH-1:0]     q,
    input  logic [PORTS-1:0][ADDR_WIDTH-1:0] addr,
    input  logic [PORTS-1:0]                stall,
    output logic [PORTS-1:0]                valid,
    output logic [PORTS-1:0]                full
);

    localparam int HALF_PORTS            = PORTS / 2;
    localparam int HALF_PORTS_ADDR_WIDTH = $clog2(HALF_PORTS);
    localparam int BANK_DEPTH            = 2 * FRAGMENT_DEPTH;
    localparam int BANK_ADDR_WIDTH       = ADDR_WIDTH - HALF_PORTS_ADDR_WIDTH;

    // Elaboration-time parameter validation
    if ((PORTS < 4) || ((PORTS & (PORTS - 1)) != 0)) begin : chk_ports
        $error("dp_fully_connected_multi_port_memory: PORTS (%0d) must be a power of 2 >= 4", PORTS);
    end
    if ((FRAGMENT_DEPTH < 2) || ((FRAGMENT_DEPTH & (FRAGMENT_DEPTH - 1)) != 0)) begin : chk_frag
        $error("dp_fully_connected_multi_port_memory: FRAGMENT_DEPTH (%0d) must be a power of 2 >= 2", FRAGMENT_DEPTH);
    end
    if ((REORDER_DEPTH < 4) || ((REORDER_DEPTH & (REORDER_DEPTH - 1)) != 0)) begin : chk_reorder
        $error("dp_fully_connected_multi_port_memory: REORDER_DEPTH (%0d) must be a power of 2 >= 4", REORDER_DEPTH);
    end
    if ((FIFO_DEPTH < 8) || ((FIFO_DEPTH & (FIFO_DEPTH - 1)) != 0)) begin : chk_fifo
        $error("dp_fully_connected_multi_port_memory: FIFO_DEPTH (%0d) must be a power of 2 >= 8", FIFO_DEPTH);
    end

    logic r_rst;
    always_ff @(posedge clk) begin
        r_rst <= rst;
    end

    // Shared True Dual-Port Memory Banks (HALF_PORTS banks, 2x FRAGMENT_DEPTH)
    logic [HALF_PORTS-1:0]                      bank_wr_en_a;
    logic [HALF_PORTS-1:0][WIDTH-1:0]           bank_d_a;
    logic [HALF_PORTS-1:0][BANK_ADDR_WIDTH-1:0] bank_addr_a;
    logic [HALF_PORTS-1:0][WIDTH-1:0]           bank_q_a;

    logic [HALF_PORTS-1:0]                      bank_wr_en_b;
    logic [HALF_PORTS-1:0][WIDTH-1:0]           bank_d_b;
    logic [HALF_PORTS-1:0][BANK_ADDR_WIDTH-1:0] bank_addr_b;
    logic [HALF_PORTS-1:0][WIDTH-1:0]           bank_q_b;

    for (genvar g = 0; g < HALF_PORTS; g++) begin : generate_tdp_bank
        simple_tdp_ram #(
            .WIDTH(WIDTH),
            .DEPTH(BANK_DEPTH),
            .OUTPUT_REG(BANK_OUTPUT_REG)
        ) bank (
            .clk    (clk),
            .wr_en_a(bank_wr_en_a[g]),
            .d_a    (bank_d_a[g]),
            .addr_a (bank_addr_a[g]),
            .q_a    (bank_q_a[g]),
            .wr_en_b(bank_wr_en_b[g]),
            .d_b    (bank_d_b[g]),
            .addr_b (bank_addr_b[g]),
            .q_b    (bank_q_b[g])
        );
    end

    // Port group A (0 .. HALF_PORTS-1) and B (HALF_PORTS .. PORTS-1)
    dp_fully_connected_half #(
        .HALF_PORTS                 (HALF_PORTS),
        .WIDTH                      (WIDTH),
        .ADDR_WIDTH                 (ADDR_WIDTH),
        .BANK_ADDR_WIDTH            (BANK_ADDR_WIDTH),
        .REORDER_DEPTH              (REORDER_DEPTH),
        .FIFO_DEPTH                 (FIFO_DEPTH),
        .FIFO_USE_DISTRIBUTED_RAM   (FIFO_USE_DISTRIBUTED_RAM),
        .REORDER_USE_DISTRIBUTED_RAM(REORDER_USE_DISTRIBUTED_RAM),
        .BANK_OUTPUT_REG            (BANK_OUTPUT_REG)
    ) half_a (
        .r_rst     (r_rst),
        .clk       (clk),
        .rd_en     (rd_en[HALF_PORTS-1:0]),
        .wr_en     (wr_en[HALF_PORTS-1:0]),
        .d         (d[HALF_PORTS-1:0]),
        .q         (q[HALF_PORTS-1:0]),
        .addr      (addr[HALF_PORTS-1:0]),
        .stall     (stall[HALF_PORTS-1:0]),
        .valid     (valid[HALF_PORTS-1:0]),
        .full      (full[HALF_PORTS-1:0]),
        .bank_wr_en(bank_wr_en_a),
        .bank_d    (bank_d_a),
        .bank_addr (bank_addr_a),
        .bank_q    (bank_q_a)
    );

    dp_fully_connected_half #(
        .HALF_PORTS                 (HALF_PORTS),
        .WIDTH                      (WIDTH),
        .ADDR_WIDTH                 (ADDR_WIDTH),
        .BANK_ADDR_WIDTH            (BANK_ADDR_WIDTH),
        .REORDER_DEPTH              (REORDER_DEPTH),
        .FIFO_DEPTH                 (FIFO_DEPTH),
        .FIFO_USE_DISTRIBUTED_RAM   (FIFO_USE_DISTRIBUTED_RAM),
        .REORDER_USE_DISTRIBUTED_RAM(REORDER_USE_DISTRIBUTED_RAM),
        .BANK_OUTPUT_REG            (BANK_OUTPUT_REG)
    ) half_b (
        .r_rst     (r_rst),
        .clk       (clk),
        .rd_en     (rd_en[PORTS-1:HALF_PORTS]),
        .wr_en     (wr_en[PORTS-1:HALF_PORTS]),
        .d         (d[PORTS-1:HALF_PORTS]),
        .q         (q[PORTS-1:HALF_PORTS]),
        .addr      (addr[PORTS-1:HALF_PORTS]),
        .stall     (stall[PORTS-1:HALF_PORTS]),
        .valid     (valid[PORTS-1:HALF_PORTS]),
        .full      (full[PORTS-1:HALF_PORTS]),
        .bank_wr_en(bank_wr_en_b),
        .bank_d    (bank_d_b),
        .bank_addr (bank_addr_b),
        .bank_q    (bank_q_b)
    );

endmodule
