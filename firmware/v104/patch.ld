/* V104 display application, after the last byte of the stock application. */
ENTRY(v104_tick)
SECTIONS {
  . = 0x01018400;
  .text : { *(.text*) *(.rodata*) }
  /DISCARD/ : { *(.ARM.exidx*) *(.ARM.extab*) *(.comment*) }
}
