# Goma LM — 32-bit RISC-V core

<p align="center">
  <img src="assets/goma-lm.png" alt="Goma LM" width="382">
</p>

English · [日本語](README.ja.md)

Goma LM is a five-stage, in-order RV32IM core written in
SystemVerilog. This source package includes [the core](src/LM.sv), its
[AXI4-Lite wrapper](src/LM_axi_wrapper.sv) and two Verilator simulators.
It builds without Git, submodules, downloads or FPGA tools once the following
packages are installed.

Goma is the processor family and LM is the grade. The RTL module is named `LM`.

## Build and test on Ubuntu 24.04

```sh
sudo apt-get update
sudo apt-get install build-essential cmake ninja-build verilator python3 \
  zlib1g-dev liblz4-dev gcc-riscv64-unknown-elf binutils-riscv64-unknown-elf
cmake -S . -B build -G Ninja
cmake --build build -j 4
ctest --test-dir build --no-tests=error --output-on-failure -j 4
```

The build assembles [seven programs](tests/custom/) from source. Both models
test addition, forward branches, store/load byte lanes, the `mconfigptr` CSR,
LR/SC and atomic memory operations. A multiplier forwarding timing test runs
only on the direct model. Expect **13 passing tests** in the base package.
The ScreenV package includes an eighth program and a **14th test**,
`screenv-obi`. See `SCREENV.md` in that package for the OBI and JTAG file list.

| Model | Executable | Testbench |
| --- | --- | --- |
| Direct memory, one-cycle responses | `build/simx_direct` | [tb_LM_direct](tb/tb_LM_direct.sv) |
| AXI4-Lite, single master | `build/simx` | [tb_LM](tb/tb_LM.sv) |

Both testbenches enable RV32A. The AXI wrapper defaults to atomics off.
Only enable atomics when the atomic region has a single master and set
`ASSUME_SINGLE_MASTER_ATOMIC_REGION=1` to declare that guarantee.
The tests run in machine mode without Sv32 or L1 caches. OBI and Gowin
debug are available in the ScreenV package. Board projects and Linux
images are maintained separately.

## Follow the first program

[The addition test](tests/custom/lm-add-smoke.S) computes 19 + 23 and
stores 1 for success or 3 for failure at `0x80001000`. Run it again with

```sh
ctest --test-dir build -V -R '^direct-lm-add-smoke$'
```

Look for `PASS:` and open `build/direct-lm-add-smoke.fst` in GTKWave.
Per-test pipeline logs are under `build/runs/<test>/`. To run a different
program, pass a little-endian word hex image starting at `0x80000000` to
`simx_direct -q` or `simx -q`. See [the converter](scripts/elf2hex.py)
and [linker script](tests/custom/link.ld).

## License

Goma LM's original sources and documentation use [Apache-2.0](LICENSE).
The ScreenV package includes separate notices in `SCREENV.md` for JTAG and PULP.
[The generated decoder](src/rvdasm.sv) identifies
[riscv-opcodes](https://github.com/riscv/riscv-opcodes) as its encoding source.
