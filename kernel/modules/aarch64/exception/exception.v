@[has_globals]
module exception

import aarch64.cpu
import aarch64.cpu.local as cpulocal
import event
import event.eventstruct
import katomic
import lib
import userland
import proc
import memory.mmap

__global (
	irq_events [1024]eventstruct.Event
)

fn C.exception_vectors()

pub fn initialise() {
	cpu.write_vbar_el1(u64(voidptr(C.exception_vectors)))
	cpu.isb()
}

// Called from vectors.S for synchronous exceptions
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
	// Check if fault was from userspace (EL0) by looking at SPSR.M[3:0]
	if gpr_state.pstate & 0xf == 0 { // EL0
		mut signal := u8(0)

		match ec {
			0x20, 0x21, 0x24, 0x25 { // Abort
				signal = userland.sigsegv
			}
			else {
				C.printf(c'FATAL: Exception class 0x%llx at EL0, ESR=0x%llx FAR=0x%llx PC=0x%llx\n',
					ec, esr, far, gpr_state.pc)
				lib.kpanic(gpr_state, c'Unhandled exception from EL0')
			}
		}

		userland.sendsig(proc.current_thread(), signal)
		userland.syscall_exit(unsafe { nil }, 128 + signal)
	} else {
		C.printf(c'FATAL: Exception class 0x%llx at EL1, ESR=0x%llx FAR=0x%llx PC=0x%llx\n',
			ec, esr, far, gpr_state.pc)
		lib.kpanic(gpr_state, c'Unhandled exception from EL1')
	}
}

// Called from vectors.S for IRQ exceptions
pub fn irq_handler(gpr_state &cpulocal.GPRState) {
	// The AIC driver will handle reading the event register and dispatching
	// This is a hook point for the AIC to call into
	irq_dispatch(gpr_state)
}

__global (
	irq_dispatch_fn fn (&cpulocal.GPRState) = default_irq_dispatch
)

fn default_irq_dispatch(_ &cpulocal.GPRState) {
	C.printf(c'IRQ received but no dispatch handler registered\n')
}

pub fn irq_dispatch(gpr_state &cpulocal.GPRState) {
	irq_dispatch_fn(gpr_state)
}

pub fn register_irq_dispatch(handler fn (&cpulocal.GPRState)) {
	irq_dispatch_fn = handler
}
