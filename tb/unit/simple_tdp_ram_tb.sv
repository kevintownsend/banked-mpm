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

module simple_tdp_ram_tb;
    localparam int WIDTH      = 32;
    localparam int DEPTH      = 64;
    localparam int ADDR_WIDTH = $clog2(DEPTH);

    logic                  clk;
    logic                  wr_en_a;
    logic [WIDTH-1:0]      d_a;
    logic [ADDR_WIDTH-1:0] addr_a;
    logic [WIDTH-1:0]      q_a;
    logic                  wr_en_b;
    logic [WIDTH-1:0]      d_b;
    logic [ADDR_WIDTH-1:0] addr_b;
    logic [WIDTH-1:0]      q_b;
    logic [WIDTH-1:0]      q_a_reg;
    logic [WIDTH-1:0]      q_b_reg;

    simple_tdp_ram #(
        .WIDTH(WIDTH),
        .DEPTH(DEPTH),
        .OUTPUT_REG(0)
    ) dut (
        .clk(clk),
        .wr_en_a(wr_en_a),
        .d_a(d_a),
        .addr_a(addr_a),
        .q_a(q_a),
        .wr_en_b(wr_en_b),
        .d_b(d_b),
        .addr_b(addr_b),
        .q_b(q_b)
    );

    simple_tdp_ram #(
        .WIDTH(WIDTH),
        .DEPTH(DEPTH),
        .OUTPUT_REG(1)
    ) dut_reg (
        .clk(clk),
        .wr_en_a(wr_en_a),
        .d_a(d_a),
        .addr_a(addr_a),
        .q_a(q_a_reg),
        .wr_en_b(wr_en_b),
        .d_b(d_b),
        .addr_b(addr_b),
        .q_b(q_b_reg)
    );

    initial begin
        clk = 1'b0;
        forever #5 clk = ~clk;
    end

    initial begin
        #100000;
        $display("ERROR: simple_tdp_ram_tb watchdog timeout");
        $fatal(1);
    end

    initial begin
        wr_en_a = 1'b0;
        wr_en_b = 1'b0;
        d_a     = '0;
        d_b     = '0;
        addr_a  = '0;
        addr_b  = '0;
        @(negedge clk);

        // 1. Concurrent independent writes on both ports (A -> even, B -> odd)
        for (int i = 0; i < DEPTH / 2; i++) begin
            wr_en_a = 1'b1;
            addr_a  = ADDR_WIDTH'(2 * i);
            d_a     = 32'hA000_0000 + i;
            wr_en_b = 1'b1;
            addr_b  = ADDR_WIDTH'(2 * i + 1);
            d_b     = 32'hB000_0000 + i;
            @(negedge clk);
        end
        wr_en_a = 1'b0;
        wr_en_b = 1'b0;

        // 2. Cross-port reads (A reads odd addresses written by B; B reads even written by A)
        for (int i = 0; i < DEPTH / 2; i++) begin
            addr_a = ADDR_WIDTH'(2 * i + 1);
            addr_b = ADDR_WIDTH'(2 * i);
            @(negedge clk);
            if (q_a !== (32'hB000_0000 + i)) begin
                $display("ERROR: port A cross-read mismatch idx=%0d got=%0h exp=%0h", i, q_a, 32'hB000_0000 + i);
                $fatal(1);
            end
            if (q_b !== (32'hA000_0000 + i)) begin
                $display("ERROR: port B cross-read mismatch idx=%0d got=%0h exp=%0h", i, q_b, 32'hA000_0000 + i);
                $fatal(1);
            end
        end

        // 3. Simultaneous read-first on port A + write/read on port B
        wr_en_a = 1'b1;
        addr_a  = ADDR_WIDTH'(0);
        d_a     = 32'hDEAD_BEEF;
        wr_en_b = 1'b0;
        addr_b  = ADDR_WIDTH'(3);
        @(negedge clk);
        if (q_a !== 32'hA000_0000) begin
            $display("ERROR: port A read-first mismatch got=%0h exp=%0h", q_a, 32'hA000_0000);
            $fatal(1);
        end
        if (q_b !== 32'hB000_0001) begin
            $display("ERROR: port B concurrent read mismatch got=%0h exp=%0h", q_b, 32'hB000_0001);
            $fatal(1);
        end

        wr_en_a = 1'b0;
        addr_b  = ADDR_WIDTH'(0);
        @(negedge clk);
        if (q_b !== 32'hDEAD_BEEF) begin
            $display("ERROR: port B read-after-write mismatch got=%0h exp=%0h", q_b, 32'hDEAD_BEEF);
            $fatal(1);
        end
        // OUTPUT_REG=1 lags by 1 extra clock cycle
        if (q_b_reg !== 32'hB000_0001) begin
            $display("ERROR: dut_reg port B pipelined mismatch got=%0h exp=%0h", q_b_reg, 32'hB000_0001);
            $fatal(1);
        end
        @(negedge clk);
        if (q_b_reg !== 32'hDEAD_BEEF) begin
            $display("ERROR: dut_reg port B delayed RAW mismatch got=%0h exp=%0h", q_b_reg, 32'hDEAD_BEEF);
            $fatal(1);
        end

        // 4. Verify OUTPUT_REG=1 cross-port read pipeline latency
        addr_a = ADDR_WIDTH'(1);
        addr_b = ADDR_WIDTH'(2);
        @(negedge clk);
        addr_a = ADDR_WIDTH'(5);
        addr_b = ADDR_WIDTH'(4);
        @(negedge clk);
        if ((q_a_reg !== 32'hB000_0000) || (q_b_reg !== 32'hA000_0001)) begin
            $display("ERROR: dut_reg pipeline alignment mismatch qa=%0h qb=%0h", q_a_reg, q_b_reg);
            $fatal(1);
        end
        @(negedge clk);
        if ((q_a_reg !== 32'hB000_0002) || (q_b_reg !== 32'hA000_0002)) begin
            $display("ERROR: dut_reg pipeline step 2 mismatch qa=%0h qb=%0h", q_a_reg, q_b_reg);
            $fatal(1);
        end

        $display("PASS: simple_tdp_ram_tb (%0d words verified, OUTPUT_REG=0/1)", DEPTH);
        $finish;
    end

endmodule
