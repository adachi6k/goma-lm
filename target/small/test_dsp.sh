#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
gcc=${1:-${CROSS:-riscv64-unknown-elf-}gcc}
objcopy=${2:-${CROSS:-riscv64-unknown-elf-}objcopy}
out=${3:-$PWD/build/small-dsp}
mkdir -p "$out"
out=$(cd "$out" && pwd)
verilator --cc --exe --build -j 4 --Mdir "$out/mlu" --top-module mlu \
    "-GENABLE_XDSP=1'b1" src/lmdffe.sv src/mlu.sv "$PWD/tb/tb_mlu_dsp.cpp"
"$out/mlu/Vmlu"
bash target/small/dsp_test.sh "$gcc" "$objcopy" "$out/isa"
bash target/small/ports.sh "$gcc" "$objcopy" "$out/ports"
