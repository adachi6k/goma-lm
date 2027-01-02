# Changelog

This file tracks notable changes to Goma LM. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

<!-- goma-sync:start -->
<!-- goma-sync:end -->

## [0.2.2] - 2027-01-02

### Fixed

- The instruction fetch unit (IFU) no longer reports a false assertion failure when a flush discards a stalled instruction and deasserts on the same clock edge. The assertion still checks that a stalled instruction remains stable until it is accepted or flushed.
- The Small, Small DSP, dual-port and OBI testbenches now connect clocks and resets explicitly. This fixes compilation on simulators that require matching types for implicit port connections.
- The `obi-smoke` test now requires both a zero simulator exit status and the MMIO success message. CTest also fails the test if the simulator reports an assertion failure or a simulator error, even when the success message appears.

**Compatibility.** Synthesized logic, CPU interfaces and firmware requirements are unchanged from v0.2.1.

**Verification.** All 22 standalone tests passed on Ubuntu 24.04, including `obi-smoke`. Synthesis-mode lint passed for Small, the native core, AXI4-Lite and OBI with debug.

## [0.2.1] - 2027-01-01

### Added

- The optional [LM ISA note](https://github.com/adachi6k/goma-lm/blob/v0.2.1/ELF.md) records RV32 instruction requirements that compiler attributes can omit. The [assembly example](https://github.com/adachi6k/goma-lm/blob/v0.2.1/examples/lm_isa_note.S) declares Zicond and individual instructions from Zilx draft 0.9 and P draft 0.61.
- The [Python checker](https://github.com/adachi6k/goma-lm/blob/v0.2.1/scripts/lm_isa.py) compares the combined ELF attributes and note against Small or Small DSP. Use `--require` to detect missing declarations for a known application.
- The `lm-elf-isa` test checks GNU ELF files, rejects unsupported versions and malformed notes, and verifies that adding the note preserves the flat binary and its CRC32.

**Compatibility.** CPU RTL, interfaces and the RAM image format are unchanged from v0.2.0. Firmware whose standard attributes describe all required instructions can omit the note. The checker supports static little-endian RV32 ILP32 executables with GNU file attributes. It checks declared instruction requirements only.

**Verification.** All 22 standalone tests passed on Ubuntu 24.04, including `lm-elf-isa`. Synthesis-mode lint passed for Small, the native core, AXI4-Lite and OBI with debug.

## [0.2.0] - 2027-01-01

### Added

- [Small DSP](https://github.com/adachi6k/goma-lm/blob/v0.2.0/target/small/dsp.md) adds Zba, Zicond, all eight RV32 indexed loads from Zilx draft 0.9 and five instructions from P draft 0.61 (`PADD.H`, `PMULH.H`, `PSRLI.H`, `SATI` and `PACK`). The saturation flag is accessible through both `xsat` and `xcsr`. The draft encodings may change. Small DSP implements only part of P.
- Use `core_dsp` for a shared SRAM port or `core_dual` for [separate instruction and data ports](https://github.com/adachi6k/goma-lm/blob/v0.2.0/target/small/ports.md). Set `DSP=1` on `core_dual` to select Small DSP. Both interfaces require fixed one-cycle SRAM.
- LM, AXI and OBI now expose `ENABLE_ZBA`, `ENABLE_ZBB` and `ENABLE_ZBS` independently. Each defaults to `ENABLE_BEXT`. The new `ENABLE_PEXT_SMALL_DSP` and `ENABLE_ZILX` switches default to off on these three modules.
- The new `lm-small-dsp` regression checks arithmetic, instruction selection and concurrent SRAM access.

### Changed

- Both Small memory interfaces share CPU settings in `lm_small_cpu.svh`. The original `core` keeps its ports and default instruction set.
- The AXI4-Lite guide and example explain how to enable instruction access faults and when a failed fetch can still supply instruction data.

### Removed

- **Migration required for custom wrappers.** Replace `lm_local_port.svh` with `lm_small_shared_port.svh` and define the optional features as shown in the [migration guide](https://github.com/adachi6k/goma-lm/blob/v0.2.0/target/small/README.md#migrating-from-v011). If you use the supplied `core`, update `rtl.f` and the sources together.

**Verification.** All 21 standalone tests passed, including the new Small DSP regression. Synthesis-mode lint covered Small, the native core, the AXI4-Lite wrapper and example, and OBI with debug support.

**Integration limits.** The dual-port interface permits simultaneous reads of the same word. Avoid simultaneous reads and writes to the same word. Verify RAM behavior and timing on your target FPGA.

See the [integration guide](https://github.com/adachi6k/goma-lm/blob/v0.2.0/INTEGRATION.md) and [source notices](https://github.com/adachi6k/goma-lm/blob/v0.2.0/THIRD_PARTY_NOTICES.md).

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

[Unreleased]: https://github.com/adachi6k/goma-lm/compare/v0.2.2...main
[0.2.2]: https://github.com/adachi6k/goma-lm/compare/v0.2.1...v0.2.2
[0.2.1]: https://github.com/adachi6k/goma-lm/compare/v0.2.0...v0.2.1
[0.2.0]: https://github.com/adachi6k/goma-lm/compare/v0.1.1...v0.2.0
[0.1.1]: https://github.com/adachi6k/goma-lm/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/adachi6k/goma-lm/tree/v0.1.0
