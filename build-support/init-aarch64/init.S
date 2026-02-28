// Minimal AArch64 userspace init program
// Proves userspace works by making syscalls via SVC

.global _start
_start:
    // syscall 0 = kprint: write "Hello from userland!\n"
    mov x0, xzr               // gpr_state (unused by kprint)
    ldr x1, =msg              // buf pointer
    mov x2, #21               // length
    mov x8, #0                // syscall number (kprint)
    svc #0

    // syscall 15 = exit(0)
    mov x0, xzr               // gpr_state (unused)
    mov x1, #0                // status = 0
    mov x8, #15               // syscall number (exit)
    svc #0

    // Should never reach here
    b .

.section .rodata
msg: .ascii "Hello from userland!\n"
