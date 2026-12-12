.syntax unified
.thumb
.text
.global __aeabi_uidiv
.global __aeabi_uidivmod
.thumb_func
__aeabi_uidiv:
.thumb_func
__aeabi_uidivmod:
    ldr r3, =0x010149b5
    bx r3
