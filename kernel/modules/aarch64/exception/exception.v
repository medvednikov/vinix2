@[has_globals]
module exception

import aarch64.cpu
import aarch64.cpu.local as cpulocal
import aarch64.uart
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
	uart.puts(c'FATAL EXCEPTION: ec=0x')
	uart_put_hex(ec)
	uart.puts(c' esr=0x')
	uart_put_hex(esr)
	uart.puts(c' far=0x')
	uart_put_hex(far)
	uart.puts(c' pc=0x')
	uart_put_hex(gpr_state.pc)
	uart.puts(c'\n')
	uart.puts(c'  x0=0x')
	uart_put_hex(gpr_state.x0)
	uart.puts(c'  x1=0x')
	uart_put_hex(gpr_state.x1)
	uart.puts(c'  x2=0x')
	uart_put_hex(gpr_state.x2)
	uart.puts(c'\n')
	uart.puts(c'  x3=0x')
	uart_put_hex(gpr_state.x3)
	uart.puts(c'  x4=0x')
	uart_put_hex(gpr_state.x4)
	uart.puts(c'  x5=0x')
	uart_put_hex(gpr_state.x5)
	uart.puts(c'\n')
	uart.puts(c'  lr=0x')
	uart_put_hex(gpr_state.x30)
	uart.puts(c'  sp=0x')
	uart_put_hex(gpr_state.sp)
	uart.puts(c'\n')
	// If crash is at unrelocated PLT[0] of fbdev_drv.so (file vaddr 0x13880),
	// compute library base from LR and dump .got.plt entries.
	// LR points to return address (bl insn + 4). bl is at file vaddr 0x12878,
	// so return addr at file vaddr 0x1287c. base = LR - 0x1287c.
	if gpr_state.pc == 0x13880 {
		base := gpr_state.x30 - u64(0x1287c)
		uart.puts(c'fbdev_drv.so base=0x')
		uart_put_hex(base)
		uart.puts(c'\n')
		// .got.plt starts at file vaddr 0x340b8, first 3 entries are reserved
		// JUMP_SLOT entries start at 0x340d0
		// xf86AddDriver is at offset 0x34120
		uart.puts(c'GOT entries (reading user-space via TTBR0):\n')
		for gi := u64(0); gi < 16; gi++ {
			got_addr := base + u64(0x340d0) + gi * 8
			val := unsafe { *&u64(got_addr) }
			uart.puts(c'  GOT[')
			uart_put_hex(gi)
			uart.puts(c'] @ 0x')
			uart_put_hex(got_addr)
			uart.puts(c' = 0x')
			uart_put_hex(val)
			uart.puts(c'\n')
		}
	}
	for {}
}

fn uart_put_hex(val u64) {
	hex := c'0123456789abcdef'
	mut buf := [17]u8{}
	mut i := 16
	buf[i] = 0
	mut v := val
	if v == 0 {
		uart.putc(u8(`0`))
		return
	}
	for v > 0 && i > 0 {
		i--
		buf[i] = u8(unsafe { hex[v & 0xf] })
		v >>= 4
	}
	for i < 16 {
		uart.putc(buf[i])
		i++
	}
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
