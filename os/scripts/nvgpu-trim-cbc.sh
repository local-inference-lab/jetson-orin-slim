#!/bin/sh
# Trim nvgpu ROP Compression Bit Cache (CBC / compbit_backing_store) before
# 17000000.gpu powers on. On headless CUDA compute workloads, shrinking
# max_comptag_mem from full RAM (~30.8 MiB CBC) to 16 MiB (~64 KiB CBC)
# reclaims ~30.5 MiB of physically contiguous RAM without affecting CUDA.
NODE=/sys/devices/platform/bus@0/17000000.gpu/comptag_mem_deduct
[ -w "$NODE" ] || exit 0
CUR=$(cat "$NODE" 2>/dev/null || echo 0)
[ "$CUR" -gt 0 ] && exit 0
TOTAL_MB=$(awk '/MemTotal/{print int($2/1024)}' /proc/meminfo)
DEDUCT=$((TOTAL_MB - 16))
[ "$DEDUCT" -gt 0 ] && echo "$DEDUCT" > "$NODE"
