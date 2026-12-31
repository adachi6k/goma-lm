# LM Small dual SRAM interface

Use `core_dual` in [dsp.sv](dsp.sv) with [rtl.f](rtl.f). The default
`DSP=0` selects the Small instruction set. `DSP=1` selects the Small DSP
preset. Both use the same one-cycle memory contract. The existing `core`
and `core_dsp` wrappers arbitrate a single port with data priority.

## Integration contract

- Connect `ibus`/`iresp` to an instruction read port and `dbus`/`dresp`
  to an independent data port. The signals use OBI types with a restricted
  timing contract. Grant **both** requests when asserted outside reset.
  Return exactly one response on each accepting port at the next clock,
  including a write acknowledgement. Clear pending response state on reset.
  No wait states, same-cycle responses, errors, debug halts or interrupts
  are supported. Internal dependency stalls do not pause the memory ports.
- Supply the aligned 32-bit word containing the byte address. Fetches
  read a full word. Apply data writes only to the little-endian byte lanes
  selected by `dbus.a.be`. A later read must see the updated lanes.
- If both ports share physical storage, allow concurrent reads of the
  same word and simultaneous fetch and data writes to **different** words.
  Comparing byte addresses alone is insufficient. Check the physical word
  after address decoding, including aliases.
- A data write to the word being fetched is **outside the contract**, even
  for one byte or a speculative fetch. The wrapper provides no collision
  detection, interlock or forwarding between these ports. Keep executable
  and writable areas separate, with room for speculative fetches. Do not
  assume a particular mixed-port RAM read-during-write mode. For an external
  program update, hold the core in reset, drain pending transactions and
  switch RAM ownership before writing. Restore ownership before restart.

## Directed regression

Run `bash target/small/ports.sh` with the same tools as [test.sh](test.sh).
Use `OUT` to override the output directory relative to `target/small`.
Each preset runs [ports.S](ports.S) against the same modeled SRAM.
[ports_tb.sv](ports_tb.sv) requires an actual simultaneous read of the
branch instruction at `0x80000044`, a fetch overlapping a byte write and
a load-use stall followed by forward progress. A changed fetch schedule
can require adjusting the probe address. Missing coverage fails the test.

The bench checks every retirement and synchronous trap against the expected
PC sequence and the instruction image. It checks ten ordered data accesses,
including the word after a byte update, the computed result after the stall,
the fetched branch encoding read back as data and the misaligned-load cause.
A store on the discarded branch path or the skipped trap path fails the
sequence. The script compares both traces, including fetch overlap at each
data request. This models the interface only. RAM primitive mapping,
physical collision behavior and timing closure require separate validation.
