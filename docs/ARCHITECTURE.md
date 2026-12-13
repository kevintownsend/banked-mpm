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
   - `std_fifo` + `arbiter` pipeline is 2 cycles from `pop` to `valid`/`q` (`fifo_q` read -> `q` register + `r_valid` -> `r_valid2`).
3. **Bank RAM & metadata align (`scratch_memory_fragment` + `recv_memory_*`, 1+1 cycles):**
   - `simple_ram` produces read data on the next clock; `recv_memory_valid` and `recv_memory_meta` (`{tag, src_port}`) register in parallel to stay aligned with `recv_memory_data`.
4. **Response crossbar (`recv_cross_bar`, `cross_bar` + `arbiter`):** Routes `{data, tag, src_port}` back to `src_port` (2 cycles `pop -> valid/q`).
5. **Reorder queue (`reorder_queue`):** Writes response into `ram[tag]` and updates `occupancy_array`; pops in `beg_ptr` order whenever `beg_ptr[ADDR_DEPTH_WIDTH] == occupancy_array_q` and `!stall[p]`.

Observed uncontended `Segregated` drain latency in `multi_port_memory_bench` (`PORTS=4, 8, 16`) is **10 cycles**.

### Work-Conserving Horizontal Round-Robin Arbiter (`rtl/arbiter.sv`)

- **Mechanism:** Uses a one-hot priority mask `rr_mask` over `req = ~empty`. `masked_grant_oh = masked_req & (~masked_req + 1)` grants the lowest-index non-empty lane at or above the pointer, falling back to `unmasked_grant_oh = req & (~req + 1)` on wrap-around.
- **Properties:**
  - **Work-conserving (skip-empty):** Zero dead cycles scanning empty lanes.
  - **Horizontal round-robin:** Advances `rr_mask` (`~(grant_oh | (grant_oh - 1))`) on every un-stalled pop (`!stall && |req`), preventing any continuously active lane from starving others.
- **Timing note:** Keep `stall` gating only `pop` (`assign pop = stall ? '0 : grant_oh;`) and the `rr_mask` update enable, rather than folding `stall` ahead of `grant_oh`. That keeps `recv_cross_bar_almost_full -> send_cross_bar` as shallow as possible.

### Registered-Flag & Configurable-RAM `std_fifo` (`rtl/std_fifo.sv`)

- `r_count`, `r_empty`, `r_full`, `r_almost_empty`, and `r_almost_full` are maintained in flip-flops on `push ^ pop` transitions (and `r_beg`/`r_end` are narrowed to `[DEPTH_ADDR_WIDTH-1:0]`).
- **Why registered flags:** Computing `empty = (r_end == r_beg)` and `almost_full = (count > AF_THRESH)` combinationally added 2 LUT6 levels ahead of the work-conserving priority encoder and crossbar stall path, degrading Vivado `PORTS=8` WNS to `-1.609 ns`. Registering the flags preserves exact cycle-by-cycle behavior and BRAM inference while cutting Vivado `PORTS=8` WNS to `-0.153 ns`.
- **Distributed RAM vs. BRAM (`USE_DISTRIBUTED_RAM`, default `(DEPTH <= 64) ? 1 : 0`):** Shallow crossbar lane FIFOs (`DEPTH <= 64`) default to `(* ram_style = "distributed" *)` with asynchronous read (`ram_rdata = ram[r_end]`) captured into the registered `q` output, keeping exact 1-cycle read latency while avoiding Block RAM consumption on `2 * N^2` shallow lanes. Setting `FIFO_USE_DISTRIBUTED_RAM=0` reverts to synchronous BRAM-inferable storage.

### Backpressure Skid Margins

- `send_cross_bar` (`ALMOST_FULL_THRESHOLD = 2`): External `full = reorder_full | send_cross_bar_almost_full` provides skid headroom for the 1-cycle `send_reorder_*` input register.
- `recv_cross_bar` (`ALMOST_FULL_THRESHOLD = 4`): Drives `send_cross_bar.stall` to absorb packets already inside `send_cross_bar`'s 2-cycle pipeline, `simple_ram`, and `recv_memory_*` without overflowing `recv_cross_bar`.

### Known Bottlenecks & Next Levers

- **`O(N^2)` LUT/FF scaling:** With `FIFO_USE_DISTRIBUTED_RAM=1` and `REORDER_USE_DISTRIBUTED_RAM=1` (defaults for `DEPTH <= 64`), 8-port Vivado synthesis drops from `208` BRAM tiles to **`8` BRAM tiles** (the 8 actual memory banks) at the cost of `7360` LUTRAMs (`LUT as Memory`) and `14818` registers (`q` output registers moved out of BRAM primitives).
  - Next levers: True dual-port BRAM banking (`2 x N/2` sub-networks sharing dual-port banks) to halve `N^2` crossbar lanes, and decoupling `PORTS` from `BANKS`.

---

## 4. Omega Multi-Port Memory (`rtl/omega_multi_port_memory.sv`)

### Pipeline & `counter_pipeline` Alignment

Requests and responses share a deterministic lockstep schedule driven by `rr_counter` (`i ^ rr_counter_fat[i]`):

- `COUNTER_LL_STAGES = 1`, `SEND_MIN_STAGES = 2`, `PORTS_ADDR_WIDTH = $clog2(PORTS)`
- `PIPE_DEPTH = COUNTER_LL_STAGES + SEND_MIN_STAGES + 2 + 2 * PORTS_ADDR_WIDTH + 2 * (PORTS_ADDR_WIDTH - 1)`
- Each `omega_network_ff` has `PORTS_ADDR_WIDTH` stages of `basic_switch_ff`, and each `basic_switch_ff` adds **2 cycles** of latency (`*_in_r` -> `*_out`).
- `request_min_control` taps `counter_pipeline` at `COUNTER_LL_STAGES + SEND_MIN_STAGES + 1 + 2*i`.
- `recv_min_control` taps `counter_pipeline` at `COUNTER_LL_STAGES + SEND_MIN_STAGES + 2 + 2*PORTS_ADDR_WIDTH + 2*i`.
- Any change to `linked_list_fifo`, `send_buffer_stage_data_r`, `basic_switch_ff`, or `simple_ram` latency requires recomputing these offsets.

### `linked_list_fifo` (`rtl/linked_list_fifo.sv`)

- Stores `FIFOS = PORTS` logical queues ("colors") in one shared data RAM + linked-pointer RAM + free-list pointer RAM.
- Reserves one empty tail slot per color, so usable capacity is `FIFO_DEPTH - PORTS` (`FIFO_DEPTH > PORTS` enforced at elaboration).
- Synchronous reset FSM (`RST_PTRS -> RST_LINKS -> STEADY`) clears head/tail/empty structures before deasserting `full`.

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

- **`rtl/reorder_queue.sv`:** Circular tag buffer (`DEPTH = REORDER_DEPTH`) using a `(ADDR_DEPTH_WIDTH+1)`-bit wrap bit on `index_tag` (`end_ptr`) and `beg_ptr` compared against a 1-bit `occupancy_array`. Resets `occupancy_array` to `1` via `RESET_STATE` sweep while holding `full = 1`. Supports `USE_DISTRIBUTED_RAM` (default `(DEPTH <= 64) ? 1 : 0`) via `REORDER_USE_DISTRIBUTED_RAM` on all top-level cores.
- **`rtl/simple_ram.sv`:** Synchronous single-port RAM (`always_ff @(posedge clk)` without reset) for clean BRAM inference across Vivado and Yosys.
- **`rtl/simple_tdp_ram.sv`:** Synchronous true dual-port RAM using two independent `always @(posedge clk)` port processes (with narrow `MULTIDRIVEN` lint guard) for Vivado `RAMB36E1` TDP inference and Yosys compatibility.

---

## 7. Measured Baselines (Living Ledger)

### Functional Benchmarks (`make compare`, `WIDTH=64`, `FRAGMENT_DEPTH=512`, `REORDER_DEPTH=64`, `CYCLES=10000`)

| Core | Ports | FIFO | Sequential (% / drain) | Random (% / drain) | Congested (% / drain) | Segregated (% / drain) |
| --- | --- | --- | --- | --- | --- | --- |
| `omega` | 8 | 64 | 100.00% / 28 | 82.59% / 91 | 13.05% / 464 | 13.05% / 461 |
| `dp_omega` | 8 | 64 | 100.00% / 20 | 93.31% / 82 | 25.59% / 252 | 25.59% / 250 |
| `fully_connected` | 8 | 32 | 100.00% / 17 | 96.40% / 65 | 12.80% / 250 | 100.00% / 10 |
| `dp_fully_connected` | 8 | 32 | 100.00% / 13 | 97.47% / 69 | 25.30% / 129 | 100.00% / 10 |
| `omega` | 16 | 64 | 100.00% / 40 | 67.46% / 155 | 6.72% / 788 | 6.72% / 777 |
| `dp_omega` | 16 | 64 | 100.00% / 28 | 81.88% / 92 | 13.05% / 464 | 13.05% / 460 |
| `fully_connected` | 16 | 32 | 100.00% / 25 | 94.86% / 83 | 6.55% / 488 | 100.00% / 10 |
| `dp_fully_connected` | 16 | 32 | 100.00% / 17 | 96.07% / 65 | 12.80% / 250 | 100.00% / 10 |

### Vivado Out-of-Context Synthesis (`xc7a200tfbg676-2`, `PORTS=8`, `WIDTH=64`, `FRAGMENT_DEPTH=512`, `REORDER_DEPTH=64`, 250 MHz / 4.000 ns)

| Core | FIFO / Variant | Slice LUTs (Logic + LUTRAM) | Slice Regs | F7 / F8 Muxes | BRAM Tiles | WNS (ns) | TNS (ns) / Failing |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `omega` | 64 (default) | 6436 (5470 + 966) | 9816 | 64 / 0 | 20 (16 RAMB36, 8 RAMB18) | -1.243 | -277.629 / 736 |
| `dp_omega` | 64 (default) | 5248 (4280 + 968) | 7484 | 64 / 0 | 20 (16 RAMB36, 8 RAMB18) | -1.242 | -276.900 / 712 |
| `fully_connected` | 32 (`USE_DISTRIBUTED_RAM=0`) | 7054 (7054 + 0) | 5026 | 1224 / 32 | 208 (144 RAMB36, 128 RAMB18) | -0.153 | -8.647 / 63 |
| `fully_connected` | 32 (`USE_DISTRIBUTED_RAM=1`) | 14540 (7180 + 7360) | 14818 | 1224 / 32 | 8 (8 RAMB36, 0 RAMB18) | -0.153 | -10.609 / 105 |
| `dp_fully_connected` | 32 (`USE_DISTRIBUTED_RAM=1`) | 8030 (4062 + 3968) | 8979 | 64 / 32 | 8 (8 RAMB36, 0 RAMB18) | **+0.385** | **0.000 / 0** |

---

## 8. Architecture Change Log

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
