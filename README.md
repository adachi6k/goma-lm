# Goma LM — 32-bit RISC-V core

<p align="center">
  <img src="assets/goma-lm.png" alt="Goma LM" width="382">
</p>

English · [日本語](README.ja.md)

Goma LM is a five-stage, in-order RV32IM core written in
SystemVerilog. This source package includes [the core](src/LM.sv), its
[AXI4-Lite](src/LM_axi_wrapper.sv) and [OBI](src/LM_obi_wrapper.sv) wrappers, Verilator simulators and
[LM Small](target/small/README.md) for single-cycle SRAM (RV32I_Zmmul, 2R1W).
[Small DSP](target/small/dsp.md) optionally adds Zba, Zicond, all eight RV32 indexed
loads from Zilx draft 0.9 and five instructions from P draft 0.61, including PACK.
It builds without Git, submodules, downloads or FPGA tools once the following
packages are installed.

Goma is the processor family and LM is the grade. The RTL module is named `LM`.

See [AXI4-Lite and native core integration](INTEGRATION.md) for wiring, synthesis lists and test coverage.

[ELF instruction requirements](ELF.md)

## Build and test on Ubuntu 24.04

```sh
sudo apt-get update
sudo apt-get install build-essential cmake ninja-build verilator python3 \
  zlib1g-dev liblz4-dev gcc-riscv64-unknown-elf binutils-riscv64-unknown-elf
cmake -S . -B build -G Ninja
cmake --build build -j 4
ctest --test-dir build --no-tests=error --output-on-failure -j 4
```

The build assembles [the basic programs](tests/custom/) and the
[multiply and divide tests](target/small/zmmul.S) from source. Both models
test addition, forward branches, store/load byte lanes, the `mconfigptr` CSR,
LR/SC and atomic memory operations. A multiplier forwarding timing test runs
only on the direct model. Both models check RV32M results. The AXI Zmmul
model checks illegal-instruction traps for division and remainder.
Expect **21 passing tests**, including `lm-small`, `lm-small-dsp` and `obi-smoke`.
See [OBI and Gowin JTAG](OBI.md) for the RTL file list and integration notes.

| Model | Executable | Testbench |
| --- | --- | --- |
| Direct memory, one-cycle responses | `build/simx_direct` | [tb_LM_direct](tb/tb_LM_direct.sv) |
| AXI4-Lite, single master | `build/simx` | [tb_LM](tb/tb_LM.sv) |
| AXI4-Lite, Zmmul without division | `build/simx_axi_zmmul` | [tb_LM](tb/tb_LM.sv) |

Without an image argument each executable runs `lm-add-smoke.hex` from its own directory.
Keep this file beside the executables when moving them.
To run individual checks, use these commands from the package root.

```sh
./build/simx_direct
./build/simx -q build/rv32m.hex
./build/simx_axi_zmmul -q build/rv32i-zmmul.hex
ctest --test-dir build -V -R '^lm-small$'
```

The 32-bit AXI4-Lite wrapper accepts independent AWREADY and WREADY timing.
The slave may accept either channel first or both together. Return one B
response after accepting both. Only one write can be outstanding.
`axi-split-rv32ua-p-amo` checks both orders and stalls during atomic operations.

Both testbenches enable RV32A. The AXI wrapper defaults to atomics off.
Only enable atomics when the atomic region has a single master and set
`ASSUME_SINGLE_MASTER_ATOMIC_REGION=1` to declare that guarantee.
The tests run in machine mode without Sv32 or L1 caches. Board projects and Linux
images are maintained separately.

### AXI4-Lite widths

Both address and data ports are fixed at 32 bits, with four byte strobes.
Keep `AXI_AW` and `AXI_DW` at 32 for compatibility with existing integrations.
Other values stop simulation. Gowin synthesis may ignore `$fatal`, so run
this check from the package root with your actual width settings before synthesis.

```sh
verilator --lint-only -DSYNTHESIS -Werror-USERFATAL -Isrc --top-module LM_axi_wrapper \
  -GAXI_AW=32 -GAXI_DW=32 -f filelists/lm_axi.f
```

## Follow the first program

[The addition test](tests/custom/lm-add-smoke.S) computes 19 + 23 and
stores 1 for success or 3 for failure at `0x80001000`. Success requires a full
word store. The `relocated-smoke` test also checks that Direct and both AXI
models reject byte and halfword results and a full-word failure code of 3.
Run the addition test again with

```sh
ctest --test-dir build -V -R '^direct-lm-add-smoke$'
```

Look for `PASS:` and open `build/direct-lm-add-smoke.fst` in GTKWave.
Per-test pipeline logs are under `build/runs/<test>/`. To run a different
program, pass a little-endian word hex image starting at `0x80000000` to
`simx_direct -q` or `simx -q`. See [the converter](scripts/elf2hex.py)
and [linker script](tests/custom/link.ld).

## Releases

Use a [version tag](https://github.com/adachi6k/goma-lm/tags) for reproducible builds.
The [changelog](https://github.com/adachi6k/goma-lm/blob/main/CHANGELOG.md)
lists released versions and pending changes on `main`.

## License

See the [source and license guide](THIRD_PARTY_NOTICES.md) for component notices, generated RTL and version compatibility.

Goma LM's original sources and documentation use [Apache-2.0](LICENSE).
See the [JTAG and PULP license notices](OBI.md).
[The generated decoder](src/rvdasm.sv) identifies
[riscv-opcodes](https://github.com/riscv/riscv-opcodes) as its encoding source.
