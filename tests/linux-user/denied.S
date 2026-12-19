// Verify invalid guest arguments fail without starting anything.
.text
.global _start
_start:
.macro denied number, code
    mov x0, #0
    mov x1, #0
    mov x2, #0
    mov x3, #0
    mov x4, #0
    mov x8, #\number
    svc #0
    cmn x0, #\code
    b.ne fail
.endm
    denied 221, 14 // execve: EFAULT
    denied 281, 14 // execveat: EFAULT
    denied 435, 38 // clone3: ENOSYS, libc falls back to clone
    // Invalid flag combination avoids creating a child even on regression.
    mov x0, #0x800
    movk x0, #1, lsl #16 // CLONE_THREAD | CLONE_SIGHAND, without CLONE_VM
    mov x8, #220
    svc #0
    cmn x0, #22 // EINVAL
    b.ne fail
    mov x0, #0
    b done
fail:
    mov x0, #1
done:
    mov x8, #93
    svc #0
