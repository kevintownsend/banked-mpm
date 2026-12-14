# AGENTS.md

Operational guide for AI agents and contributors working in `banked-mpm`. See [README.md](README.md) for architecture diagrams, parameter tables, and user-facing documentation.

## 1. Repository Scope & Principles

- **Living codebase:** `banked-mpm` is independent from the archival 2015 paper repo (`A-Scalable-Unsegmented-Multi-port-Memory-for-FPGA-based-Systems`). You are free to improve existing RTL, refine microarchitectures, and add new banked multi-port memory topologies.
- **Living documentation:** Keep `docs/ARCHITECTURE.md` updated whenever changing pipeline stages, arbitration, buffering, bank mapping, or baseline metrics. `docs/paper_draft/` is a living LaTeX draft (the archival 2015 publication lives in `A-Scalable-Unsegmented-Multi-port-Memory-for-FPGA-based-Systems`); update it and rebuild `docs/paper_draft/A_Banked_Multi-port_Memory.pdf` via `make paper` for major architectural additions or evaluations.
- **Vendor-agnostic RTL:** Keep everything in `rtl/` self-contained, synthesizable IEEE 1800 SystemVerilog with zero vendor IP dependencies (no `.xci`, Xilinx/Intel primitives, or proprietary pragmas required for correctness).
- **Preserve interface compatibility:** Top-level memory cores should expose the shared 2D packed-array interface (`rst`, `clk`, `rd_en`, `wr_en`, `d`, `q`, `addr`, `stall`, `valid`, `full`)—or provide a thin wrapper conforming to it—so they plug directly into `tb/multi_port_memory_tb.sv` and `tb/multi_port_memory_bench.sv`.

## 2. Required Verification Gates

Run these before declaring any RTL or testbench change complete (mirrors `.github/workflows/ci.yml`):

```bash
make lint          # Verilator --lint-only -Wall (checks both WIDTH=64 and WIDTH=8)
make unit          # Unit testbenches for all RTL primitives in tb/unit/
make test-matrix   # Functional regression across port counts, widths, and depths
make synth-yosys   # Yosys read_verilog -sv elaboration + check -assert
```

Additional checks when relevant:
- **Performance / microarchitecture changes:** Run `make bench` (e.g. `make bench PORTS=8 REORDER_DEPTH=64 FIFO_DEPTH=64`) before and after, and report concrete throughput/latency deltas across all four workloads (`sequential`, `random`, `congested`, `segregated`).
- **FPGA synthesis (if Vivado is installed):** Run `make synth-vivado TOP=<module> PORTS=<N>` to verify timing and BRAM/LUT utilization.
- Do not leave untracked build artifacts behind (`build/` is gitignored, and `make clean` removes intermediates).

## 3. SystemVerilog & Toolchain Rules

Code in `rtl/` must pass **Verilator (`>= 5.0`), Yosys (`read_verilog -sv`), and Vivado** simultaneously:

- **Yosys SystemVerilog subset:** Native Yosys `read_verilog -sv` has limitations around packed structs. Instantiate `typedef struct packed` packet variables as per-lane scalars inside `for (genvar ...)` blocks rather than arrays of structs, and avoid `$bits(typedef)` in bit-range expressions (use explicit `localparam int` widths as in `omega_multi_port_memory.sv` and `fully_connected_multi_port_memory.sv`).
- **Zero Verilator `-Wall` warnings:** `make lint` treats warnings as errors. Match bit widths explicitly; if a packed struct intentionally leaves fields unused at a consumer (e.g. `src_port` after routing), wrap only the specific declaration in narrow `/* verilator lint_off UNUSEDSIGNAL */` / `lint_on` guards.
- **Elaboration-time parameter checks:** Validate power-of-2 and buffer-depth constraints with generate-if `$error(...)` blocks so invalid parameter combinations fail cleanly during both simulation and synthesis.
- **BRAM / RAM inference:** Write memory arrays as clean synchronous `always_ff @(posedge clk)` (or per-port `always @(posedge clk)` in `rtl/simple_tdp_ram.sv` wrapped in a narrow `MULTIDRIVEN` lint guard for Vivado TDP `RAMB36E1` inference) templates without resets on the storage array (see `rtl/simple_ram.sv`, `rtl/simple_tdp_ram.sv`, `rtl/reorder_queue.sv`, `rtl/linked_list_fifo.sv`, `rtl/std_fifo.sv`). Adding async reset loops over RAM arrays destroys BRAM inference; keep optional BRAM output registers (`OUTPUT_REG`) resetless so Vivado packs `DOA_REG`/`DOB_REG`.

## 4. Hardware & Protocol Invariants

Check these invariants whenever modifying existing cores or designing new ones:

- **Registered reset & reset scrubbing:** Top-level cores register `rst` (`r_rst <= rst`), and stateful RAM-backed blocks (`reorder_queue`, `linked_list_fifo`) scrub internal occupancy/pointer RAMs after reset deassertion. `full` **must** remain asserted until all internal initialization finishes.
- **Input `full` skid margin:** Top-level cores register incoming requests (`send_reorder_*`) for 1 cycle before enqueueing into internal FIFOs, and `cross_bar` registers `almost_full` by default (`REGISTER_ALMOST_FULL = 1`). External `full` must be driven from `almost_full` (with sufficient headroom for all upstream pipeline registers), never raw FIFO `full`.
  - In `fully_connected_multi_port_memory` and `dp_fully_connected_multi_port_memory`, `send_cross_bar` uses `ALMOST_FULL_THRESHOLD = 3`, while `recv_cross_bar`'s registered `almost_full` (`RECV_AF_THRESHOLD = 6 + (BANK_OUTPUT_REG != 0)`, i.e. `7` by default) stalls `send_cross_bar` to cover `REGISTER_ALMOST_FULL`, `arbiter`'s pipelined `r_pop_oh` + crossbar registers, `BANK_OUTPUT_REG`, and bank metadata alignment without overflowing `recv_cross_bar`.
- **Narrow-`WIDTH` metadata multiplexing:** Read requests carry metadata (`index_tag`, plus `src_port` in `fully_connected_multi_port_memory`) inside the request data field. Always size internal request payload width as `max(WIDTH, META_BITS)` and verify with `WIDTH=8` (`make lint` and `make test-matrix` test this explicitly).
- **Omega `counter_pipeline` cycle alignment:** In `rtl/omega_multi_port_memory.sv` and `rtl/dp_omega_half.sv`, `PIPE_DEPTH` and the tap indices for `request_min_control` and `recv_min_control` are coupled to the exact cycle latencies of `linked_list_fifo`, `send_buffer_stage_data_r`, `omega_network_ff` (`2` cycles per stage via `basic_switch_ff`), and bank RAM (`BANK_LATENCY = 1 + (BANK_OUTPUT_REG != 0)`). Any pipeline-stage change requires recomputing those tap offsets.
- **Ordering contract:**
  - Read responses on any single port `p` must return in strict issue order (unless a caller explicitly opts into an out-of-order mode).
  - Same-port read-after-write (RAW) to the same address must observe the written value.
  - Cross-port coherence is **not** assumed by default; if an architecture adds it, document the exact guarantee and add a coherence test.
- **Simulation assertions:** Preserve `` `ifndef SYNTHESIS `` runtime checks (`$fatal(1)`) in top-level cores for internal FIFO overflow and requests issued while `full[p]` is high.

## 5. Checklist for Adding Primitives or New Architectures

When adding a new RTL module or top-level memory architecture, keep the build and verification wiring in sync:

1. **RTL:** Add synthesizable SystemVerilog under `rtl/` with matching copyright header and `` `timescale 1ns/1ps ``.
2. **Unit tests:** For any new building block, add a self-checking unit testbench in `tb/unit/<module>_tb.sv` and register it under `unit:` in `Makefile`.
3. **Architecture registry (`archs.mk`):** Register the new architecture in `archs.mk` (append `<name>` to `ARCHS` and define `ARCH_<name>_TOP`, `ARCH_<name>_SRCS`, and `ARCH_<name>_FIFO_DEPTH`). `Makefile`, `tb/multi_port_memory_tb.sv`, `tb/multi_port_memory_bench.sv`, `scripts/compare.py`, and `synth/vivado.tcl` automatically pick up registered architectures for `lint`, `test`, `test-matrix`, `bench`, `compare`, `synth-yosys`, and `synth-vivado`.
4. **Standalone Yosys script (optional):** Keep `synth/yosys.ys` working as a standalone reference check; `make synth-yosys` uses `archs.mk` directly.
5. **Docs:** Update `README.md` (architecture comparison table, repository layout, and any new parameters/commands), record microarchitecture/pipeline details and baseline deltas in `docs/ARCHITECTURE.md`, and update `docs/paper_draft/` for major architectural changes.
