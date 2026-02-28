// AArch64 exception vector table for Vinix kernel
// Each vector entry is 128 bytes (0x80), table is 2048 bytes (0x800)
// 4 groups: Current EL SP0, Current EL SPx, Lower EL AArch64, Lower EL AArch32
//
// IMPORTANT: Each 0x80-byte entry contains ONLY a branch to the actual handler.
// The full handlers (save/restore + call) are placed AFTER the vector table.

.section .text

// Size of saved register frame (x0-x30 + sp + pc + pstate = 34 * 8 = 272, aligned to 288)
.equ FRAME_SIZE, 288

.macro SAVE_REGS
    // Make room on stack
    sub sp, sp, #FRAME_SIZE

    // Save x0-x29
    stp x0, x1, [sp, #0]
    stp x2, x3, [sp, #16]
    stp x4, x5, [sp, #32]
    stp x6, x7, [sp, #48]
    stp x8, x9, [sp, #64]
    stp x10, x11, [sp, #80]
    stp x12, x13, [sp, #96]
    stp x14, x15, [sp, #112]
    stp x16, x17, [sp, #128]
    stp x18, x19, [sp, #144]
    stp x20, x21, [sp, #160]
    stp x22, x23, [sp, #176]
    stp x24, x25, [sp, #192]
    stp x26, x27, [sp, #208]
    stp x28, x29, [sp, #224]

    // Save x30 (LR)
    str x30, [sp, #240]

    // Save SP (the original SP before we decremented)
    add x0, sp, #FRAME_SIZE
    str x0, [sp, #248]

    // Save ELR_EL1 (return address / PC)
    mrs x0, elr_el1
    str x0, [sp, #256]

    // Save SPSR_EL1 (saved program status)
    mrs x0, spsr_el1
    str x0, [sp, #264]
.endm

.macro RESTORE_REGS
    // Restore SPSR_EL1
    ldr x0, [sp, #264]
    msr spsr_el1, x0

    // Restore ELR_EL1
    ldr x0, [sp, #256]
    msr elr_el1, x0

    // Restore x30 (LR)
    ldr x30, [sp, #240]

    // Restore x0-x29
    ldp x28, x29, [sp, #224]
    ldp x26, x27, [sp, #208]
    ldp x24, x25, [sp, #192]
    ldp x22, x23, [sp, #176]
    ldp x20, x21, [sp, #160]
    ldp x18, x19, [sp, #144]
    ldp x16, x17, [sp, #128]
    ldp x14, x15, [sp, #112]
    ldp x12, x13, [sp, #96]
    ldp x10, x11, [sp, #80]
    ldp x8, x9, [sp, #64]
    ldp x6, x7, [sp, #48]
    ldp x4, x5, [sp, #32]
    ldp x2, x3, [sp, #16]
    ldp x0, x1, [sp, #0]

    // Restore stack pointer
    add sp, sp, #FRAME_SIZE

    eret
.endm

// =============================================================================
// Exception Vector Table
// Must be aligned to 0x800 (2048 bytes)
// Each entry is exactly 0x80 bytes -- contains ONLY a branch to the handler.
// =============================================================================

.global exception_vectors
.balign 0x800
exception_vectors:

// --- Current EL with SP_EL0 (not used in kernel, we use SP_ELx) ---
.balign 0x80    // 0x000: Synchronous
    b .
.balign 0x80    // 0x080: IRQ
    b .
.balign 0x80    // 0x100: FIQ
    b .
.balign 0x80    // 0x180: SError
    b .

// --- Current EL with SP_ELx (kernel exceptions) ---
.balign 0x80    // 0x200: Synchronous
    b handle_spx_sync
.balign 0x80    // 0x280: IRQ
    b handle_spx_irq
.balign 0x80    // 0x300: FIQ
    b handle_spx_fiq
.balign 0x80    // 0x380: SError
    b handle_spx_serror

// --- Lower EL using AArch64 (userspace exceptions) ---
.balign 0x80    // 0x400: Synchronous
    b handle_lower64_sync
.balign 0x80    // 0x480: IRQ
    b handle_lower64_irq
.balign 0x80    // 0x500: FIQ
    b handle_lower64_fiq
.balign 0x80    // 0x580: SError
    b handle_lower64_serror

// --- Lower EL using AArch32 (not supported) ---
.balign 0x80    // 0x600: Synchronous
    b .
.balign 0x80    // 0x680: IRQ
    b .
.balign 0x80    // 0x700: FIQ
    b .
.balign 0x80    // 0x780: SError
    b .

// =============================================================================
// Out-of-line exception handlers (no size constraint)
// =============================================================================

handle_spx_sync:
    SAVE_REGS
    mrs x0, esr_el1        // arg0: ESR
    mrs x1, far_el1        // arg1: FAR
    mov x2, sp             // arg2: pointer to GPRState on stack
    bl exception__sync_handler
    RESTORE_REGS

handle_spx_irq:
    SAVE_REGS
    mov x0, sp             // arg0: pointer to GPRState on stack
    bl exception__irq_handler
    RESTORE_REGS

handle_spx_fiq:
    SAVE_REGS
    mov x0, sp             // arg0: pointer to GPRState on stack
    bl exception__irq_handler
    RESTORE_REGS

handle_spx_serror:
    SAVE_REGS
    mrs x0, esr_el1
    mrs x1, far_el1
    mov x2, sp
    bl exception__sync_handler
    RESTORE_REGS

handle_lower64_sync:
    SAVE_REGS
    mrs x0, esr_el1
    mrs x1, far_el1
    mov x2, sp
    bl exception__sync_handler
    RESTORE_REGS

handle_lower64_irq:
    SAVE_REGS
    mov x0, sp
    bl exception__irq_handler
    RESTORE_REGS

handle_lower64_fiq:
    SAVE_REGS
    mov x0, sp
    bl exception__irq_handler
    RESTORE_REGS

handle_lower64_serror:
    SAVE_REGS
    mrs x0, esr_el1
    mrs x1, far_el1
    mov x2, sp
    bl exception__sync_handler
    RESTORE_REGS

.section .note.GNU-stack,"",%progbits
