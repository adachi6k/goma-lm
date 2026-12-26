/*======================================================================*/
/* Linker script for LM custom tests (tests/custom/)                    */
/*----------------------------------------------------------------------*/
/* Memory layout (must match tb_LM.sv):                                 */
/*   0x80000000  .text.init  _start                                     */
/*   0x80001000  .tohost     tohost/fromhost (simx default address)     */
/*   0x80002000+ .text       program body                               */
/*   0x80002000+ .rodata, .data, .bss                                   */
/*   0x801F0000  stack top (grows downward)                             */
/*======================================================================*/

OUTPUT_ARCH( "riscv" )
ENTRY(_start)

SECTIONS
{
  . = 0x80000000;
  .text.init : { *(.text.init) }

  . = ALIGN(0x1000);
  .tohost    : { *(.tohost)    }

  . = ALIGN(0x1000);
  .text      : { *(.text) *(.text.*) }

  . = ALIGN(4);
  .rodata    : { *(.rodata) *(.rodata.*) }

  . = ALIGN(4);
  .data      : {
      *(.data) *(.data.*)
      *(.srodata*) *(.sdata*)
  }

  . = ALIGN(8);
  .bss       : {
      __bss_start = .;
      *(.bss) *(.bss.*) *(COMMON) *(.sbss*)
      __bss_end = .;
  }

  _end = .;

  /* Stack at near top of 2 MB memory (leave headroom) */
  __stack_top = 0x801F0000;
}
