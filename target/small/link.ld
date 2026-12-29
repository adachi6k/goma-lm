ENTRY(_start)
MEMORY { ram (rwx) : ORIGIN = 0x80000000, LENGTH = 16K }
SECTIONS {
  .text : { *(.init) *(.text*) } > ram
  .rodata : { *(.rodata*) } > ram
  .data : { *(.data*) *(.sdata*) } > ram
  .bss : { *(.bss*) *(.sbss*) } > ram
}
