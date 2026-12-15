    .text
    .align  4
    .globl  elf_switch_to_guest
    .type   elf_switch_to_guest,@function
// long elf_switch_to_guest(void *entry /*x0*/, void *guest_sp /*x1*/)
//
// guest_sp points at the guest's argc (process-start stack layout); the
// guest is entered with that sp and an LR pointing back to `0:`.
//
// The host sp/lr are saved in the process-global `elf_host_ctx` slot
// instead of callee-saved registers or the guest stack.  (Per-thread TLS
// slots were tried, but the OHOS toolchain lowers `__thread` through
// emulated TLS / __emutls_get_address, which must not run inside the switch
// and clobbers caller-saved registers.)  In-process guest runs are
// serialized with g_inproc_lock; fork-based child runs use per-process
// copies and are unaffected.
elf_switch_to_guest:
    sub  sp, sp, #160
    stp  x19, x20, [sp, #0]
    stp  x21, x22, [sp, #16]
    stp  x23, x24, [sp, #32]
    stp  x25, x26, [sp, #48]
    stp  x27, x28, [sp, #64]
    stp  x29, x30, [sp, #80]
    stp  d8,  d9,  [sp, #96]
    stp  d10, d11, [sp, #112]
    stp  d12, d13, [sp, #128]
    stp  d14, d15, [sp, #144]
    adrp x2, elf_host_ctx
    add  x2, x2, :lo12:elf_host_ctx
    mov  x3, sp
    mov  x4, x30
    str  x3, [x2]
    str  x4, [x2, #8]
    mov  sp, x1
    adr  x30, 0f
    br   x0
0:  /* guest executed `ret`: restore host context from the global slot. */
    adrp x2, elf_host_ctx
    add  x2, x2, :lo12:elf_host_ctx
    ldr  x3, [x2]
    mov  sp, x3
    ldp  d14, d15, [sp, #144]
    ldp  d12, d13, [sp, #128]
    ldp  d10, d11, [sp, #112]
    ldp  d8,  d9,  [sp, #96]
    ldp  x29, x30, [sp, #80]
    ldp  x27, x28, [sp, #64]
    ldp  x25, x26, [sp, #48]
    ldp  x23, x24, [sp, #32]
    ldp  x21, x22, [sp, #16]
    ldp  x19, x20, [sp, #0]
    add  sp, sp, #160
    mov  x0, #0
    ret
    .size elf_switch_to_guest, .-elf_switch_to_guest
    .section .note.GNU-stack,"",@progbits
