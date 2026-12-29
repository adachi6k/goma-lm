# Goma LM changelog

## Unreleased

<!-- goma-sync:start -->
- Added `tb/tb_tohost_pkg.sv`
- Changed `CMakeLists.txt`, `README.ja.md`, `README.md`, `scripts/test_relocated.py`, `src/rf_2r1w.sv`, `src/rf_2r2w.sv`, `target/small/checks.svh`, `target/small/compact.S`, `target/small/sim.sh`, `target/small/tb.sv`, `target/small/test.sh`, `tb/tb_LM.sv`, `tb/tb_LM_direct.sv`, `tests/custom/lm-add-smoke.S`
<!-- goma-sync:end -->

## 0.1.0 - 2026-12-29

- [Initial release](https://github.com/adachi6k/goma-lm/tree/v0.1.0) with the RV32IM core,
  AXI4-Lite and OBI wrappers, LM Small (RV32I_Zmmul), and standalone Verilator tests.
- LM Small checks byte and halfword stores on every aligned lane, verifies that
  neighboring bytes are preserved, and requires a full-word result write.
- The English and Japanese guides link to version tags and this changelog.
