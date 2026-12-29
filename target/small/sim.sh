# Shared by the standalone Small tests and the development ISA regression.
build_image() {
    local test=$1 source=$2
    shift 2
    "$gcc" -march=rv32im_zicsr -mabi=ilp32 -nostdlib -T link.ld "$@" "$source.S" -o "$dir/$test.elf"
    "$objcopy" -O verilog --verilog-data-width=4 --change-addresses=-0x80000000 "$dir/$test.elf" "$dir/$test.hex"
}

run_test() {
    local test=$1
    shift
    build_image "$test" "$test" "$@"
    "$dir/obj/Vtb" +hex="$dir/$test.hex" >"$dir/$test.log"
    grep -x 'result 00000001' "$dir/$test.log"
}

build_tb() {
    mkdir -p "$dir"
    verilator --binary -j 4 -Wno-fatal --Mdir "$dir/obj" --top tb -DSYNTHESIS -I../../src -I../../tb -I. "$@"
}
