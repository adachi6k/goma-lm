#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
cross=${CROSS:-riscv64-unknown-elf-}
gcc=${1:-${cross}gcc}
objcopy=${2:-${cross}objcopy}
out=${3:-${OUT:-../../build/small-dsp}}
mapfile -t files < rtl.f
. ./sim.sh

# Compare the original top, each independent enable, and the complete preset.
# The assembly and the bench use the same list of selected features.
run_profile() {
    local dir="$out/$1"
    shift
    echo "Testing $dir"
    mkdir -p "$dir"
    python3 dsp_test_vectors.py > "$dir/vectors.inc"
    build_tb "$@" "${files[@]}" dsp_test.sv
    run_test dsp_test "$@" -I"$dir"
}

run_profile default -DTEST_BASE
for feature in ZBA ZBB ZBS ZICOND PEXT_SMALL_DSP ZILX; do
    run_profile "$feature" "-DTEST_$feature"
done
# Complete the eight Zba/Zbb/Zbs combinations. Only all three set misa.B.
run_profile ab -DTEST_ZBA -DTEST_ZBB
run_profile as -DTEST_ZBA -DTEST_ZBS
run_profile bs -DTEST_ZBB -DTEST_ZBS
run_profile abs -DTEST_ZBA -DTEST_ZBB -DTEST_ZBS
run_profile full -DTEST_FULL -DTEST_ZBA -DTEST_ZICOND -DTEST_PEXT_SMALL_DSP -DTEST_ZILX
