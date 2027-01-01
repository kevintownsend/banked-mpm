# Banked Multi-Port Memory (`banked-mpm`)

[![CI](../../actions/workflows/ci.yml/badge.svg)](../../actions/workflows/ci.yml)
[![License](https://img.shields.io/badge/License-Apache%202.0-blue.svg)](LICENSE)

A living, self-contained SystemVerilog (IEEE 1800) collection of banked, unsegmented multi-port memory architectures for FPGA-based systems—paired with an open-source verification, benchmarking, and synthesis harness.

> **Relationship to the 2015 paper:** This repository is independent from the archival paper repo ([`A-Scalable-Unsegmented-Multi-port-Memory-for-FPGA-based-Systems`](https://github.com/kevintownsend/A-Scalable-Unsegmented-Multi-port-Memory-for-FPGA-based-Systems)). While it starts from the two baseline architectures introduced in the 2015 IJRC paper (*"A Scalable Unsegmented Multi-port Memory for FPGA-based Systems"*), `banked-mpm` is no longer tied to reproducing the paper's exact implementation. It is maintained as an evolving codebase meant to improve on the original designs and provide a verified jumping-off point for engineers—and AI-assisted RTL workflows—building custom banked multi-port memories. Day-to-day microarchitecture, pipeline, and benchmark notes live in [docs/ARCHITECTURE.md](./docs/ARCHITECTURE.md), alongside an evolving LaTeX draft in `docs/paper_draft/`.

> **Banking is one of several methods.** The [guide to multi-port memories](https://krtownsend.com/multi-port-memories/) compares it with multi-pumping, live value tables, and XOR. The guide's repository, [`multi-port-memories`](https://github.com/kevintownsend/multi-port-memories), has one tested design for each method. Its banked memory comes from `dp_fully_connected` in this repository.

---

## Why This Repo

Designing a banked multi-port memory from scratch is easy to get subtly wrong (pipeline alignment, `almost_full` skid margins, per-port ordering, BRAM inference, and congestion behavior). This repository provides:

- **Verified baseline architectures** with an identical top-level SystemVerilog interface (`omega_multi_port_memory` and `fully_connected_multi_port_memory`).
- **Modular, vendor-agnostic primitives** (`linked_list_fifo`, `omega_network_ff`, `basic_switch_ff`, `cross_bar`, `arbiter`, `reorder_queue`, `std_fifo`, `simple_ram`) that can be improved, swapped, or composed into new topologies.
- **Fast closed-loop feedback** using Verilator linting/simulation, unit tests, a golden-model scoreboard, multi-pattern throughput/latency benchmarks, and Yosys/Vivado synthesis—making it straightforward to iterate manually or with AI coding tools while keeping correctness and performance measurable.

---

## Baseline Architectures

All four registered cores share an identical top-level SystemVerilog interface with 2D packed port arrays, expose a flat unsegmented address space via low-bit bank interleaving, buffer requests to resolve bank contention, and reorder read responses per port so reads return strictly in issue order.

| Property | `omega` | `dp_omega` | `fully_connected` | `dp_fully_connected` |
| --- | --- | --- | --- | --- |
| **Memory Banks** | `N` single-port RAMs | `N/2` true dual-port RAMs (`2x` depth) | `N` single-port RAMs | `N/2` true dual-port RAMs (`2x` depth) |
| **Buffering** | `N` `linked_list_fifo` (`N` colors) | `N` `linked_list_fifo` (`N/2` colors) | `2 × N^2` `std_fifo` lanes | `2 × (N/2)^2` `std_fifo` lanes (`N^2/2`) |
| **Routing Network** | `log2(N)`-stage Omega networks | Two `(N/2)`-port `log2(N)-1`-stage Omega networks | `N`-port crossbars (work-conserving RR) | Two `(N/2)`-port crossbars (work-conserving RR) |
| **Segregated Throughput** | `~1/N` | `~2/N` | `~100%` | `~100%` |
| **8-Port Vivado LUTs / BRAM / WNS** | `5690` / `20` / `+0.990 ns` | `4496` / `20` / `+1.011 ns` | `13219` / `8` / `+0.594 ns` | `7197` / `8` / `+1.030 ns` |
| **Recommended Use** | Very high port counts (`>= 32`) | Highest Fmax & lowest LUTs (`>= 16` ports) | `N = 2` (DP requires `>= 4`) | Best all-around `< 16` ports (fastest Fmax & highest throughput) |

---

## Quickstart

### Prerequisites

- **Simulation & Linting**: [Verilator](https://www.veripool.org/verilator/) (`>= 5.0`)
- **Open-source elaboration/synthesis check**: [Yosys](https://yosyshq.net/yosys/)
- **FPGA synthesis (optional)**: Xilinx Vivado (tested with Vivado 2026.2)

### Common Commands

```bash
# List registered architectures
make list-archs

# Lint all RTL modules with Verilator (-Wall), or target a single architecture (ARCH=<name>)
make lint

# Run unit testbenches for all building blocks
make unit

# Run self-checking functional tests for all registered architectures (or ARCH=<name>)
make test
make test ARCH=omega

# Sweep port counts, data widths (including WIDTH=8), and buffer depths
make test-matrix

# Run the 4 evaluation workloads (sequential, random, congested, segregated)
make bench PORTS=4 REORDER_DEPTH=64 FIFO_DEPTH=64

# Run side-by-side benchmark + Yosys synthesis comparison (add WITH_VIVADO=1 to include Vivado)
make compare PORTS=8

# Verify elaboration and synthesis with Yosys
make synth-yosys

# Out-of-context Xilinx Vivado synthesis (defaults to xc7a200tfbg676-2; pass PART=xc7v2000tflg1925-2 for Virtex-7)
make synth-vivado ARCH=omega PORTS=8
make synth-vivado ARCH=fully_connected PORTS=8

# Build the living draft paper PDF in docs/paper_draft/ (requires pdflatex + bibtex)
make paper
```

---

## Repository Layout

```text
.
├── rtl/                                      # Self-contained synthesizable SystemVerilog cores & primitives
│   ├── omega_multi_port_memory.sv            # Omega-network multi-port memory top-level
│   ├── dp_omega_multi_port_memory.sv         # Dual-port-banked Omega multi-port memory top-level
│   ├── dp_omega_half.sv                      # (PORTS/2)-port Omega sub-memory for dp_omega
│   ├── fully_connected_multi_port_memory.sv  # Crossbar-based multi-port memory top-level
│   ├── dp_fully_connected_multi_port_memory.sv # Dual-port-banked Crossbar multi-port memory top-level
│   ├── dp_fully_connected_half.sv            # (PORTS/2)-port Crossbar sub-memory for dp_fully_connected
│   ├── linked_list_fifo.sv                   # Shared-RAM multi-color FIFO (with synchronous reset FSM)
│   ├── omega_network_ff.sv                   # Pipelined Omega multistage interconnect network
│   ├── basic_switch_ff.sv                    # 2-cycle pipelined 2x2 Banyan switch
│   ├── cross_bar.sv                          # N-to-N crossbar built from N arbiters
│   ├── arbiter.sv                            # N-to-1 work-conserving round-robin arbiter with per-lane std_fifo
│   ├── std_fifo.sv                           # Synchronous circular FIFO
│   ├── reorder_queue.sv                      # Per-port read-response reordering buffer
│   ├── simple_ram.sv                         # Synchronous single-port block RAM model
│   └── simple_tdp_ram.sv                     # Synchronous true dual-port block RAM model
├── tb/
│   ├── multi_port_memory_tb.sv               # Self-checking functional test suite (both cores)
│   ├── multi_port_memory_bench.sv            # Benchmark suite (throughput & drain latency)
│   ├── multi_port_memory_gold.sv             # Reference behavioral multi-port memory model
│   └── unit/                                 # Unit tests for every RTL submodule
├── scripts/
│   └── compare.py                            # Side-by-side benchmark & Yosys/Vivado comparison table generator
├── synth/
│   ├── vivado.tcl                            # Parameterized out-of-context Vivado synthesis
│   ├── constraints.xdc                       # 250 MHz (4.0 ns) clock constraint
│   └── yosys.ys                              # Yosys elaboration & assertion check
├── docs/                                     # Living architecture notes, diagrams, and draft paper
│   ├── ARCHITECTURE.md                       # Living microarchitecture, pipeline, and benchmark notes
│   └── paper_draft/                          # Living LaTeX technical report, TikZ figures, and compiled PDF (rebuilt via make paper)
├── .github/workflows/ci.yml                  # Automated lint, unit, matrix, and Yosys CI
├── archs.mk                                  # Declarative architecture registry (ARCHS, TOP, SRCS, defaults)
└── Makefile
```

---

## Architecture Overview

### Address Interleaving

Both memories expose a single flat address space of `DEPTH = FRAGMENT_DEPTH * PORTS` words. The lowest `$clog2(PORTS)` address bits select the destination memory bank (`0 .. PORTS-1`), and the upper bits index inside that bank (`0 .. FRAGMENT_DEPTH-1`). This interleaving distributes sequential accesses evenly across banks to avoid single-bank hotspots.

![Interleaving Addressing](./docs/interleaving_addressing.png)

### Omega Multi-port Memory (`omega_multi_port_memory`)

Incoming requests are buffered per port inside a `linked_list_fifo` indexed by destination bank (`color`). Every clock cycle, a synchronized counter advances the `omega_network_ff` switch configuration (`i ^ counter`), draining one matching bank color from each port without output conflicts. Read responses return through a mirror `omega_network_ff` using a delayed copy of the same control bits and are reordered per port by `reorder_queue`.

![Omega Multi-port Memory](./docs/omega_memory.png)

<details>
<summary>Building block details: Omega Network, Linked List FIFO, and Reorder Queue</summary>

#### Omega Network (`omega_network_ff` + `basic_switch_ff`)

Columns of 2-cycle pipelined Banyan switches route all `N` ports simultaneously with `log2(N)` stages. Flipping a column ON/OFF XORs the corresponding address bit, making the forward and return routes symmetric.

![Omega Network](./docs/omega_network.png)

#### Linked List FIFO (`linked_list_fifo`)

Maintains `PORTS` logical FIFOs ("colors") inside a single shared RAM block alongside a free-list pointer RAM. Each color reserves one empty tail slot, so usable capacity is `FIFO_DEPTH - PORTS` items (requiring `FIFO_DEPTH > PORTS`).

New to this idea? [This page](https://krtownsend.com/linked_list_fifo/) steps through a [simpler version](https://github.com/kevintownsend/linked_list_fifo), which keeps its free slots in a linked list instead of a stack.

| Initial | Cycle 1 (push) | Cycle 2 (pop) | Cycle 3 (push + pop) |
| :---: | :---: | :---: | :---: |
| ![Initial](./docs/linked_list_fifo_1.png) | ![Cycle 1](./docs/linked_list_fifo_2.png) | ![Cycle 2](./docs/linked_list_fifo_3.png) | ![Cycle 3](./docs/linked_list_fifo_4.png) |

#### Reorder Queue (`reorder_queue`)

Because requests routed to different banks experience different queuing delays, read responses can return out of order. Each read is tagged with a sequential `index_tag` upon issue; `reorder_queue` stores returning data at its tag slot, tracks arrival in a 1-bit occupancy array, and releases responses strictly in issue order.

![Reorder Queue](./docs/reorder_queue.png)

</details>

### Fully-connected Multi-port Memory (`fully_connected_multi_port_memory`)

Requests enter `send_cross_bar`, which contains `PORTS` independent `PORTS`-to-1 round-robin `arbiter`s (one per memory bank), each buffering incoming lanes in `std_fifo`s. Read responses return through `recv_cross_bar` to the originating port's `reorder_queue`.

![Fully-connected Multi-port Memory](./docs/fully_connected_memory.png)

<details>
<summary>Crossbar interconnect structure</summary>

![Fully-connected Interconnect](./docs/crossbar.png)

</details>

---

## Interface & Integration Guide

Both `omega_multi_port_memory` and `fully_connected_multi_port_memory` share the same core parameters (except `FIFO_DEPTH` default and `FIFO_USE_DISTRIBUTED_RAM` on `fully_connected`) and SystemVerilog port interface. New architectures added to this repository should target this same contract (or wrap it) so they plug cleanly into the shared testbench and benchmark suite.

### Parameters

| Parameter | Default (`omega` / `fc`) | Constraints & Description |
| --- | --- | --- |
| `PORTS` | `8` | Number of memory ports/banks. **Must be a power of 2 (`>= 2`)**. |
| `WIDTH` | `64` | Data word width in bits (`>= 1`). |
| `FRAGMENT_DEPTH` | `512` | Words per single-port RAM bank. **Must be a power of 2 (`>= 2`)**. Total depth is `PORTS * FRAGMENT_DEPTH`. |
| `REORDER_DEPTH` | `32` | Maximum in-flight read requests per port. **Must be a power of 2 (`>= 4`)**. |
| `FIFO_DEPTH` | `REORDER_DEPTH` / `32` | Buffer depth per port/lane. **Must be a power of 2**. For `omega_multi_port_memory`, **must satisfy `FIFO_DEPTH > PORTS`** (e.g., `>= 2 * PORTS`). For `fully_connected_multi_port_memory`, must be `>= 8`. |
| `FIFO_USE_DISTRIBUTED_RAM` | — / `(FIFO_DEPTH <= 64)` | (`fully_connected_multi_port_memory` only) Set to `1` to infer distributed RAM (`LUTRAM`) for crossbar `std_fifo` lanes instead of Block RAM, or `0` to leave inference automatic. |
| `REORDER_USE_DISTRIBUTED_RAM` | `(REORDER_DEPTH <= 64)` | Set to `1` to infer distributed RAM (`LUTRAM`) for `reorder_queue` storage, or `0` for automatic/BRAM inference. |

Derived local parameters:
- `DEPTH = FRAGMENT_DEPTH * PORTS`
- `ADDR_WIDTH = $clog2(DEPTH)`

### Ports (2D Packed Arrays)

Multi-port data and address buses use SystemVerilog 2D packed arrays so port `p` (`0 <= p < PORTS`) is indexed directly as `d[p]`, `q[p]`, and `addr[p]`.

| Port | Direction | Type | Description |
| --- | --- | --- | --- |
| `clk` | `input` | `logic` | Rising-edge system clock. |
| `rst` | `input` | `logic` | Active-high synchronous reset. Hold high for at least 2 clock cycles; `full` stays asserted while internal RAMs initialize. |
| `rd_en` | `input` | `logic [PORTS-1:0]` | Read request enable for port `p` (`rd_en[p]`). Must not be asserted when `full[p]` is high, or simultaneously with `wr_en[p]`. |
| `wr_en` | `input` | `logic [PORTS-1:0]` | Write request enable for port `p` (`wr_en[p]`). Must not be asserted when `full[p]` is high, or simultaneously with `rd_en[p]`. |
| `addr` | `input` | `logic [PORTS-1:0][ADDR_WIDTH-1:0]` | Address for port `p` (`addr[p]`). |
| `d` | `input` | `logic [PORTS-1:0][WIDTH-1:0]` | Write data for port `p` (`d[p]`). |
| `full` | `output` | `logic [PORTS-1:0]` | Backpressure indicator (`full[p]`). Asserted during reset initialization and whenever port `p` cannot accept a new request. |
| `stall` | `input` | `logic [PORTS-1:0]` | Downstream output backpressure (`stall[p]`). Asserting `stall[p]` pauses popping read responses from port `p`'s reorder queue. |
| `valid` | `output` | `logic [PORTS-1:0]` | Read response valid pulse (`valid[p]`), qualifying `q[p]`. |
| `q` | `output` | `logic [PORTS-1:0][WIDTH-1:0]` | Read response data for port `p` (`q[p]`). |

### Handshake & Semantics

- **Reset initialization**: After `rst` is deasserted, `reorder_queue` (and `linked_list_fifo` in the Omega core) sweep their internal pointer/occupancy RAMs (`~2 * max(REORDER_DEPTH, FIFO_DEPTH)` cycles). Wait until `full == '0` before issuing requests.
- **Per-port ordering**: Read responses on any single port `p` are guaranteed to return in strict issue order. Read-after-write (RAW) from the *same* port to the *same* address is preserved because requests to the same bank traverse the same FIFO/arbiter lane in order.
- **No cross-port memory coherence**: Because buffering and routing introduce variable multi-cycle latency across different ports/banks, simultaneous or back-to-back writes and reads across *different* ports to the same address are **not** ordered against each other. Applications requiring cross-port synchronization should drain/fence or partition addresses externally.

### Instantiation Example

```systemverilog
localparam int PORTS          = 8;
localparam int WIDTH          = 64;
localparam int FRAGMENT_DEPTH = 512;
localparam int REORDER_DEPTH  = 64;
localparam int FIFO_DEPTH     = 64;
localparam int ADDR_WIDTH     = $clog2(PORTS * FRAGMENT_DEPTH);

logic                             rst, clk;
logic [PORTS-1:0]                 rd_en, wr_en, stall, valid, full;
logic [PORTS-1:0][WIDTH-1:0]      d, q;
logic [PORTS-1:0][ADDR_WIDTH-1:0] addr;

omega_multi_port_memory #(
    .PORTS          (PORTS),
    .WIDTH          (WIDTH),
    .FRAGMENT_DEPTH (FRAGMENT_DEPTH),
    .REORDER_DEPTH  (REORDER_DEPTH),
    .FIFO_DEPTH     (FIFO_DEPTH)
) u_shared_mem (
    .rst   (rst),
    .clk   (clk),
    .rd_en (rd_en),
    .wr_en (wr_en),
    .d     (d),
    .q     (q),
    .addr  (addr),
    .stall (stall),
    .valid (valid),
    .full  (full)
);
```

---

## Roadmap & Exploration Ideas

Because this repo is meant to evolve beyond the original paper—and serve as a starting point for custom and AI-assisted designs—the following areas are natural next steps for contributions and experimentation:

- **Harness & AI-assisted workflow**: SVA protocol assertions and formal checks (`sby`) on core primitives and top-level port contracts.
- **Baseline microarchitecture upgrades**: Decoupling `PORTS` from `BANKS` (over-banking and non-power-of-2 port counts), and configurable bank-address hashing to avoid power-of-2 stride hotspots.
- **Integration & usability**: Byte write-enables (`wstrb`), optional out-of-order response mode (bypassing `reorder_queue` when callers track their own tags), and thin standard-interface wrappers (`valid`/`ready` and AXI4).
- **New topologies & capabilities**: Demand-driven/adaptive multistage routing (Omega/Clos/Benes) to overcome the `1/N` segregated-access limit, timestamp/age-ordered cross-port coherence, and in-bank read-modify-write atomics.

---

## Historical Baseline Benchmarks

The original 2015 paper evaluated both baseline memories across four read-access patterns (`sequential`, `random`, `congested`, `segregated`) on a Xilinx Virtex-7 V2000T (`WIDTH = 64`, `FRAGMENT_DEPTH = 512`). You can reproduce these workloads in simulation with `make bench`:

```bash
make bench PORTS=8 REORDER_DEPTH=64 FIFO_DEPTH=64
```

![Resource Utilization Scaling](./docs/port_resources.png)
![Random Access Throughput Scaling](./docs/port_throughput.png)

---

## Citation

This project builds on the architectures originally published in:

```bibtex
@article{Townsend_A_Scalable_Unsegmented_Multi-port_Memory_for_FPGA-based_Systems,
  author = {Townsend, Kevin R. and Attia, Osama G. and Jones, Phillip H. and Zambreno, Joseph},
  journal = {International Journal of Reconfigurable Computing},
  title = {{A Scalable Unsegmented Multi-port Memory for FPGA-based Systems}},
  year = {2015}
}
```
