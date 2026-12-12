.syntax unified
.thumb
.text
.global v104_clock_hook
.thumb_func
v104_clock_hook:
    push {r3, lr}
    adds r0, r5, #2
    bl v104_capture
    cmp r0, #0
    beq stock_clock
    pop {r3}
    add sp, #4
    ldr r0, =0x01011ea5
    bx r0
stock_clock:
    pop {r3}
    pop {r0}
    mov lr, r0
    ldrb r0, [r5, #3]
    ldrb r1, [r5, #2]
    bx lr
