module klock

// AArch64 spinlock implementation using WFE for power-efficient spinning.
// This file provides the same API as klock_amd64.v but for ARM64.
// The build system selects between this and the x86 version.

import katomic
import aarch64.cpu

pub struct Lock {
pub mut:
	l    bool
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
	katomic.store(mut &l.l, false)
	// Send event to wake up any WFE-spinning CPUs
	asm volatile aarch64 {
		sev
		; ; ; memory
	}
	cpu.interrupt_toggle(l.ints)
}

pub fn (mut l Lock) test_and_acquire() bool {
	ints := cpu.interrupt_toggle(false)

	ret := katomic.cas(mut &l.l, false, true)
	if ret == true {
		l.ints = ints
	} else {
		cpu.interrupt_toggle(ints)
	}

	return ret
}
