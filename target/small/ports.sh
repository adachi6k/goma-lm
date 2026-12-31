#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
cross=${CROSS:-riscv64-unknown-elf-}
gcc=${1:-${cross}gcc}
objcopy=${2:-${cross}objcopy}
out=${3:-${OUT:-../../build/small/ports}}
. ./sim.sh
for dsp in 0 1; do
    dir="$out/$dsp"
    build_tb -f rtl.f "-GDSP=1'b$dsp" ports_tb.sv
    build_image ports ports
    "$dir/obj/Vtb" +hex="$dir/ports.hex" >"$dir/ports.log" || {
        cat "$dir/ports.log" >&2
        exit 1
    }
    grep -x 'PASS concurrent ports' "$dir/ports.log"
    grep -E '^(commit|access) ' "$dir/ports.log" >"$dir/trace"
done
diff -u "$out/0/trace" "$out/1/trace"
