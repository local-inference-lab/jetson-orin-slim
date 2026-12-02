#!/usr/bin/env python3
"""Verify Jetson unified memory, firmware carveout footprint, and CUDA free RAM."""

import argparse
import ctypes
import os
import re
import sys
from pathlib import Path


def read_meminfo() -> dict[str, int]:
    info: dict[str, int] = {}
    for line in Path("/proc/meminfo").read_text().splitlines():
        parts = line.split()
        if len(parts) >= 2 and parts[1].isdigit():
            info[parts[0].rstrip(":")] = int(parts[1])
    return info


def read_memblock() -> tuple[list[tuple[int, int, str]], int, int] | None:
    p = Path("/sys/kernel/debug/memblock/memory")
    if not p.exists():
        return None
    try:
        lines = p.read_text().splitlines()
    except PermissionError:
        return None
    regions: list[tuple[int, int, str]] = []
    for line in lines:
        m = re.search(r"0x([0-9a-fA-F]+)\.\.0x([0-9a-fA-F]+)\s+\S+\s+(\S+)", line)
        if m:
            start = int(m.group(1), 16)
            end = int(m.group(2), 16) + 1
            flags = m.group(3)
            regions.append((start, end, flags))
    if not regions:
        return None
    regions.sort()
    gaps_bytes = 0
    nomap_bytes = 0
    prev_end = regions[0][0]
    for start, end, flags in regions:
        if start > prev_end:
            gaps_bytes += start - prev_end
        if "NOMAP" in flags:
            nomap_bytes += end - start
        prev_end = max(prev_end, end)
    return regions, gaps_bytes, nomap_bytes


def find_cudart() -> str | None:
    candidates = [
        "/usr/local/cuda/lib64/libcudart.so",
        "libcudart.so",
    ]
    for c in candidates:
        if c.startswith("/") and os.path.exists(c):
            return c
    return "libcudart.so"


def check_cuda(alloc_mib: int) -> None:
    lib_path = find_cudart()
    try:
        cudart = ctypes.CDLL(lib_path)
    except OSError as exc:
        print(f"CUDA: unable to load {lib_path} ({exc})")
        return

    free = ctypes.c_size_t()
    total = ctypes.c_size_t()
    rc = cudart.cudaMemGetInfo(ctypes.byref(free), ctypes.byref(total))
    if rc != 0:
        print(f"CUDA: cudaMemGetInfo failed with error {rc}")
        return
    print(
        f"CUDA MemGetInfo : free={free.value / 1048576:.1f} MiB "
        f"total={total.value / 1048576:.1f} MiB"
    )

    if alloc_mib > 0:
        ptr = ctypes.c_void_p()
        nbytes = alloc_mib * 1024 * 1024
        rc = cudart.cudaMalloc(ctypes.byref(ptr), ctypes.c_size_t(nbytes))
        if rc != 0:
            print(f"CUDA stress     : cudaMalloc({alloc_mib} MiB) FAILED (rc={rc})")
            sys.exit(1)
        rc_set = cudart.cudaMemset(ptr, 0x42, ctypes.c_size_t(nbytes))
        rc_sync = cudart.cudaDeviceSynchronize()
        cudart.cudaMemGetInfo(ctypes.byref(free), ctypes.byref(total))
        cudart.cudaFree(ptr)
        if rc_set != 0 or rc_sync != 0:
            print(f"CUDA stress     : memset/sync FAILED (rc_set={rc_set}, rc_sync={rc_sync})")
            sys.exit(1)
        print(
            f"CUDA stress     : cudaMalloc+cudaMemset({alloc_mib} MiB) OK "
            f"(free while allocated: {free.value / 1048576:.1f} MiB)"
        )


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Inspect Jetson memory, firmware carveouts, and CUDA free RAM."
    )
    parser.add_argument(
        "--drop-caches",
        action="store_true",
        help="Drop page/slab caches before measuring (requires root).",
    )
    parser.add_argument(
        "--alloc-mib",
        type=int,
        default=0,
        help="Allocate and touch this many MiB via cudaMalloc + cudaMemset.",
    )
    args = parser.parse_args()

    if args.drop_caches:
        if os.geteuid() != 0:
            print("Warning: --drop-caches requires root; skipping.", file=sys.stderr)
        else:
            Path("/proc/sys/vm/drop_caches").write_text("3\n")

    mi = read_meminfo()
    print(f"MemTotal        : {mi.get('MemTotal', 0) / 1024:.1f} MiB ({mi.get('MemTotal', 0)} kB)")
    print(f"MemFree         : {mi.get('MemFree', 0) / 1024:.1f} MiB ({mi.get('MemFree', 0)} kB)")
    print(
        f"MemAvailable    : {mi.get('MemAvailable', 0) / 1024:.1f} MiB "
        f"({mi.get('MemAvailable', 0)} kB)"
    )
    print(f"AnonPages       : {mi.get('AnonPages', 0) / 1024:.1f} MiB")
    print(
        f"CMA             : total={mi.get('CmaTotal', 0) / 1024:.1f} MiB "
        f"free={mi.get('CmaFree', 0) / 1024:.1f} MiB"
    )

    nvmap_pool = Path("/sys/module/nvmap/parameters/enable_page_pools")
    if nvmap_pool.exists():
        print(f"nvmap page pools: {nvmap_pool.read_text().strip()}")

    mb = read_memblock()
    if mb is not None:
        regions, gaps_bytes, nomap_bytes = mb
        span_mib = (regions[-1][1] - regions[0][0]) / 1048576
        print(
            f"Firmware footprint (memblock over {span_mib:.0f} MiB DRAM): "
            f"unmapped_gaps={gaps_bytes / 1048576:.1f} MiB, "
            f"NOMAP={nomap_bytes / 1048576:.1f} MiB, "
            f"combined={(gaps_bytes + nomap_bytes) / 1048576:.1f} MiB"
        )
    else:
        print("Firmware footprint: run with sudo to read /sys/kernel/debug/memblock/memory")

    check_cuda(args.alloc_mib)


if __name__ == "__main__":
    main()
