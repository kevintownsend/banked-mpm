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

module dp_fully_connected_half #(
    parameter int HALF_PORTS                  = 4,
    parameter int WIDTH                       = 64,
    parameter int ADDR_WIDTH                  = 12,
    parameter int BANK_ADDR_WIDTH             = 10,
    parameter int REORDER_DEPTH               = 32,
    parameter int FIFO_DEPTH                  = 32,
    parameter int FIFO_USE_DISTRIBUTED_RAM    = 1,
    parameter int REORDER_USE_DISTRIBUTED_RAM = 1,
    parameter int BANK_OUTPUT_REG             = 1
) (
    input  logic                                     r_rst,
    input  logic                                     clk,
    input  logic [HALF_PORTS-1:0]                    rd_en,
    input  logic [HALF_PORTS-1:0]                    wr_en,
    input  logic [HALF_PORTS-1:0][WIDTH-1:0]         d,
    output logic [HALF_PORTS-1:0][WIDTH-1:0]         q,
    input  logic [HALF_PORTS-1:0][ADDR_WIDTH-1:0]    addr,
    input  logic [HALF_PORTS-1:0]                    stall,
    output logic [HALF_PORTS-1:0]                    valid,
    output logic [HALF_PORTS-1:0]                    full,
    output logic [HALF_PORTS-1:0]                    bank_wr_en,
    output logic [HALF_PORTS-1:0][WIDTH-1:0]         bank_d,
    output logic [HALF_PORTS-1:0][BANK_ADDR_WIDTH-1:0] bank_addr,
    input  logic [HALF_PORTS-1:0][WIDTH-1:0]         bank_q
);

    localparam int HALF_PORTS_ADDR_WIDTH = $clog2(HALF_PORTS);
    localparam int REORDER_BITS          = $clog2(REORDER_DEPTH) + 1;
    localparam int REQ_META_BITS         = REORDER_BITS + HALF_PORTS_ADDR_WIDTH;
    localparam int REQ_DATA_WIDTH        = (WIDTH > REQ_META_BITS) ? WIDTH : REQ_META_BITS;
    localparam int SEND_CB_WIDTH         = 1 + ADDR_WIDTH + REQ_DATA_WIDTH;
    localparam int RECV_CB_WIDTH         = WIDTH + REORDER_BITS + HALF_PORTS_ADDR_WIDTH;
    localparam int RQ_WIDTH              = WIDTH + REORDER_BITS;
    localparam int BANK_LATENCY          = 1 + ((BANK_OUTPUT_REG != 0) ? 1 : 0);
    localparam int RECV_AF_THRESHOLD     = 6 + ((BANK_OUTPUT_REG != 0) ? 1 : 0);

    typedef struct packed {
        logic [REQ_DATA_WIDTH-1:0]        data;
        logic [BANK_ADDR_WIDTH-1:0]       addr_high;
        logic [HALF_PORTS_ADDR_WIDTH-1:0] bank_id;
        logic                             wr_en;
    } send_pkt_t;

    typedef struct packed {
        logic [WIDTH-1:0]                 data;
        logic [REORDER_BITS-1:0]          tag;
        logic [HALF_PORTS_ADDR_WIDTH-1:0] src_port;
    } recv_pkt_t;

    logic [HALF_PORTS-1:0] reorder_full;
    logic [HALF_PORTS-1:0] send_cross_bar_full;
    logic [HALF_PORTS-1:0] send_cross_bar_almost_full;
    logic [HALF_PORTS-1:0] recv_cross_bar_full;
    logic [HALF_PORTS-1:0] recv_cross_bar_almost_full;

    assign full = reorder_full | send_cross_bar_almost_full;

    // -------------------------------------------------------------------------
    // Reorder Queues & Input Request Registration
    // -------------------------------------------------------------------------
    logic [HALF_PORTS-1:0]            send_reorder_valid;
    logic [HALF_PORTS-1:0]            send_reorder_write;
    logic [HALF_PORTS_ADDR_WIDTH-1:0] send_reorder_addr_low  [0:HALF_PORTS-1];
    logic [BANK_ADDR_WIDTH-1:0]       send_reorder_addr_high [0:HALF_PORTS-1];
    logic [REQ_DATA_WIDTH-1:0]        send_reorder_data      [0:HALF_PORTS-1];

    logic [REORDER_BITS-1:0]                  index_tag               [0:HALF_PORTS-1];
    logic [HALF_PORTS-1:0]                    recv_cross_bar_valid;
    /* verilator lint_off UNUSEDSIGNAL */
    logic [HALF_PORTS-1:0][RECV_CB_WIDTH-1:0] recv_cross_bar_q_bus;
    /* verilator lint_on UNUSEDSIGNAL */
    logic [RQ_WIDTH-1:0]                      recv_reorder_stage_data [0:HALF_PORTS-1];

    for (genvar g = 0; g < HALF_PORTS; g++) begin : generate_reorder
        /* verilator lint_off UNUSEDSIGNAL */
        recv_pkt_t recv_pkt;
        /* verilator lint_on UNUSEDSIGNAL */
        assign recv_pkt = recv_cross_bar_q_bus[g];

        reorder_queue #(
            .WIDTH(RQ_WIDTH),
            .DEPTH(REORDER_DEPTH),
            .D_INDEX_LOCATION(0),
            .USE_DISTRIBUTED_RAM(REORDER_USE_DISTRIBUTED_RAM)
        ) rq (
            .rst(r_rst),
            .clk(clk),
            .increment(rd_en[g] && !r_rst),
            .index_tag(index_tag[g]),
            .full(reorder_full[g]),
            .wr_en(recv_cross_bar_valid[g]),
            .d({recv_pkt.data, recv_pkt.tag}),
            .q(recv_reorder_stage_data[g]),
            .valid(valid[g]),
            .stall(stall[g])
        );

        assign q[g] = recv_reorder_stage_data[g][REORDER_BITS +: WIDTH];
    end

    always_ff @(posedge clk) begin
        if (r_rst) begin
            send_reorder_valid <= '0;
            send_reorder_write <= '0;
            for (int i = 0; i < HALF_PORTS; i++) begin
                send_reorder_addr_low[i]  <= '0;
                send_reorder_addr_high[i] <= '0;
                send_reorder_data[i]      <= '0;
            end
        end else begin
            for (int i = 0; i < HALF_PORTS; i++) begin
                send_reorder_valid[i]     <= rd_en[i] || wr_en[i];
                send_reorder_write[i]     <= wr_en[i];
                send_reorder_addr_low[i]  <= addr[i][HALF_PORTS_ADDR_WIDTH-1:0];
                send_reorder_addr_high[i] <= addr[i][ADDR_WIDTH-1:HALF_PORTS_ADDR_WIDTH];
                send_reorder_data[i]      <= '0;
                if (wr_en[i]) begin
                    send_reorder_data[i][WIDTH-1:0] <= d[i];
                end else if (rd_en[i]) begin
                    send_reorder_data[i][REQ_META_BITS-1:0] <= {index_tag[i], i[HALF_PORTS_ADDR_WIDTH-1:0]};
                end
            end
        end
    end

    // -------------------------------------------------------------------------
    // Request Crossbar (Sub-ports -> Shared TDP Banks)
    // -------------------------------------------------------------------------
    logic [HALF_PORTS-1:0][SEND_CB_WIDTH-1:0] send_reorder_stage_bus;
    logic [HALF_PORTS-1:0]                    send_cross_bar_valid;
    /* verilator lint_off UNUSEDSIGNAL */
    logic [HALF_PORTS-1:0][SEND_CB_WIDTH-1:0] send_cross_bar_q_bus;
    /* verilator lint_on UNUSEDSIGNAL */

    for (genvar g = 0; g < HALF_PORTS; g++) begin : gen_pack_send_cb
        send_pkt_t pkt_in;

        always_comb begin
            pkt_in.data               = send_reorder_data[g];
            pkt_in.addr_high          = send_reorder_addr_high[g];
            pkt_in.bank_id            = send_reorder_addr_low[g];
            pkt_in.wr_en              = send_reorder_write[g];
            send_reorder_stage_bus[g] = pkt_in;
        end
    end

    cross_bar #(
        .WIDTH(SEND_CB_WIDTH),
        .IN_PORTS(HALF_PORTS),
        .OUT_PORTS(HALF_PORTS),
        .FIFO_DEPTH(FIFO_DEPTH),
        .OUT_PORT_ADDR_LSB(1),
        .ALMOST_FULL_THRESHOLD(3),
        .FIFO_USE_DISTRIBUTED_RAM(FIFO_USE_DISTRIBUTED_RAM),
        .REGISTER_ALMOST_FULL(1)
    ) send_cross_bar (
        .rst(r_rst),
        .clk(clk),
        .wr_en(send_reorder_valid),
        .d(send_reorder_stage_bus),
        .full(send_cross_bar_full),
        .valid(send_cross_bar_valid),
        .q(send_cross_bar_q_bus),
        .stall(recv_cross_bar_almost_full),
        .almost_full(send_cross_bar_almost_full)
    );

    logic [HALF_PORTS-1:0]                       send_cb_write;
    logic [REQ_DATA_WIDTH-1:0]                   send_cb_data           [0:HALF_PORTS-1];
    logic [WIDTH-1:0]                            recv_memory_data       [0:HALF_PORTS-1];
    logic [HALF_PORTS-1:0]                       recv_memory_valid_pipe [0:BANK_LATENCY-1];
    logic [HALF_PORTS-1:0][REQ_META_BITS-1:0]    recv_memory_meta_pipe  [0:BANK_LATENCY-1];
    logic [HALF_PORTS-1:0]                       recv_memory_valid;
    logic [HALF_PORTS-1:0][REQ_META_BITS-1:0]    recv_memory_meta;

    for (genvar g = 0; g < HALF_PORTS; g++) begin : connect_bank_port
        /* verilator lint_off UNUSEDSIGNAL */
        send_pkt_t pkt_out;
        /* verilator lint_on UNUSEDSIGNAL */
        assign pkt_out             = send_cross_bar_q_bus[g];
        assign send_cb_write[g]    = pkt_out.wr_en;
        assign send_cb_data[g]     = pkt_out.data;
        assign bank_wr_en[g]       = send_cross_bar_valid[g] && pkt_out.wr_en;
        assign bank_d[g]           = pkt_out.data[WIDTH-1:0];
        assign bank_addr[g]        = pkt_out.addr_high;
        assign recv_memory_data[g] = bank_q[g];
    end

    always_ff @(posedge clk) begin
        if (r_rst) begin
            for (int s = 0; s < BANK_LATENCY; s++) begin
                recv_memory_valid_pipe[s] <= '0;
                recv_memory_meta_pipe[s]  <= '0;
            end
        end else begin
            for (int i = 0; i < HALF_PORTS; i++) begin
                recv_memory_valid_pipe[0][i] <= send_cross_bar_valid[i] && !send_cb_write[i];
                recv_memory_meta_pipe[0][i]  <= send_cb_data[i][REQ_META_BITS-1:0];
            end
            for (int s = 0; s < BANK_LATENCY - 1; s++) begin
                recv_memory_valid_pipe[s+1] <= recv_memory_valid_pipe[s];
                recv_memory_meta_pipe[s+1]  <= recv_memory_meta_pipe[s];
            end
        end
    end

    assign recv_memory_valid = recv_memory_valid_pipe[BANK_LATENCY-1];
    assign recv_memory_meta  = recv_memory_meta_pipe[BANK_LATENCY-1];

    // -------------------------------------------------------------------------
    // Response Crossbar (Shared TDP Banks -> Sub-ports)
    // -------------------------------------------------------------------------
    logic [HALF_PORTS-1:0][RECV_CB_WIDTH-1:0] recv_memory_stage_bus;

    for (genvar g = 0; g < HALF_PORTS; g++) begin : gen_pack_recv_cb
        recv_pkt_t mem_resp;

        always_comb begin
            mem_resp.data            = recv_memory_data[g];
            mem_resp.tag             = recv_memory_meta[g][REQ_META_BITS-1:HALF_PORTS_ADDR_WIDTH];
            mem_resp.src_port        = recv_memory_meta[g][HALF_PORTS_ADDR_WIDTH-1:0];
            recv_memory_stage_bus[g] = mem_resp;
        end
    end

    cross_bar #(
        .WIDTH(RECV_CB_WIDTH),
        .IN_PORTS(HALF_PORTS),
        .OUT_PORTS(HALF_PORTS),
        .FIFO_DEPTH(FIFO_DEPTH),
        .OUT_PORT_ADDR_LSB(0),
        .ALMOST_FULL_THRESHOLD(RECV_AF_THRESHOLD),
        .FIFO_USE_DISTRIBUTED_RAM(FIFO_USE_DISTRIBUTED_RAM),
        .REGISTER_ALMOST_FULL(1)
    ) recv_cross_bar (
        .rst(r_rst),
        .clk(clk),
        .wr_en(recv_memory_valid),
        .d(recv_memory_stage_bus),
        .full(recv_cross_bar_full),
        .valid(recv_cross_bar_valid),
        .q(recv_cross_bar_q_bus),
        .stall('0),
        .almost_full(recv_cross_bar_almost_full)
    );

`ifndef SYNTHESIS
    always_ff @(posedge clk) begin
        if (!r_rst) begin
            for (int i = 0; i < HALF_PORTS; i++) begin
                if (send_cross_bar_full[i] && send_reorder_valid[i]) begin
                    $display("ERROR: %0t %m send_cross_bar overflow on port %0d", $time, i);
                    $fatal(1);
                end
                if (recv_cross_bar_full[i] && recv_memory_valid[i]) begin
                    $display("ERROR: %0t %m recv_cross_bar overflow on bank %0d", $time, i);
                    $fatal(1);
                end
                if (full[i] && (rd_en[i] || wr_en[i])) begin
                    $display("ERROR: %0t %m request issued while full on port %0d", $time, i);
                    $fatal(1);
                end
            end
        end
    end
`endif

endmodule
