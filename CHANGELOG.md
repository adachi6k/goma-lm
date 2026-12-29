# Goma LM changelog

## Unreleased

<!-- goma-sync:start -->
<!-- goma-sync:end -->

## 0.1.1 - 2026-12-29

This patch updates the AXI4-Lite wrapper and register files, tightens test result checks and adds integration examples. Existing supported 32-bit AXI port settings are unchanged.

### Added

- Added synthesis file lists, an AXI4-Lite wiring example and a guide to the native interface and test coverage.
- Added a guide to component licenses, decoder and assertion maintenance, and compatibility between releases.

### Fixed

- AXI4-Lite writes now complete correctly when the target accepts the address and data in different cycles. The wrapper no longer repeats an accepted transfer while waiting for the other channel.
- The AXI4-Lite wrapper now rejects AXI_AW or AXI_DW values other than 32 in simulation. Keep both set to 32 and lint before synthesis, as synthesis tools may ignore the checks.
- The Direct simulator now rejects byte and halfword writes of 1 to the test result address. A successful result requires a full-word store.
- The 2R1W and 2R2W register arrays now request Gowin read/write collision checking to preserve new data on a same-address read after a write. Check memory mapping and timing on the target device.

### Tests

- Added a standalone regression test for AXI4-Lite writes with address-first and data-first handshakes.
- The standalone tests now check that Direct, both AXI models and Small reject partial result stores and full-word failure codes.

### Validation and known limits

- Ubuntu 24.04 with Verilator 5.020, CMake, Ninja and the RISC-V GNU bare-metal toolchain. The standalone suite has 20 tests covering Direct, AXI4-Lite, AXI Zmmul, Small and OBI. Synthesis-mode lint covers the core, the AXI wrapper and example, Small and OBI with debug.
- AXI4-Lite address and data widths are both 32 bits. Enable atomics only for regions where LM is the sole master. The wrapper cannot enforce atomicity against another master.
- Use defined debug register numbers only. Unsupported abstract register numbers can alias general-purpose registers.
- Standalone tests do not establish Linux, cache, Sv32 or board-level timing behavior. The Gowin attribute is a synthesis request. Recheck the mapped memory, timing and same-address read behavior on your board. The separate Primer 25K LVT configuration has not been revalidated on hardware.

See the [integration guide](https://github.com/adachi6k/goma-lm/blob/v0.1.1/INTEGRATION.md) and [source notices](https://github.com/adachi6k/goma-lm/blob/v0.1.1/THIRD_PARTY_NOTICES.md).

## 0.1.0 - 2026-12-29

- [Initial release](https://github.com/adachi6k/goma-lm/tree/v0.1.0) with the RV32IM core,
  AXI4-Lite and OBI wrappers, LM Small (RV32I_Zmmul), and standalone Verilator tests.
- LM Small checks byte and halfword stores on every aligned lane, verifies that
  neighboring bytes are preserved, and requires a full-word result write.
- The English and Japanese guides link to version tags and this changelog.
