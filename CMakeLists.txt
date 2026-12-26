cmake_minimum_required(VERSION 3.20)
project(LM LANGUAGES CXX)

find_package(verilator REQUIRED HINTS $ENV{VERILATOR_ROOT})
find_package(Python3 REQUIRED COMPONENTS Interpreter)
find_program(RISCV_GCC NAMES riscv64-unknown-elf-gcc riscv32-unknown-elf-gcc REQUIRED)
find_program(RISCV_OBJCOPY NAMES riscv64-unknown-elf-objcopy riscv32-unknown-elf-objcopy REQUIRED)
enable_testing()

function(lm_simulator target top)
  add_executable(${target} tb/${top}.cpp)
  verilate(${target} TRACE_FST PREFIX V${top}
    INCLUDE_DIRS src/ tb/
    VERILATOR_ARGS -O2 -x-assign 0 --assert --threads 1 --top-module ${top}
    SOURCES tb/${top}.sv ${ARGN} src/lm_precise_mem.sv src/LM.sv
      src/btb.sv src/ifu.sv src/storebuf.sv src/lsu.sv src/reservation_monitor.sv
      src/amo_unit.sv src/alu.sv src/bitmanip.sv src/csr.sv src/div.sv src/dvu.sv
      src/rf_2r2w.sv src/lmdffe.sv src/lm_compare32.sv src/mlu.sv src/rvdasm.sv
      src/rvt.sv tb/tb_depipe.sv)
endfunction()

lm_simulator(simx_direct tb_LM_direct)
lm_simulator(simx tb_LM src/LM_axi_wrapper.sv)

function(lm_program name arch)
  set(image "${CMAKE_CURRENT_BINARY_DIR}/${name}")
  set(source "${CMAKE_CURRENT_SOURCE_DIR}/tests/custom/${name}.S")
  set(convert "${CMAKE_CURRENT_SOURCE_DIR}/scripts/elf2hex.py")
  set(linker "${CMAKE_CURRENT_SOURCE_DIR}/tests/custom/link.ld")
  if(name STREQUAL "lm-add-smoke")
    # The introductory example uses .text and a fixed tohost address.
    set(layout -Wl,-Ttext=0x80000000)
  else()
    set(layout -T "${linker}")
  endif()
  add_custom_command(OUTPUT "${image}.hex" BYPRODUCTS "${image}.elf"
    COMMAND "${RISCV_GCC}" -march=${arch} -mabi=ilp32 -nostdlib
      -Wl,--no-relax -Wl,--build-id=none ${layout} -o "${image}.elf" "${source}"
    COMMAND "${Python3_EXECUTABLE}" "${convert}" --objcopy "${RISCV_OBJCOPY}"
      "${image}.elf" -o "${image}.hex"
    DEPENDS "${source}" "${linker}" "${convert}" VERBATIM)
  add_custom_target(${name}-image DEPENDS "${image}.hex")
  foreach(bus IN LISTS ARGN)
    if(bus STREQUAL "direct")
      set(sim simx_direct)
    else()
      set(sim simx)
    endif()
    add_dependencies(${sim} ${name}-image)
    set(test "${bus}-${name}")
    # The pipeline logger writes depipe_out.txt in the working directory.
    set(run "${CMAKE_CURRENT_BINARY_DIR}/runs/${test}")
    file(MAKE_DIRECTORY "${run}")
    add_test(NAME ${test} COMMAND ${sim} "${image}.hex" WORKING_DIRECTORY "${run}")
    set_tests_properties(${test} PROPERTIES TIMEOUT 120
      ENVIRONMENT "LM_FST_FILE=${CMAKE_CURRENT_BINARY_DIR}/${test}.fst"
      FAIL_REGULAR_EXPRESSION "FAIL:")
  endforeach()
endfunction()

lm_program(lm-add-smoke rv32i direct axi)
lm_program(rv32ui-p-btype_imm rv32i direct axi)
lm_program(rv32ui-p-st_ld_nonoverlap_correctness rv32im_zicsr direct axi)
lm_program(rv32mi-p-mconfigptr rv32i_zicsr direct axi)
lm_program(rv32ua-p-lrsc rv32ima_zicsr direct axi)
lm_program(rv32ua-p-amo rv32ima_zicsr direct axi)
lm_program(rv32ui-p-mul_bypass_lat rv32im_zicsr direct)

if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/src/LM_obi_wrapper.sv")
  include(screenv.cmake)
endif()
