@[has_globals]
module exception

import aarch64.cpu
import aarch64.cpu.local as cpulocal
import aarch64.uart
import lib
import memory
import memory.mmap
import proc

fn C.exception_vectors()
fn C.sc_dump_ring()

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

fn dump_reg(name &u8, val u64) {
	uart.puts(name)
	uart.puts(c'=0x')
	uart_put_hex(val)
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
	// Dump ALL registers
	dump_reg(c' x0', gpr_state.x0)
	dump_reg(c'  x1', gpr_state.x1)
	dump_reg(c'  x2', gpr_state.x2)
	dump_reg(c'  x3', gpr_state.x3)
	uart.puts(c'\n')
	dump_reg(c' x4', gpr_state.x4)
	dump_reg(c'  x5', gpr_state.x5)
	dump_reg(c'  x6', gpr_state.x6)
	dump_reg(c'  x7', gpr_state.x7)
	uart.puts(c'\n')
	dump_reg(c' x8', gpr_state.x8)
	dump_reg(c'  x9', gpr_state.x9)
	dump_reg(c'  x10', gpr_state.x10)
	dump_reg(c'  x11', gpr_state.x11)
	uart.puts(c'\n')
	dump_reg(c' x12', gpr_state.x12)
	dump_reg(c'  x13', gpr_state.x13)
	dump_reg(c'  x14', gpr_state.x14)
	dump_reg(c'  x15', gpr_state.x15)
	uart.puts(c'\n')
	dump_reg(c' x16', gpr_state.x16)
	dump_reg(c'  x17', gpr_state.x17)
	dump_reg(c'  x18', gpr_state.x18)
	dump_reg(c'  x19', gpr_state.x19)
	uart.puts(c'\n')
	dump_reg(c' x20', gpr_state.x20)
	dump_reg(c'  x21', gpr_state.x21)
	dump_reg(c'  x22', gpr_state.x22)
	dump_reg(c'  x23', gpr_state.x23)
	uart.puts(c'\n')
	dump_reg(c' x24', gpr_state.x24)
	dump_reg(c'  x25', gpr_state.x25)
	dump_reg(c'  x26', gpr_state.x26)
	dump_reg(c'  x27', gpr_state.x27)
	uart.puts(c'\n')
	dump_reg(c' x28', gpr_state.x28)
	dump_reg(c'  x29', gpr_state.x29)
	dump_reg(c'  x30', gpr_state.x30)
	dump_reg(c'  sp', gpr_state.sp)
	uart.puts(c'\n')

	// For musl a_crash (data abort at NULL from aligned_alloc)
	if ec == 0x24 && gpr_state.pc == 0x40028d80 {
		chunk := gpr_state.x1
		if chunk != 0 {
			// Dump 256 bytes around chunk
			uart.puts(c'\n=== CHUNK MEMORY at 0x')
			uart_put_hex(chunk)
			uart.puts(c' ===\n')
			dump_base := (chunk - 64) & ~u64(7)
			for off := u64(0); off < 256; off += 8 {
				addr := dump_base + off
				uart.puts(c'  ')
				uart_put_hex(addr)
				uart.puts(c': ')
				uart_put_hex(unsafe { *&u64(addr) })
				uart.puts(c'\n')
			}

			// Check for physical page aliasing: walk TTBR0 page table to find
			// ALL virtual addresses mapped to the same physical page as chunk
			mut current_thread := proc.current_thread()
			chunk_phys := current_thread.process.pagemap.virt2phys(chunk & ~u64(0xfff)) or {
				uart.puts(c'  Chunk page not mapped!\n')
				u64(0)
			}
			if chunk_phys != 0 {
				uart.puts(c'\n=== PHYS PAGE ALIASING CHECK for phys=0x')
				uart_put_hex(chunk_phys)
				uart.puts(c' ===\n')
				hh := higher_half
				pt_top := current_thread.process.pagemap.top_level
				mut alias_count := 0
				for l0i := u64(0); l0i < 512; l0i++ {
					l0e := unsafe { *&u64(u64(pt_top) + hh + l0i * 8) }
					if l0e & 1 == 0 {
						continue
					}
					l1_base := l0e & memory.pte_flags_mask
					for l1i := u64(0); l1i < 512; l1i++ {
						l1e := unsafe { *&u64(l1_base + hh + l1i * 8) }
						if l1e & 1 == 0 {
							continue
						}
						l2_base := l1e & memory.pte_flags_mask
						for l2i := u64(0); l2i < 512; l2i++ {
							l2e := unsafe { *&u64(l2_base + hh + l2i * 8) }
							if l2e & 1 == 0 {
								continue
							}
							l3_base := l2e & memory.pte_flags_mask
							for l3i := u64(0); l3i < 512; l3i++ {
								l3e := unsafe { *&u64(l3_base + hh + l3i * 8) }
								if l3e & 1 == 0 {
									continue
								}
								phys := l3e & memory.pte_flags_mask
								if phys == chunk_phys {
									virt := (l0i << 39) | (l1i << 30) | (l2i << 21) | (l3i << 12)
									uart.puts(c'  VIRT=0x')
									uart_put_hex(virt)
									uart.puts(c' PTE=0x')
									uart_put_hex(l3e)
									if virt == (chunk & ~u64(0xfff)) {
										uart.puts(c' (expected)')
									} else {
										uart.puts(c' *** ALIAS! ***')
									}
									uart.puts(c'\n')
									alias_count++
								}
							}
						}
					}
				}
				if alias_count <= 1 {
					uart.puts(c'  No aliasing found (page mapped once)\n')
				} else {
					uart.puts(c'  WARNING: page mapped ')
					uart.put_dec(u64(alias_count))
					uart.puts(c' times!\n')
				}
			}

			// Dump mmap ranges containing this address
			uart.puts(c'\n=== MMAP RANGES for chunk ===\n')
			for ri := u64(0); ri < current_thread.process.pagemap.mmap_ranges.len; ri++ {
				r := unsafe { &mmap.MmapRangeLocal(current_thread.process.pagemap.mmap_ranges[ri]) }
				if chunk >= r.base && chunk < r.base + r.length {
					uart.puts(c'  base=0x')
					uart_put_hex(r.base)
					uart.puts(c' len=0x')
					uart_put_hex(r.length)
					uart.puts(c' prot=')
					uart.put_dec(u64(r.prot))
					uart.puts(c' flags=0x')
					uart_put_hex(u64(r.flags))
					uart.puts(c'\n')
				}
			}
		}
	}
	// Dump syscall ring buffer on any crash
	C.sc_dump_ring()
	// For user-space faults (lower EL), kill the process instead of hanging
	if (ec == 0x20 || ec == 0x24) && segfault_kill_fn != unsafe { nil } {
		uart.puts(c'Killing user process (SEGV)\n')
		segfault_kill_fn(voidptr(gpr_state), 139) // 128 + 11 (SIGSEGV)
		return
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
	segfault_kill_fn fn (voidptr, int)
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

pub fn register_segfault_handler(handler fn (voidptr, int)) {
	segfault_kill_fn = handler
}
