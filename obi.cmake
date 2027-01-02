# Standalone OBI integration test using the synthesis decoder and OBI cut.
find_program(VERILATOR_BIN NAMES verilator REQUIRED)
set(firmware "${CMAKE_CURRENT_BINARY_DIR}/obi-smoke")
set(model "${CMAKE_CURRENT_BINARY_DIR}/obi-model")
set(rtl_list filelists/lm_obi_debug.f)
file(STRINGS "${rtl_list}" rtl)
# The fixture models the device's USER2 pins in place of the FPGA black box.
list(REMOVE_ITEM rtl "target/fpga_common/jtag/GW_JTAG.sv")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${rtl_list}")
file(GLOB includes CONFIGURE_DEPENDS src/*.sv src/*.svh
     vendor/pulp-platform/common_cells/include/common_cells/*.svh)
add_custom_command(OUTPUT "${firmware}.hex" BYPRODUCTS "${firmware}.elf"
  COMMAND "${RISCV_GCC}" -march=rv32im -mabi=ilp32 -nostdlib
    -Wl,--no-relax -Wl,--build-id=none -Wl,-Ttext=0x20000000
    -o "${firmware}.elf" tests/custom/obi-smoke.S
  COMMAND "${Python3_EXECUTABLE}" scripts/elf2hex.py --objcopy "${RISCV_OBJCOPY}"
    "${firmware}.elf" -o "${firmware}.hex"
  WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}"
  DEPENDS tests/custom/obi-smoke.S scripts/elf2hex.py VERBATIM)
set(platform target/fpga_common/rtl_top/lm_fpga_region_pkg.sv)
add_custom_command(OUTPUT "${model}/Vtb_obi_smoke"
  COMMAND "${VERILATOR_BIN}" --binary --timing --assert --top-module tb_obi_smoke
    --Mdir "${model}" -Isrc -Ivendor/pulp-platform/common_cells/include
    tb/obi.vlt ${rtl} "${platform}" tb/tb_obi_smoke.sv
  WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}"
  DEPENDS ${rtl} ${includes} ${rtl_list} ${platform} tb/obi.vlt tb/tb_obi_smoke.sv VERBATIM)
add_custom_target(obi_smoke ALL DEPENDS "${model}/Vtb_obi_smoke" "${firmware}.hex")
# CTest's PASS_REGULAR_EXPRESSION ignores a nonzero simulator exit status.
add_test(NAME obi-smoke COMMAND "${Python3_EXECUTABLE}"
  "${CMAKE_CURRENT_SOURCE_DIR}/scripts/run_obi_smoke.py"
  "${model}/Vtb_obi_smoke" "+hex=${firmware}.hex")
set_tests_properties(obi-smoke PROPERTIES TIMEOUT 30)
