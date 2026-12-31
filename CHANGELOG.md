# Changelog

This file tracks notable changes to Goma LM. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

<!-- goma-sync:start -->

### Added

- Small DSP optionally adds Zba, Zicond, all eight RV32 loads from Zilx draft 0.9 and five instructions from P draft 0.61 including PACK, with xsat and xcsr.
- LM, AXI and OBI expose ENABLE_PEXT_SMALL_DSP and ENABLE_ZILX, both disabled by default.
- Small now supports separate instruction and data ports for fixed one-cycle SRAM.
- Added arithmetic, instruction and concurrent SRAM regression tests for Small.
- Select Zba, Zbb and Zbs independently on LM, AXI and OBI, with ENABLE_BEXT retained as their default.

### Changed

- The AXI guide and example now explain how to enable instruction access faults and when a failed fetch can still supply instruction data.
- Small shares CPU settings across both SRAM interfaces. See target/small/README.md for the new feature settings in custom wrappers.

### Removed

- Replace lm_local_port.svh with lm_small_shared_port.svh and define the optional features as shown in target/small/direct.sv.

<details>
<summary>Changed files</summary>

- Added `src/lm_small_cpu.svh`, `src/lm_small_shared_port.svh`, `target/small/dsp.md`, `target/small/dsp.sv`, `target/small/dsp_test.S`, `target/small/dsp_test.sh`, `target/small/dsp_test.sv`, `target/small/dsp_test_vectors.py`, `target/small/ports.S`, `target/small/ports.md`, `target/small/ports.sh`, `target/small/ports_tb.sv`, `target/small/test_dsp.sh`, `tb/tb_mlu_dsp.cpp`
- Changed `CMakeLists.txt`, `INTEGRATION.md`, `README.ja.md`, `README.md`, `examples/lm_axi_example.sv`, `src/LM.sv`, `src/LM_axi_wrapper.sv`, `src/LM_lifetime_sva.svh`, `src/LM_obi_wrapper.sv`, `src/bitmanip.sv`, `src/csr.sv`, `src/mlu.sv`, `target/small/README.md`, `target/small/direct.sv`, `target/small/rtl.f`
- Removed `src/lm_local_port.svh`

</details>

<!-- goma-sync:end -->

## [0.1.1] - 2026-12-29

### Added

- English and Japanese integration instructions for the native core and AXI4-Lite, with synthesis file lists and a wiring example.
- A guide to third-party notices, generated RTL maintenance and version compatibility.
- A standalone test for address-first and data-first AXI writes, bringing the suite to 20 tests.
- Regression checks for partial result stores and full-word failure codes across Direct, AXI and Small models.

### Changed

- The AXI4-Lite wrapper now rejects unsupported `AXI_AW` and `AXI_DW` settings in simulation. Keep both at 32 and lint before synthesis. Existing supported interfaces are unchanged.

### Fixed

- AXI4-Lite writes no longer repeat an accepted address or data transfer while the other channel is stalled.
- The Direct simulator now requires a full-word success store. Byte and halfword writes of 1 can no longer produce a false pass.
- The 2R1W and 2R2W register files request Gowin `rw_check` to prevent stale reads after a same-address write to inferred block RAM.

**Verification.** Ubuntu 24.04, Verilator 5.020, CMake, Ninja and RISC-V GNU bare-metal tools. The standalone suite covers Direct, AXI4-Lite, AXI Zmmul, Small and OBI. Synthesis-mode lint covers the core, AXI wrapper and example, Small and OBI with debug.

**Known limits.** Enable atomics only where LM is the sole master. Use defined debug register numbers only, since unsupported numbers can alias general-purpose registers. The standalone tests do not cover Linux, caches, Sv32 or board timing. Recheck memory mapping, timing and read-after-write behavior on the target FPGA. The separate Primer 25K LVT configuration still needs hardware verification.

See the [integration guide](https://github.com/adachi6k/goma-lm/blob/v0.1.1/INTEGRATION.md) and [source notices](https://github.com/adachi6k/goma-lm/blob/v0.1.1/THIRD_PARTY_NOTICES.md).

## [0.1.0] - 2026-12-29

### Added

- Initial release of the RV32IM core, AXI4-Lite and OBI wrappers, LM Small (RV32I_Zmmul) and standalone Verilator tests.
- LM Small checks for byte and halfword stores on every aligned lane, preservation of neighboring bytes and full-word result writes.
- Links to version tags and this changelog in the English and Japanese guides.

[Unreleased]: https://github.com/adachi6k/goma-lm/compare/v0.1.1...main
[0.1.1]: https://github.com/adachi6k/goma-lm/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/adachi6k/goma-lm/tree/v0.1.0
