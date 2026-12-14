# Living Architecture Notes (`docs/ARCHITECTURE.md`)

Day-to-day microarchitecture, pipeline, timing, and benchmark notes for `banked-mpm`.

## 1. Documentation Map

| Document | Audience & Purpose | Update Cadence |
| --- | --- | --- |
| [README.md](../README.md) | User-facing overview, quickstart, interface spec, and roadmap | When adding cores, changing top-level ports/parameters, or completing roadmap items |
| [AGENTS.md](../AGENTS.md) | Operational rules, EDA/SV subset constraints, invariants, and verification gates | When build/test workflows or toolchain invariants change |
| [docs/ARCHITECTURE.md](./ARCHITECTURE.md) | Living RTL internals, pipeline latencies, critical paths, and measured baselines | With every microarchitectural or timing/area change |
| [docs/paper_draft/](./paper_draft) | Living LaTeX technical manuscript & TikZ figures (PDF rebuilt via `make paper`) | At major architectural milestones or evaluation updates |

> The frozen 2015 publication remains in [`A-Scalable-Unsegmented-Multi-port-Memory-for-FPGA-based-Systems`](https://github.com/kevintownsend/A-Scalable-Unsegmented-Multi-port-Memory-for-FPGA-based-Systems).

---

## 2. Shared Interface & Memory Model

Both `omega_multi_port_memory` and `fully_connected_multi_port_memory` conform to a common 2D packed-array SystemVerilog port contract:

- **Address interleaving:** `DEPTH = FRAGMENT_DEPTH * PORTS`, `ADDR_WIDTH = $clog2(DEPTH)`, `PORTS_ADDR_WIDTH = $clog2(PORTS)`, `BANK_ADDR_WIDTH = ADDR_WIDTH - PORTS_ADDR_WIDTH`.
  - Low bits `addr[p][PORTS_ADDR_WIDTH-1:0]` select the destination bank (`0 .. PORTS-1`).
  - Upper bits `addr[p][ADDR_WIDTH-1:PORTS_ADDR_WIDTH]` index within that bank's `simple_ram`.
- **Registered reset & RAM scrubbing:** Both cores register `rst` (`r_rst <= rst`). Stateful RAM-backed primitives (`reorder_queue` and `linked_list_fifo`) scrub internal occupancy/pointer RAMs after reset deassertion and keep `full` asserted until initialization completes.
- **Narrow-`WIDTH` metadata multiplexing:** Read requests carry return metadata inside the request data field (`index_tag` of width `REORDER_BITS = $clog2(REORDER_DEPTH) + 1`, plus `src_port` of width `PORTS_ADDR_WIDTH` in `fully_connected_multi_port_memory`). Internal request data widths are always sized as `max(WIDTH, META_BITS)` so `WIDTH=8` configurations do not truncate tags.
- **Ordering semantics:**
  - Read responses on any single port `p` return strictly in issue order (enforced by per-port `reorder_queue`).
  - Same-port read-after-write (RAW) to the same address is ordered because both traverse the same bank lane in issue order.
  - Cross-port coherence is **not** guaranteed by default due to variable queuing/routing latency across banks.

---

## 3. Fully-Connected Multi-Port Memory (`rtl/fully_connected_multi_port_memory.sv`)

### Pipeline & Latency Breakdown

For a non-contended read on port `p`:

1. **Input registration (`send_reorder_*`, 1 cycle):** Captures `rd_en`/`wr_en`, splits `addr`, packs `{index_tag, src_port}` on reads, and increments `reorder_queue` (`end_ptr`) on the incoming `rd_en`.
2. **Request crossbar (`send_cross_bar`, `cross_bar` + `arbiter`):**
   - `N` output-side `arbiter` instances (one per bank), each containing `N` per-source `std_fifo` lanes (`N^2` FIFOs total).
   - Pipelined `arbiter` adds a registered `r_pop_oh` grant stage (3 cycles from `grant -> r_pop_oh -> fifo_q/r_valid -> q/r_valid2`).
3. **Bank RAM & metadata align (`scratch_memory_fragment` + `recv_memory_*`, `BANK_LATENCY` = 2 cycles):**
   - `simple_ram` / `simple_tdp_ram` enable `BANK_OUTPUT_REG = 1` (`DOA_REG`/`DOB_REG` inside BRAM, 2-cycle bank read); `recv_memory_valid_pipe` and `recv_memory_meta_pipe` (`{tag, src_port}`) delay metadata in parallel by `BANK_LATENCY` cycles.
4. **Response crossbar (`recv_cross_bar`, `cross_bar` + `arbiter`):** Routes `{data, tag, src_port}` back to `src_port` (3 cycles `grant -> r_pop_oh -> valid/q`).
5. **Reorder queue (`reorder_queue`):** Writes response into `ram[tag]` and updates `occupancy_array`; pops in `beg_ptr` order whenever `beg_ptr[ADDR_DEPTH_WIDTH] == occupancy_array_q` and `!stall[p]`.

Observed uncontended `Segregated` drain latency in `multi_port_memory_bench` (`PORTS=4, 8, 16`) is **13 cycles**.

### Pipelined Work-Conserving Horizontal Round-Robin Arbiter (`rtl/arbiter.sv`)

- **Lookahead grant & registered `r_pop_oh`:** Drives `pop = r_pop_oh` directly from flip-flops. Eligibility uses `req[lane] = r_pop_oh[lane] ? !almost_empty[lane] : !empty[lane]` (with `ALMOST_EMPTY_COUNT = 1`, i.e. `count <= 1`), sustaining back-to-back 1-item/cycle streaming on a single active lane without underflow or bubbles.
- **Parallel prefix-OR priority & mask update:** Replaces carry-chain `x & (~x + 1)` encoders with shared combinational prefix-OR flags (`masked_prior`, `unmasked_prior`) feeding both `grant_oh` and `next_rr_mask`, while one-hot-to-binary `pop_idx` decodes off the registered `r_pop_oh` vector.
- **Properties:** Zero empty-lane bubbles and horizontal round-robin rotation (`rr_mask` advances when `!stall && any_req`), breaking the `r_empty -> grant -> pop -> std_fifo/CE` critical loop.

### Registered-Flag & Configurable-RAM `std_fifo` (`rtl/std_fifo.sv`) and `cross_bar` (`rtl/cross_bar.sv`)

- `r_count`, `r_empty`, `r_full`, `r_almost_empty`, and `r_almost_full` are maintained in flip-flops on `push ^ pop` transitions (and `r_beg`/`r_end` are narrowed to `[DEPTH_ADDR_WIDTH-1:0]`).
- **Why registered flags + registered `cross_bar.almost_full`:** Registering `std_fifo` status flags eliminates combinational pointer comparators ahead of the arbiter; enabling `REGISTER_ALMOST_FULL = 1` in `cross_bar.sv` registers the `N`-way `almost_full` OR-reduction so it drops off both `recv_cross_bar -> send_cross_bar.stall` and external `full`.
- **Distributed RAM vs. BRAM (`USE_DISTRIBUTED_RAM`, default `(DEPTH <= 64) ? 1 : 0`):** Shallow crossbar lane FIFOs (`DEPTH <= 64`) default to `(* ram_style = "distributed" *)` with asynchronous read (`ram_rdata = ram[r_end]`) captured into the registered `q` output, keeping exact 1-cycle read latency while avoiding Block RAM consumption on `2 * N^2` shallow lanes. Setting `FIFO_USE_DISTRIBUTED_RAM=0` reverts to synchronous BRAM-inferable storage.

### Backpressure Skid Margins

- `send_cross_bar` (`ALMOST_FULL_THRESHOLD = 3`, `REGISTER_ALMOST_FULL = 1`): External `full = reorder_full | send_cross_bar_almost_full` covers the 1-cycle `send_reorder_*` input register plus the 1-cycle registered `almost_full`.
- `recv_cross_bar` (`RECV_AF_THRESHOLD = 6 + (BANK_OUTPUT_REG != 0)` = `7`, `REGISTER_ALMOST_FULL = 1`): Drives `send_cross_bar.stall` to absorb packets in flight across `recv_cross_bar`'s registered `almost_full`, `send_cross_bar`'s 3-cycle pipeline (`r_pop_oh`, `fifo_q`, `q`), `BANK_LATENCY` (2 cycles when `BANK_OUTPUT_REG = 1`), and `recv_memory_*` without overflowing.

### Known Bottlenecks & Next Levers

- **`O(N^2)` LUT/FF scaling:** With `FIFO_USE_DISTRIBUTED_RAM=1` and `REORDER_USE_DISTRIBUTED_RAM=1` (defaults for `DEPTH <= 64`), 8-port Vivado synthesis drops from `208` BRAM tiles to **`8` BRAM tiles** (the 8 actual memory banks) at the cost of `7104` LUTRAMs (`LUT as Memory`) and `14666` registers (`dp_fully_connected` halves these to `3904` LUTRAMs and `8690` registers).
  - Next levers: Decoupling `PORTS` from `BANKS` and post-place-and-route (`impl`) physical timing characterization.

---

## 4. Omega Multi-Port Memory (`rtl/omega_multi_port_memory.sv`)

### Pipeline & `counter_pipeline` Alignment

Requests and responses share a deterministic lockstep schedule driven by `rr_counter` (`i ^ rr_counter_fat[i]`):

- `COUNTER_LL_STAGES = 1`, `SEND_MIN_STAGES = 2`, `BANK_OUTPUT_REG = 1` (default, giving `BANK_LATENCY = 1 + (BANK_OUTPUT_REG != 0)` = `2` cycles), `PORTS_ADDR_WIDTH = $clog2(PORTS)`
- `PIPE_DEPTH = COUNTER_LL_STAGES + SEND_MIN_STAGES + 1 + BANK_LATENCY + 2 * PORTS_ADDR_WIDTH + 2 * (PORTS_ADDR_WIDTH - 1)`
- Each `omega_network_ff` has `PORTS_ADDR_WIDTH` stages of `basic_switch_ff`, and each `basic_switch_ff` adds **2 cycles** of latency (`*_in_r` -> `*_out`).
- `request_min_control` taps `counter_pipeline` at `COUNTER_LL_STAGES + SEND_MIN_STAGES + 1 + 2*i`.
- `recv_min_control` taps `counter_pipeline` at `COUNTER_LL_STAGES + SEND_MIN_STAGES + 1 + BANK_LATENCY + 2*PORTS_ADDR_WIDTH + 2*i`.
- Memory banks (`simple_ram` / `simple_tdp_ram`) enable `OUTPUT_REG = BANK_OUTPUT_REG` so Vivado absorbs the second output register (`DOA_REG`/`DOB_REG`) inside the BRAM primitive, and `recv_memory_valid_pipe` / `recv_memory_reorder_pipe` delay bank metadata by `BANK_LATENCY` cycles to match.
- Any change to `linked_list_fifo`, `send_buffer_stage_data_r`, `basic_switch_ff`, or `BANK_OUTPUT_REG` requires keeping these tap offsets synchronized.

### `linked_list_fifo` (`rtl/linked_list_fifo.sv`)

- Stores `FIFOS = PORTS` logical queues ("colors") in a single-port-write/read data BRAM (`ram`), distributed-RAM link table (`linked_ram`), distributed-RAM head/tail tables (`r_beg`, `r_end`), and a separate free-slot stack (`free_top` register + distributed `free_ram` stack + `free_sp`/`free_rd_idx` + registered `r_full`, `r_almost_full`, and dedicated sync-reset/CE `free_count`).
- Separating the free-slot stack and push/pop RAM ports eliminates the combinational `state -> r_beg -> linked_ram -> free` critical loop, and setting `PREFETCH_POP_HEAD = 1` registers `r_beg[empty_check_fifo]` one cycle ahead using Omega's non-repeating lookahead schedule (`request_routing_check`).
- Reserves one empty tail slot per color, so usable capacity is `FIFO_DEPTH - PORTS` (`FIFO_DEPTH > PORTS` enforced at elaboration).
- Synchronous reset FSM (`RST_PTRS -> RST_FREE -> STEADY`) initializes `r_beg`/`r_end` and the `free_ram` stack while holding `full` asserted.

### Known Bottlenecks & Next Levers

- **Fixed XOR schedule:** Under segregated traffic (each port targeting a single fixed bank), each port matches its target color only once every `PORTS` cycles (`~1/N` throughput).
- Next levers: Demand-driven/adaptive multistage scheduling (or Clos/Benes routing) and dual-port BRAM banking.

---

## 5. True Dual-Port BRAM Banking (`dp_fully_connected`, `dp_omega`)

Every FPGA Block RAM primitive is natively true dual-port (TDP). Rather than leaving the second BRAM port idle in `simple_ram`, `dp_fully_connected_multi_port_memory` and `dp_omega_multi_port_memory` instantiate `HALF_PORTS = PORTS / 2` shared `simple_tdp_ram` banks of depth `BANK_DEPTH = 2 * FRAGMENT_DEPTH` (`PORTS >= 4`, power of 2; `dp_omega` requires `FIFO_DEPTH > PORTS/2`), and split the `PORTS` external ports into two independent `HALF_PORTS`-port sub-memories (`dp_fully_connected_half` / `dp_omega_half`) connected to Port A and Port B of each bank.

- **Address mapping:** Preserves the exact flat `PORTS * FRAGMENT_DEPTH` address space; `addr[p][HALF_PORTS_ADDR_WIDTH-1:0]` selects one of `PORTS/2` TDP banks, and the upper `ADDR_WIDTH - HALF_PORTS_ADDR_WIDTH` bits index inside `2 * FRAGMENT_DEPTH`.
- **Dual-port BRAM inference (`rtl/simple_tdp_ram.sv`):** Uses two separate `always @(posedge clk)` blocks (one per port) around `ram` wrapped in a narrow `/* verilator lint_off MULTIDRIVEN */` guard. Vivado requires separate port processes to recognize `simple_tdp_ram/ram_reg` as a TDP `RAMB36E1` template (putting both ports in one `always_ff` causes Vivado to synthesize `ram` out of flip-flops and LUT muxes).
- **Structural gains:**
  - `dp_fully_connected`: Halves interconnect FIFOs/arbiters (`N^2/2` vs `N^2` per direction), cutting 8-port LUTs by **44.8%** (`14540 -> 8030`), registers by **39.4%** (`14818 -> 8979`), and improving 250 MHz Vivado WNS from `-0.153 ns` to **`+0.385 ns`**.
  - `dp_omega`: Drops one Omega switch stage (`log2(N)-1` vs `log2(N)`), halves `linked_list_fifo` colors (`N/2`), reduces `PORTS=8` Sequential drain from `28 -> 20` cycles, and doubles `Segregated` / `Congested` throughput (`1/N -> 2/N`).

---

## 6. Shared Primitives

- **`rtl/reorder_queue.sv`:** Circular tag buffer (`DEPTH = REORDER_DEPTH`) using a `(ADDR_DEPTH_WIDTH+1)`-bit wrap bit on `index_tag` (`end_ptr`) and `beg_ptr` compared against a 1-bit `occupancy_array` (stored in distributed RAM `(* ram_style = "distributed" *) logic occupancy_array [0:DEPTH-1]`). Resets `occupancy_array` to `1` via `RESET_STATE` sweep while holding `full = 1`. Supports `USE_DISTRIBUTED_RAM` (default `(DEPTH <= 64) ? 1 : 0`) via `REORDER_USE_DISTRIBUTED_RAM` on all top-level cores.
- **`rtl/simple_ram.sv`:** Synchronous single-port RAM (`always_ff @(posedge clk)` without reset) with optional `OUTPUT_REG` parameter (default `0`; set to `1` via `BANK_OUTPUT_REG` in `omega` for resetless `DOA_REG` BRAM output pipelining).
- **`rtl/simple_tdp_ram.sv`:** Synchronous true dual-port RAM using two independent `always @(posedge clk)` port processes (with narrow `MULTIDRIVEN` lint guard) and optional `OUTPUT_REG` parameter (default `0`; set to `1` via `BANK_OUTPUT_REG` in `dp_omega` for `DOA_REG`/`DOB_REG` pipelining) for Vivado `RAMB36E1` TDP inference and Yosys compatibility.

---

## 7. Measured Baselines (Living Ledger)

### Functional Benchmarks (`make compare`, `WIDTH=64`, `FRAGMENT_DEPTH=512`, `REORDER_DEPTH=64`, `CYCLES=10000`)

| Core | Ports | FIFO | Sequential (% / drain) | Random (% / drain) | Congested (% / drain) | Segregated (% / drain) |
| --- | --- | --- | --- | --- | --- | --- |
| `omega` | 8 | 64 | 100.00% / 29 | 82.77% / 92 | 13.05% / 465 | 13.05% / 459 |
| `dp_omega` | 8 | 64 | 100.00% / 21 | 93.05% / 81 | 25.59% / 253 | 25.58% / 250 |
| `fully_connected` | 8 | 32 | 100.00% / 20 | 96.29% / 68 | 12.80% / 251 | 100.00% / 13 |
| `dp_fully_connected` | 8 | 32 | 100.00% / 16 | 97.63% / 72 | 25.29% / 129 | 100.00% / 13 |
| `omega` | 16 | 64 | 100.00% / 41 | 67.43% / 142 | 6.72% / 789 | 6.73% / 789 |
| `dp_omega` | 16 | 64 | 100.00% / 29 | 82.00% / 105 | 13.05% / 465 | 13.05% / 462 |
| `fully_connected` | 16 | 32 | 100.00% / 28 | 94.65% / 70 | 6.54% / 473 | 100.00% / 13 |
| `dp_fully_connected` | 16 | 32 | 100.00% / 20 | 95.75% / 75 | 12.80% / 251 | 100.00% / 13 |

### Vivado 2026.2 Out-of-Context Synthesis (`xc7a200tfbg676-2`, `PORTS=8`, `WIDTH=64`, `FRAGMENT_DEPTH=512`, `REORDER_DEPTH=64`, 250 MHz / 4.000 ns)

| Core | FIFO / Variant | Slice LUTs (Logic + LUTRAM) | Slice Regs | F7 / F8 Muxes | BRAM Tiles | WNS (ns) | TNS (ns) / Failing |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `omega` | 64 (`BANK_OUTPUT_REG=1`) | 5690 (4740 + 950) | 9489 | 0 / 0 | 20 (16 RAMB36, 8 RAMB18) | **+0.990** | **0.000 / 0** |
| `dp_omega` | 64 (`BANK_OUTPUT_REG=1`) | 4496 (3544 + 952) | 7156 | 0 / 0 | 20 (16 RAMB36, 8 RAMB18) | **+1.011** | **0.000 / 0** |
| `fully_connected` | 32 (`USE_DISTRIBUTED_RAM=1`, `BANK_OUTPUT_REG=1`) | 13219 (6115 + 7104) | 14666 | 1160 / 0 | 8 (8 RAMB36, 0 RAMB18) | **+0.594** | **0.000 / 0** |
| `dp_fully_connected` | 32 (`USE_DISTRIBUTED_RAM=1`, `BANK_OUTPUT_REG=1`) | 7197 (3293 + 3904) | 8690 | 0 / 0 | 8 (8 RAMB36, 0 RAMB18) | **+1.030** | **0.000 / 0** |

---

## 8. Architecture Change Log

- **Vivado 2026.2 toolchain upgrade & baseline re-verification:**
  - Upgraded local synthesis flow to **Vivado v2026.2** (`xc7a200tfbg676-2`, 250 MHz / 4.000 ns OOC) with identical BRAM/LUTRAM inference and timing slack (`0` failing endpoints across all 4-port and 8-port cores; identical WNS/Regs/BRAM).
  - Improved LUTRAM packing reduced 8-port LUTs by `304` on `fully_connected` (`13523 -> 13219`) and `80` on `dp_fully_connected` (`7277 -> 7197`), and 4-port LUTs on `dp_omega` (`1648 -> 1640`), `fully_connected` (`3651 -> 3611`), and `dp_fully_connected` (`2096 -> 2088`).

- **Crossbar & FC bank Fmax pipelining (`rtl/arbiter.sv`, `rtl/cross_bar.sv`, `rtl/fully_connected_multi_port_memory.sv`, `rtl/dp_fully_connected_*.sv`):**
  - **Motivation:** After Omega reached `+0.990 ns` / `+1.011 ns` WNS, `fully_connected` remained at `-0.153 ns` (`~241 MHz`, `105` failing endpoints) and `dp_fully_connected` at `+0.666 ns` (`~300 MHz`) due to the single-cycle `r_empty/rr_mask -> grant_oh -> pop -> std_fifo/CE` loop, combinational `cross_bar.almost_full` OR-reduction, and un-pipelined bank BRAM outputs.
  - **Implementation:** Registered `r_pop_oh` in `arbiter.sv` using `almost_empty` lookahead eligibility (`r_pop_oh[i] ? !almost_empty[i] : !empty[i]`), shared prefix-OR logic for `grant_oh`/`next_rr_mask`, and post-register `pop_idx` decode; added `REGISTER_ALMOST_FULL=1` in `cross_bar.sv`; enabled `BANK_OUTPUT_REG=1` (`DOA_REG`/`DOB_REG`) in `fully_connected` and `dp_fully_connected` with updated skid thresholds (`3` send, `7` recv).
  - **Measured impact (`PORTS=8`, `xc7a200tfbg676-2`, 250 MHz):**
    - `fully_connected`: WNS `-0.153 ns -> +0.594 ns` (~241 -> **~294 MHz**, `0` failing endpoints), LUTs `13828 -> 13523`, Regs `14306 -> 14666`.
    - `dp_fully_connected`: WNS `+0.666 ns -> +1.030 ns` (~300 -> **~337 MHz**, `0` failing endpoints), LUTs `7321 -> 7277`, Regs `8466 -> 8690`.

- **Omega & shared-primitive Fmax pipelining (`rtl/linked_list_fifo.sv`, `rtl/reorder_queue.sv`, `rtl/simple_ram.sv`, `rtl/simple_tdp_ram.sv`, `rtl/omega_multi_port_memory.sv`, `rtl/dp_omega_*.sv`):**
  - **Motivation:** Vivado 2025.1 timing analysis showed `omega` and `dp_omega` stalled at ~191 MHz (`-1.243 ns` / `-1.242 ns` WNS) due to a multi-RAM combinational loop (`state -> r_beg -> linked_ram -> free`) inside `linked_list_fifo`, followed by a 64-FF `occupancy_array` mux tree in `reorder_queue` (`+0.463 ns`) and un-pipelined bank BRAM outputs (`+1.122 ns`).
  - **Implementation:**
    1. Refactored `linked_list_fifo` to separate the free-slot pool into a `free_top` register + distributed `free_ram` stack with direct `r_beg`/`r_end` read addressing, clean push-only writes on data/link RAMs, a dedicated sync-reset/CE `free_count` counter, and `PREFETCH_POP_HEAD=1` (enabled in `omega` and `dp_omega`) registering `r_beg[empty_check_fifo]` one cycle ahead.
    2. Converted `reorder_queue`'s `occupancy_array` from packed flip-flops to distributed RAM (`RAM64X1D`).
    3. Added optional `OUTPUT_REG` to `simple_ram` and `simple_tdp_ram` (enabled via `BANK_OUTPUT_REG=1` in `omega` / `dp_omega`) so Vivado absorbs `DOA_REG`/`DOB_REG` inside bank BRAMs (`PIPE_DEPTH` and `recv_min_control` updated with `BANK_LATENCY`).
  - **Measured impact (`PORTS=8`, `xc7a200tfbg676-2`, 250 MHz):**
    - `omega`: WNS `-1.243 ns -> +0.990 ns` (~191 -> **~332 MHz**, `+74%` Fmax, `0` failing endpoints), LUTs `6436 -> 5690` (`-11.6%`), Regs `9816 -> 9489`, F7 muxes `64 -> 0`.
    - `dp_omega`: WNS `-1.242 ns -> +1.011 ns` (~191 -> **~335 MHz**, `+75%` Fmax, `0` failing endpoints), LUTs `5248 -> 4496` (`-14.3%`), Regs `7484 -> 7156`, F7 muxes `64 -> 0`.
    - `dp_fully_connected` (from `reorder_queue` `occupancy_array` distributed RAM): WNS `+0.385 ns -> +0.666 ns` (~277 -> **~300 MHz**), LUTs `8030 -> 7321` (`-8.8%`), Regs `8979 -> 8466`.

- **True Dual-Port BRAM banking (`rtl/simple_tdp_ram.sv`, `rtl/dp_fully_connected_*.sv`, `rtl/dp_omega_*.sv`):**
  - **Motivation:** Single-port banks left half of each FPGA BRAM's port bandwidth unused; splitting an `N`-port core into `2 × (N/2)` sub-memories sharing `N/2` TDP banks halves crossbar size and Omega switch depth.
  - **Measured impact (`PORTS=8`, `xc7a200tfbg676-2`, 250 MHz):**
    - `dp_fully_connected` vs `fully_connected`: LUTs `14540 -> 8030` (`-44.8%`), Regs `14818 -> 8979` (`-39.4%`), BRAMs unchanged at `8` `RAMB36E1`, WNS `-0.153 ns -> +0.385 ns` (`0` failing endpoints), Congested throughput `12.80% -> 25.30%`.
    - `dp_omega` vs `omega`: LUTs `6436 -> 5248` (`-18.5%`), Regs `9816 -> 7484` (`-23.8%`), Random throughput `82.59% -> 93.31%`, Segregated/Congested throughput `13.05% -> 25.59%`.
    - At `PORTS=16` (Verilator + Yosys): `dp_fully_connected` matches 8-port `fully_connected` throughput (`96.07%` Random, `12.80%` Congested) with `46.7%` fewer Yosys cells (`26883 -> 14341`); `dp_omega` lifts Random throughput from `67.46%` to `81.88%`.

- **Pluggable architecture harness (`archs.mk`, `scripts/compare.py`, `Makefile`, `tb/multi_port_memory_{tb,bench}.sv`, `synth/vivado.tcl`):**
  - Replaced hardcoded 2-way `` `ifdef USE_FULLY_CONNECTED `` toggles with a single-point `archs.mk` registry and `ARCH=<name>` dispatch across `lint`, `test`, `test-matrix`, `bench`, `synth-yosys`, `synth-vivado`, and `compare`.
  - Added `make compare` (`scripts/compare.py`) to run benchmarks and Yosys (and optionally Vivado with `WITH_VIVADO=1`) across registered architectures and emit Markdown summary tables plus `build/compare_summary.csv`.
- **Shallow-buffer distributed RAM (`LUTRAM`) mode (`rtl/std_fifo.sv`, `rtl/reorder_queue.sv`, `rtl/arbiter.sv`, `rtl/cross_bar.sv`, top-levels):**
  - **Motivation:** Vivado 2025.1 inferred BRAM tiles for all `2 * N^2` 32-deep crossbar `std_fifo` lanes and `reorder_queue`s (`208` BRAM tiles at `PORTS=8`).
  - **Implementation:** Added `USE_DISTRIBUTED_RAM` (default `(DEPTH <= 64) ? 1 : 0`), plumbed as `FIFO_USE_DISTRIBUTED_RAM` and `REORDER_USE_DISTRIBUTED_RAM` while preserving identical cycle-level behavior (`std_fifo_tb` and `reorder_queue_tb` verify both modes in lockstep).
  - **Measured impact (`fully_connected`, `PORTS=8`, `xc7a200tfbg676-2`, 250 MHz):** Block RAM tiles dropped from `208` to **`8`** (only the 8 memory banks; **96.2% BRAM reduction**), using `7360` LUTRAMs (`14540` total LUTs) and `14818` registers with unchanged `-0.153 ns` WNS.
- **Work-conserving horizontal round-robin `arbiter` + registered-flag `std_fifo` (`rtl/arbiter.sv`, `rtl/std_fifo.sv`):**
  - **Motivation:** Original `arbiter.sv` burned 1 cycle per empty lane; replacing it with a combinational masked/unmasked round-robin encoder initially degraded Vivado `PORTS=8` WNS from `-0.291 ns` to `-1.609 ns` due to combinational `empty`/`almost_full` comparators in `std_fifo`. Registering `std_fifo` flags recovered and improved timing beyond baseline.
  - **Measured impact vs. baseline (`fully_connected`, `FC_FIFO_DEPTH=32`, `REORDER_DEPTH=64`):**
    - Random throughput: `95.78% -> 97.15%` (`PORTS=4`), `93.59% -> 96.40%` (`PORTS=8`), `87.59% -> 94.86%` (`PORTS=16`).
    - Segregated drain latency: `15 -> 10` (`PORTS=4`), `21 -> 10` (`PORTS=8`), `40 -> 10` (`PORTS=16`).
    - Vivado OOC (`PORTS=8`): WNS `-0.291 ns -> -0.153 ns` (failing endpoints `384 -> 63`), BRAMs unchanged at `208`, LUTs `6398 -> 7054`, Regs `4178 -> 5026`.
