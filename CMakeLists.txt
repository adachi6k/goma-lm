cmake_minimum_required(VERSION 3.20)
project(LM LANGUAGES CXX)

find_package(verilator REQUIRED HINTS $ENV{VERILATOR_ROOT})
find_package(Python3 REQUIRED COMPONENTS Interpreter)
find_program(RISCV_GCC NAMES riscv64-unknown-elf-gcc riscv32-unknown-elf-gcc REQUIRED)
find_program(RISCV_OBJCOPY NAMES riscv64-unknown-elf-objcopy riscv32-unknown-elf-objcopy REQUIRED)
enable_testing()

function(lm_simulator target top)
  add_executable(${target} tb/${top}.cpp)
  target_compile_features(${target} PRIVATE cxx_std_17)
  target_compile_definitions(${target} PRIVATE LM_STANDALONE)
  add_dependencies(${target} lm-add-smoke-image)
  cmake_parse_arguments(MODEL "" "" "FLAGS;SOURCES" ${ARGN})
  verilate(${target} TRACE_FST PREFIX V${top}
    INCLUDE_DIRS src/ tb/
    VERILATOR_ARGS -O2 -x-assign 0 --assert --threads 1 --top-module ${top} ${MODEL_FLAGS}
    SOURCES tb/${top}.sv ${MODEL_SOURCES} src/lm_precise_mem.sv src/LM.sv
      src/btb.sv src/ifu.sv src/storebuf.sv src/lsu.sv src/reservation_monitor.sv
      src/amo_unit.sv src/alu.sv src/bitmanip.sv src/csr.sv src/div.sv src/dvu.sv
      src/rf_2r2w.sv src/lmdffe.sv src/lm_compare32.sv src/mlu.sv src/rvdasm.sv
      src/rvt.sv tb/tb_depipe.sv)
endfunction()

lm_simulator(simx_direct tb_LM_direct)
lm_simulator(simx tb_LM SOURCES src/LM_axi_wrapper.sv)
lm_simulator(simx_axi_zmmul tb_LM SOURCES src/LM_axi_wrapper.sv
  FLAGS "-GENABLE_MEXT=1'b0" "-GENABLE_ZMMUL=1'b1")

function(lm_program name arch)
  set(image "${CMAKE_CURRENT_BINARY_DIR}/${name}")
  cmake_parse_arguments(PROG "" "SOURCE;SIMULATOR" "FLAGS" ${ARGN})
  if(NOT PROG_SOURCE)
    set(PROG_SOURCE tests/custom/${name}.S)
  endif()
  set(source "${CMAKE_CURRENT_SOURCE_DIR}/${PROG_SOURCE}")
  set(convert "${CMAKE_CURRENT_SOURCE_DIR}/scripts/elf2hex.py")
  set(linker "${CMAKE_CURRENT_SOURCE_DIR}/tests/custom/link.ld")
  if(PROG_SOURCE STREQUAL "tests/custom/lm-add-smoke.S")
    # The introductory example uses .text and a fixed tohost address.
    set(layout -Wl,-Ttext=0x80000000)
  else()
    set(layout -T "${linker}")
  endif()
  add_custom_command(OUTPUT "${image}.hex" BYPRODUCTS "${image}.elf"
    COMMAND "${RISCV_GCC}" -march=${arch} -mabi=ilp32 -nostdlib
      -Wl,--no-relax -Wl,--build-id=none ${layout} ${PROG_FLAGS} -o "${image}.elf" "${source}"
    COMMAND "${Python3_EXECUTABLE}" "${convert}" --objcopy "${RISCV_OBJCOPY}"
      "${image}.elf" -o "${image}.hex"
    DEPENDS "${source}" "${linker}" "${convert}" VERBATIM)
  add_custom_target(${name}-image DEPENDS "${image}.hex")
  foreach(bus IN LISTS PROG_UNPARSED_ARGUMENTS)
    set(sim_args)
    if(PROG_SIMULATOR)
      set(sim ${PROG_SIMULATOR})
    elseif(bus STREQUAL "direct")
      set(sim simx_direct)
    elseif(bus STREQUAL "axi")
      set(sim simx)
    elseif(bus STREQUAL "axi-split")
      set(sim simx)
      set(sim_args +axi-write-seed=305419896 +REQUIRE_AXI_SPLIT)
    else()
      message(FATAL_ERROR "Unknown bus ${bus} for ${name}")
    endif()
    add_dependencies(${sim} ${name}-image)
    set(test "${bus}-${name}")
    # The pipeline logger writes depipe_out.txt in the working directory.
    set(run "${CMAKE_CURRENT_BINARY_DIR}/runs/${test}")
    file(MAKE_DIRECTORY "${run}")
    # Exercise the actual no-argument CLI from a different working directory.
    if(name STREQUAL "lm-add-smoke")
      add_test(NAME ${test} COMMAND ${sim} WORKING_DIRECTORY "${run}")
    else()
      add_test(NAME ${test} COMMAND ${sim} ${sim_args} "${image}.hex" WORKING_DIRECTORY "${run}")
    endif()
    set_tests_properties(${test} PROPERTIES TIMEOUT 120
      ENVIRONMENT "LM_FST_FILE=${CMAKE_CURRENT_BINARY_DIR}/${test}.fst"
      FAIL_REGULAR_EXPRESSION "FAIL:")
  endforeach()
endfunction()

lm_program(lm-add-smoke rv32i direct axi)
# Reuse the same program and layout for partial tohost stores.
foreach(op IN ITEMS sb sh)
  lm_program(lm-add-smoke-${op} rv32i SOURCE tests/custom/lm-add-smoke.S FLAGS -DREPORT_STORE=${op})
  add_dependencies(lm-add-smoke-image lm-add-smoke-${op}-image)
endforeach()
lm_program(lm-add-smoke-bad rv32i SOURCE tests/custom/lm-add-smoke.S FLAGS -DEXPECTED_SUM=43)
add_dependencies(lm-add-smoke-image lm-add-smoke-bad-image)
lm_program(rv32ui-p-btype_imm rv32i direct axi)
lm_program(rv32ui-p-st_ld_nonoverlap_correctness rv32im_zicsr direct axi)
lm_program(rv32mi-p-mconfigptr rv32i_zicsr direct axi)
lm_program(rv32ua-p-lrsc rv32ima_zicsr direct axi)
lm_program(rv32ua-p-amo rv32ima_zicsr direct axi axi-split)
lm_program(rv32ui-p-mul_bypass_lat rv32im_zicsr direct)

lm_program(rv32m rv32im_zicsr direct axi SOURCE target/small/zmmul.S FLAGS -DTEST_WRAPPER -DTEST_M)
lm_program(rv32i-zmmul rv32im_zicsr axi SIMULATOR simx_axi_zmmul
  SOURCE target/small/zmmul.S FLAGS -DTEST_WRAPPER)

add_test(NAME relocated-smoke COMMAND "${Python3_EXECUTABLE}"
  "${CMAKE_CURRENT_SOURCE_DIR}/scripts/test_relocated.py"
  "${CMAKE_CURRENT_BINARY_DIR}/lm-add-smoke.hex"
  "${CMAKE_CURRENT_BINARY_DIR}/lm-add-smoke-sb.hex"
  "${CMAKE_CURRENT_BINARY_DIR}/lm-add-smoke-sh.hex"
  "${CMAKE_CURRENT_BINARY_DIR}/lm-add-smoke-bad.hex"
  "$<TARGET_FILE:simx_direct>" "$<TARGET_FILE:simx>" "$<TARGET_FILE:simx_axi_zmmul>")
set_tests_properties(relocated-smoke PROPERTIES TIMEOUT 120)

add_test(NAME lm-small COMMAND bash "${CMAKE_CURRENT_SOURCE_DIR}/target/small/test.sh"
  "${RISCV_GCC}" "${RISCV_OBJCOPY}" "${CMAKE_CURRENT_BINARY_DIR}/small")
add_test(NAME lm-small-dsp COMMAND bash "${CMAKE_CURRENT_SOURCE_DIR}/target/small/test_dsp.sh"
  "${RISCV_GCC}" "${RISCV_OBJCOPY}" "${CMAKE_CURRENT_BINARY_DIR}/small-dsp")
set_tests_properties(lm-small-dsp PROPERTIES TIMEOUT 1200 PROCESSORS 4)
set_tests_properties(lm-small PROPERTIES TIMEOUT 600 PROCESSORS 4)

add_test(NAME lm-elf-isa
  COMMAND "${Python3_EXECUTABLE}" -B "${CMAKE_CURRENT_SOURCE_DIR}/scripts/test_lm_isa.py"
    "${RISCV_GCC}" "${RISCV_OBJCOPY}")

include(obi.cmake)
