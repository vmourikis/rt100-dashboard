/* Deliberately separate memory used only by the emulator. */
ENTRY(v104_draw_frame)
SECTIONS {
  . = 0x01200000;
  .text : { *(.text*) *(.rodata*) }
  /DISCARD/ : { *(.ARM.exidx*) *(.ARM.extab*) *(.comment*) }
}
