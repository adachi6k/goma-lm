# Source and license guide

Goma LM original sources and documentation use the [Apache License 2.0](LICENSE).
Keep the component notices and file headers with redistributed copies.

| Material | Source and notices |
| --- | --- |
| Selected PULP files | [Exact Git revisions](PULP_REVISIONS) for [common_cells](https://github.com/pulp-platform/common_cells) and [riscv-dbg](https://github.com/pulp-platform/riscv-dbg). See the [common_cells license](vendor/pulp-platform/common_cells/LICENSE), [Apache-2.0](LICENSE) for files so marked, [riscv-dbg license](vendor/pulp-platform/riscv-dbg/LICENSE) and [SiFive notice](vendor/pulp-platform/riscv-dbg/LICENSE.SiFive). |
| Gowin JTAG bridge | [Bridge sources](target/fpga_common/jtag/) and [MIT notice](target/fpga_common/jtag/LICENSE). See [OBI integration](OBI.md) for device-specific behavior. |
| Instruction encodings | The [simulation decoder](src/rvdasm.sv) uses [riscv-opcodes](https://github.com/riscv/riscv-opcodes) definitions. See the [BSD 3-Clause notice](LICENSE.riscv-opcodes). |
| Small test fixtures | [Small tests](target/small/README.md) adapted from [SoundV](https://github.com/adachi6k/SoundV) under [Apache-2.0](LICENSE). |

## Maintaining the checked-in RTL

The archive contains the RTL required to build the models. The development generators
and equivalence scripts mentioned in source headers are outside the archive.
For a change, record the tag, configuration, failing instruction or pipeline event
and expected behavior in a [public issue](https://github.com/adachi6k/goma-lm/issues).
Include a small reproducer if possible.

- Decode changes start with the instruction definitions and `scripts/gen_rvdasm.py` in
  the development tree. Regenerate [rvdasm.sv](src/rvdasm.sv), update the separate
  [synthesis implementation](src/rvdasm_synth.sv) and run
  `python3 scripts/check_rvdasm_equiv.py`. Use only one decoder in a build.
  Local forks should compare both implementations under the same extension settings,
  including illegal encodings, before accepting a change.
- [Lifetime assertions](src/LM_lifetime_sva.svh) are for simulation. Update the
  pipeline ownership definitions in `scripts/generate_lifetime_checks.py`,
  regenerate the assertions and run the script with `--check` in the development tree.
  Exercise stalls and flushes in simulation. Edits to generated files alone will
  disappear on regeneration.

## Choosing a version

Pin a release tag and keep its RTL, file lists and tests together.
During 0.x, patch releases aim to preserve supported ports and parameter settings.
A fix may reject a previously accepted unsupported setting. Review the
[changelog](https://github.com/adachi6k/goma-lm/blob/main/CHANGELOG.md)
for such changes and re-run lint, simulation and target timing checks after upgrading.
Recheck interface assumptions when moving to a new minor version.
