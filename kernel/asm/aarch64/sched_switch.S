// sched_switch_context(gpr_state *GPRState)
// Restores ARM64 GPR state from the GPRState struct and returns via eret.
// GPRState layout: x0(0) x1(8) .. x28(224) x29(232) x30(240) sp(248) pc(256) pstate(264)
// Called with x0 = pointer to GPRState. Does NOT return.

.global sched_switch_context
sched_switch_context:
    // x0 holds the GPRState pointer

    // Restore ELR_EL1 (return PC) and SPSR_EL1 first, before touching SP
    ldr x1, [x0, #256]
    msr elr_el1, x1
    ldr x1, [x0, #264]
    msr spsr_el1, x1

    // Restore stack pointer.
    // NOTE: We write SP_EL0 only for user threads (SPSR.M == EL0t).
    // Under HVF, `msr SP_EL0` hangs, so for now we only set SP_EL1
    // (kernel threads use EL1h mode).
    ldr x1, [x0, #248]
    mov sp, x1

    // Restore general purpose registers
    ldp x2, x3, [x0, #16]
    ldp x4, x5, [x0, #32]
    ldp x6, x7, [x0, #48]
    ldp x8, x9, [x0, #64]
    ldp x10, x11, [x0, #80]
    ldp x12, x13, [x0, #96]
    ldp x14, x15, [x0, #112]
    ldp x16, x17, [x0, #128]
    ldp x18, x19, [x0, #144]
    ldp x20, x21, [x0, #160]
    ldp x22, x23, [x0, #176]
    ldp x24, x25, [x0, #192]
    ldp x26, x27, [x0, #208]
    ldr x28, [x0, #224]
    ldr x29, [x0, #232]
    ldr x30, [x0, #240]

    // Restore x0 and x1 last (x0 is the pointer itself)
    ldp x0, x1, [x0, #0]

    isb
    eret
