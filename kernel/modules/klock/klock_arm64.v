module klock

// AArch64 spinlock implementation using WFE for power-efficient spinning.
// This file provides the same API as klock_amd64.v but for ARM64.
// The build system selects between this and the x86 version.

import katomic
import aarch64.cpu

pub struct Lock {
pub mut:
	l    u32  // Must be u32 (not bool) -- ARM64 atomics (CAS/STLR) operate on
	          // 32-bit minimum, and would corrupt adjacent fields if used on a
	          // 1-byte bool.
	ints bool
}

pub fn (mut l Lock) acquire() {
	for {
		if l.test_and_acquire() == true {
			return
		}
		asm volatile aarch64 {
			wfe
			; ; ; memory
		}
	}
}

pub fn (mut l Lock) release() {
	katomic.store(mut &l.l, u32(0))
	// Send event to wake up any WFE-spinning CPUs
	asm volatile aarch64 {
		sev
		; ; ; memory
	}
	cpu.interrupt_toggle(l.ints)
}

pub fn (mut l Lock) test_and_acquire() bool {
	ints := cpu.interrupt_toggle(false)

	ret := katomic.cas(mut &l.l, u32(0), u32(1))
	if ret == true {
		l.ints = ints
	} else {
		cpu.interrupt_toggle(ints)
	}

	return ret
}
