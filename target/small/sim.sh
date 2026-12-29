# Shared by the standalone Small tests and the development ISA regression.
run_test() {
    local test=$1
    shift
    "$gcc" -march=rv32im_zicsr -mabi=ilp32 -nostdlib -T link.ld "$@" "$test.S" -o "$dir/$test.elf"
    "$objcopy" -O verilog --verilog-data-width=4 --change-addresses=-0x80000000 "$dir/$test.elf" "$dir/$test.hex"
    "$dir/obj/Vtb" +hex="$dir/$test.hex" >"$dir/$test.log"
    grep -x 'result 00000001' "$dir/$test.log"
}

build_tb() {
    mkdir -p "$dir"
    verilator --binary -j 4 -Wno-fatal --Mdir "$dir/obj" --top tb -DSYNTHESIS -I../../src -I. "$@"
}
