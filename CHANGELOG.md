# Goma LM changelog

## Unreleased

<!-- goma-sync:start -->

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

### Files

- Added `INTEGRATION.md`, `LICENSE.riscv-opcodes`, `THIRD_PARTY_NOTICES.md`, `examples/lm_axi_example.sv`, `filelists/lm_axi.f`, `filelists/lm_core.f`, `tb/tb_tohost_pkg.sv`
- Changed `CMakeLists.txt`, `README.ja.md`, `README.md`, `scripts/test_relocated.py`, `src/LM_axi_wrapper.sv`, `src/rf_2r1w.sv`, `src/rf_2r2w.sv`, `target/small/checks.svh`, `target/small/compact.S`, `target/small/sim.sh`, `target/small/tb.sv`, `target/small/test.sh`, `tb/tb_LM.sv`, `tb/tb_LM_direct.sv`, `tests/custom/lm-add-smoke.S`
<!-- goma-sync:end -->

## 0.1.0 - 2026-12-29

- [Initial release](https://github.com/adachi6k/goma-lm/tree/v0.1.0) with the RV32IM core,
  AXI4-Lite and OBI wrappers, LM Small (RV32I_Zmmul), and standalone Verilator tests.
- LM Small checks byte and halfword stores on every aligned lane, verifies that
  neighboring bytes are preserved, and requires a full-word result write.
- The English and Japanese guides link to version tags and this changelog.
