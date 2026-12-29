#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
# CTest passes the tools found by CMake. Keep CROSS and OUT for standalone use.
cross=${CROSS:-riscv64-unknown-elf-}
gcc=${1:-${cross}gcc}
objcopy=${2:-${cross}objcopy}
out=${3:-${OUT:-../../build/small}}
mkdir -p "$out"
mapfile -t files < rtl.f
for i in "${!files[@]}"; do
    if [[ ${files[i]} == lsu_area.sv ]]; then lsu_index=$i; fi
done

# A one-cycle bus cannot guarantee CM alignment through the queued LSU.
queued_files=("${files[@]}")
queued_files[lsu_index]=../../src/lsu.sv
if verilator --lint-only --top-module core -DSYNTHESIS -I../../src \
    "${queued_files[@]}" >"$out/queued-lsu.log" 2>&1; then
    echo "ERROR: LM Small accepted the queued LSU" >&2
    exit 1
fi
grep -qF 'LOCAL_RAM_1CYCLE requires lsu_area.sv' "$out/queued-lsu.log" || {
    cat "$out/queued-lsu.log" >&2
    exit 1
}
echo "PASS rejected queued LSU with LOCAL_RAM_1CYCLE"

. ./sim.sh
dir="$out/01"
build_tb "${files[@]}" tb.sv
run_test compact
run_test zmmul
