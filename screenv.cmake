# Standalone ScreenV integration test using the synthesis decoder and OBI cut.
find_program(VERILATOR_BIN NAMES verilator REQUIRED)
set(firmware "${CMAKE_CURRENT_BINARY_DIR}/screenv-obi")
set(model "${CMAKE_CURRENT_BINARY_DIR}/screenv-model")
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
    -o "${firmware}.elf" tests/custom/screenv-obi.S
  COMMAND "${Python3_EXECUTABLE}" scripts/elf2hex.py --objcopy "${RISCV_OBJCOPY}"
    "${firmware}.elf" -o "${firmware}.hex"
  WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}"
  DEPENDS tests/custom/screenv-obi.S scripts/elf2hex.py VERBATIM)
set(platform target/fpga_common/rtl_top/lm_fpga_region_pkg.sv)
add_custom_command(OUTPUT "${model}/Vtb_screenv_obi"
  COMMAND "${VERILATOR_BIN}" --binary --timing --assert --top-module tb_screenv_obi
    --Mdir "${model}" -Isrc -Ivendor/pulp-platform/common_cells/include
    tb/screenv.vlt ${rtl} "${platform}" tb/tb_screenv_obi.sv
  WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}"
  DEPENDS ${rtl} ${includes} ${rtl_list} ${platform} tb/screenv.vlt tb/tb_screenv_obi.sv VERBATIM)
add_custom_target(screenv_obi ALL DEPENDS "${model}/Vtb_screenv_obi" "${firmware}.hex")
add_test(NAME screenv-obi COMMAND "${model}/Vtb_screenv_obi" "+hex=${firmware}.hex")
set_tests_properties(screenv-obi PROPERTIES TIMEOUT 30 PASS_REGULAR_EXPRESSION "PASS ScreenV OBI")
