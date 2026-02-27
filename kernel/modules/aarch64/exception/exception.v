@[has_globals]
module exception

import aarch64.cpu
import aarch64.cpu.local as cpulocal
import lib
import memory.mmap

fn C.exception_vectors()

pub fn initialise() {
	irq_dispatch_fn = default_irq_dispatch
	cpu.write_vbar_el1(u64(voidptr(C.exception_vectors)))
	cpu.isb()
}

// Called from vectors.S for synchronous exceptions
@[export: 'exception__sync_handler']
pub fn sync_handler(esr u64, far u64, gpr_state &cpulocal.GPRState) {
	ec := (esr >> 26) & 0x3f // Exception Class

	match ec {
		0x20, 0x21 { // Instruction Abort from lower/same EL
			mmap.pf_handler(gpr_state) or { fault_handler(ec, esr, far, gpr_state) }
		}
		0x24, 0x25 { // Data Abort from lower/same EL
			mmap.pf_handler(gpr_state) or { fault_handler(ec, esr, far, gpr_state) }
		}
		0x15 { // SVC from AArch64 (syscall)
			// Handled separately
		}
		0x07 { // SVE/SIMD/FP trap
			fault_handler(ec, esr, far, gpr_state)
		}
		else {
			fault_handler(ec, esr, far, gpr_state)
		}
	}
}

fn fault_handler(ec u64, esr u64, far u64, gpr_state &cpulocal.GPRState) {
	C.printf(c'FATAL: Exception class 0x%llx, ESR=0x%llx FAR=0x%llx PC=0x%llx\n',
		ec, esr, far, gpr_state.pc)
	lib.kpanic(gpr_state, c'Unhandled exception')
}

// Called from vectors.S for IRQ exceptions
@[export: 'exception__irq_handler']
pub fn irq_handler(gpr_state &cpulocal.GPRState) {
	irq_dispatch(gpr_state)
}

__global (
	irq_dispatch_fn fn (voidptr)
)

fn default_irq_dispatch(_ voidptr) {
	C.printf(c'IRQ received but no dispatch handler registered\n')
}

pub fn irq_dispatch(gpr_state &cpulocal.GPRState) {
	irq_dispatch_fn(voidptr(gpr_state))
}

pub fn register_irq_dispatch(handler fn (voidptr)) {
	irq_dispatch_fn = handler
}
