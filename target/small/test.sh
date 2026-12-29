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

# A timeout or an unrelated assertion must not count as rejecting an invalid result.
ulimit -c 0
for op in sb sh sw; do
    test="compact-$op"
    value=1
    case $op in
        sb) be=0001 ;;
        sh) be=0011 ;;
        sw) be=1111; value=3 ;;
    esac
    build_image "$test" compact "-DREPORT_STORE=$op" "-DREPORT_VALUE=$value"
    if "$dir/obj/Vtb" +hex="$dir/$test.hex" >"$dir/$test.log" 2>&1 ||
       ! grep -qF "result requires a full-word store of 1, be=$be, data=0000000$value" "$dir/$test.log"; then
        cat "$dir/$test.log" >&2
        echo "FAIL: expected rejection of $op result" >&2
        exit 1
    fi
    echo "PASS rejected $op result $value"
done
