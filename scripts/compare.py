#!/usr/bin/env python3
"""Run and tabulate benchmark and synthesis metrics across registered architectures."""

import argparse
import csv
import json
import os
import re
import subprocess
import sys


def run_cmd(cmd: list[str]) -> None:
    """Run a subprocess command, surfacing output on failure."""
    res = subprocess.run(cmd, text=True, capture_output=True)
    if res.returncode != 0:
        if res.stdout:
            print(res.stdout, file=sys.stderr)
        if res.stderr:
            print(res.stderr, file=sys.stderr)
        raise RuntimeError(f"Command failed ({res.returncode}): {' '.join(cmd)}")


def parse_vivado_reports(top: str) -> dict[str, str]:
    """Extract utilization and timing metrics from Vivado OOC reports."""
    rpt_dir = os.path.join("build", f"vivado_{top}")
    util_path = os.path.join(rpt_dir, "utilization.rpt")
    timing_path = os.path.join(rpt_dir, "timing_summary.rpt")
    metrics = {
        "vivado_luts": "-",
        "vivado_lut_logic": "-",
        "vivado_lut_mem": "-",
        "vivado_regs": "-",
        "vivado_bram": "-",
        "vivado_wns_ns": "-",
    }

    if os.path.exists(util_path):
        with open(util_path, encoding="utf-8") as fh:
            util_text = fh.read()
        patterns = {
            "vivado_luts": r"\|\s*Slice LUTs\*?\s*\|\s*(\d+)\s*\|",
            "vivado_lut_logic": r"\|\s*LUT as Logic\s*\|\s*(\d+)\s*\|",
            "vivado_lut_mem": r"\|\s*LUT as Memory\s*\|\s*(\d+)\s*\|",
            "vivado_regs": r"\|\s*Slice Registers\s*\|\s*(\d+)\s*\|",
            "vivado_bram": r"\|\s*Block RAM Tile\s*\|\s*(\d+)\s*\|",
        }
        for key, pat in patterns.items():
            m = re.search(pat, util_text)
            if m:
                metrics[key] = m.group(1)

    if os.path.exists(timing_path):
        with open(timing_path, encoding="utf-8") as fh:
            timing_text = fh.read()
        m = re.search(
            r"WNS\(ns\).*?\n\s*-+\s+-+.*?\n\s*([-+]?\d+(?:\.\d+)?)",
            timing_text,
            re.DOTALL,
        )
        if m:
            metrics["vivado_wns_ns"] = m.group(1)

    return metrics


def resolve_arch_top(arch: str) -> str:
    """Read TOP module name from `make list-archs` for an architecture."""
    res = subprocess.run(
        ["make", "--no-print-directory", "list-archs"],
        text=True,
        capture_output=True,
        check=True,
    )
    for line in res.stdout.splitlines():
        m = re.match(r"^\s*([A-Za-z0-9_]+):\s+TOP=([A-Za-z0-9_]+)", line)
        if m and m.group(1) == arch:
            return m.group(2)
    raise RuntimeError(f"Architecture '{arch}' not found in make list-archs")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--archs", required=True, help="Space-separated architecture names")
    parser.add_argument("--ports", type=int, default=8)
    parser.add_argument("--width", type=int, default=64)
    parser.add_argument("--fragment-depth", type=int, default=512)
    parser.add_argument("--reorder-depth", type=int, default=64)
    parser.add_argument("--fifo-depth", type=int, default=64)
    parser.add_argument("--fc-fifo-depth", type=int, default=32)
    parser.add_argument("--cycles", type=int, default=10000)
    parser.add_argument("--no-yosys", action="store_true")
    parser.add_argument("--with-vivado", action="store_true")
    parser.add_argument("--part", default="xc7a200tfbg676-2")
    parser.add_argument("--out-csv", default=os.path.join("build", "compare_summary.csv"))
    args = parser.parse_args()

    archs = [a for a in args.archs.split() if a]
    if not archs:
        print("ERROR: no architectures specified", file=sys.stderr)
        return 1

    os.makedirs("build", exist_ok=True)
    rows: list[dict[str, str]] = []

    for arch in archs:
        print(f"==> Comparing arch={arch} (PORTS={args.ports}, WIDTH={args.width}) ...", flush=True)
        bench_csv = os.path.join("build", f"compare_{arch}.csv")
        common_make_vars = [
            f"ARCH={arch}",
            f"PORTS={args.ports}",
            f"WIDTH={args.width}",
            f"FRAGMENT_DEPTH={args.fragment_depth}",
            f"REORDER_DEPTH={args.reorder_depth}",
            f"FIFO_DEPTH={args.fifo_depth}",
            f"FC_FIFO_DEPTH={args.fc_fifo_depth}",
        ]
        run_cmd(
            ["make", "--no-print-directory", "bench", *common_make_vars, f"BENCH_CYCLES={args.cycles}", f"OUT_CSV={bench_csv}"]
        )
        with open(bench_csv, newline="", encoding="utf-8") as fh:
            reader = list(csv.DictReader(fh))
        if not reader:
            raise RuntimeError(f"Empty benchmark CSV for {arch}: {bench_csv}")
        row = dict(reader[0])

        row.update(
            {
                "yosys_cells": "-",
                "yosys_wires": "-",
                "yosys_memories": "-",
                "yosys_mem_bits": "-",
                "vivado_luts": "-",
                "vivado_lut_logic": "-",
                "vivado_lut_mem": "-",
                "vivado_regs": "-",
                "vivado_bram": "-",
                "vivado_wns_ns": "-",
            }
        )

        if not args.no_yosys:
            yosys_json = os.path.join("build", f"compare_yosys_{arch}.json")
            run_cmd(
                ["make", "--no-print-directory", "synth-yosys", *common_make_vars, f"YOSYS_JSON={yosys_json}"]
            )
            with open(yosys_json, encoding="utf-8") as fh:
                ystat = json.load(fh).get("design", {})
            row["yosys_cells"] = str(ystat.get("num_cells", "-"))
            row["yosys_wires"] = str(ystat.get("num_wires", "-"))
            row["yosys_memories"] = str(ystat.get("num_memories", "-"))
            row["yosys_mem_bits"] = str(ystat.get("num_memory_bits", "-"))

        if args.with_vivado:
            top = resolve_arch_top(arch)
            run_cmd(["make", "--no-print-directory", "synth-vivado", *common_make_vars, f"PART={args.part}"])
            row.update(parse_vivado_reports(top))

        rows.append(row)

    fieldnames = list(rows[0].keys())
    with open(args.out_csv, "w", newline="", encoding="utf-8") as fh:
        writer = csv.DictWriter(fh, fieldnames=fieldnames)
        writer.writeheader()
        writer.writerows(rows)

    print("")
    print(
        f"### Benchmark Comparison (PORTS={args.ports}, WIDTH={args.width}, "
        f"FRAGMENT_DEPTH={args.fragment_depth}, REORDER_DEPTH={args.reorder_depth}, CYCLES={args.cycles})"
    )
    print("")
    print("| Arch | FIFO | Sequential (% / cyc) | Random (% / cyc) | Congested (% / cyc) | Segregated (% / cyc) |")
    print("| --- | ---: | --- | --- | --- | --- |")
    for r in rows:
        print(
            f"| `{r['arch']}` | {r['fifo_depth']} "
            f"| {r['seq_tp_pct']}% / {r['seq_lat']} "
            f"| {r['rand_tp_pct']}% / {r['rand_lat']} "
            f"| {r['cong_tp_pct']}% / {r['cong_lat']} "
            f"| {r['seg_tp_pct']}% / {r['seg_lat']} |"
        )

    if not args.no_yosys or args.with_vivado:
        print("")
        print("### Synthesis Comparison")
        print("")
        if args.with_vivado:
            print(
                "| Arch | Yosys Cells | Yosys Wires | Yosys Mems | Yosys Mem Bits | "
                "Vivado LUTs (Logic+LUTRAM) | Vivado Regs | Vivado BRAM | Vivado WNS (ns) |"
            )
            print("| --- | ---: | ---: | ---: | ---: | --- | ---: | ---: | ---: |")
            for r in rows:
                lut_str = f"{r['vivado_luts']} ({r['vivado_lut_logic']}+{r['vivado_lut_mem']})"
                print(
                    f"| `{r['arch']}` | {r['yosys_cells']} | {r['yosys_wires']} | {r['yosys_memories']} "
                    f"| {r['yosys_mem_bits']} | {lut_str} | {r['vivado_regs']} | {r['vivado_bram']} | {r['vivado_wns_ns']} |"
                )
        else:
            print("| Arch | Yosys Cells | Yosys Wires | Yosys Memories | Yosys Mem Bits |")
            print("| --- | ---: | ---: | ---: | ---: |")
            for r in rows:
                print(
                    f"| `{r['arch']}` | {r['yosys_cells']} | {r['yosys_wires']} "
                    f"| {r['yosys_memories']} | {r['yosys_mem_bits']} |"
                )

    print("")
    print(f"Summary CSV written to: {args.out_csv}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
