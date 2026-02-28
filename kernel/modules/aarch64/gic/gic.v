@[has_globals]
module gic

// GICv3 driver for QEMU virt machine with HVF (Apple platform vGIC).
//
// With QEMU 10.x + HVF on macOS, the GIC is managed by Apple's
// Hypervisor.framework vGIC. GICD/GICR MMIO is NOT accessible from
// the guest (reads hang). Instead, HVF pre-configures the distributor
// and redistributor, and the guest only needs to set up the CPU
// interface via ICC system registers.
//
// For bare-metal Apple Silicon (AIC), see the aic module instead.

import aarch64.cpu
import aarch64.exception
import aarch64.uart

// Interrupt IDs
const intid_timer = u32(27)      // EL1 Virtual Timer PPI (INTID 27)
const intid_spurious = u32(1023)

__global (
	gic_timer_callback fn (voidptr)
)

// ── ICC system register access ──

fn read_icc_iar1() u32 {
	mut val := u64(0)
	asm volatile aarch64 {
		mrs val, icc_iar1_el1
		; =r (val)
		; ; memory
	}
	return u32(val)
}

fn write_icc_eoir1(intid u32) {
	v := u64(intid)
	asm volatile aarch64 {
		msr icc_eoir1_el1, v
		; ; r (v)
		; memory
	}
}

fn read_icc_sre() u64 {
	mut val := u64(0)
	asm volatile aarch64 {
		mrs val, icc_sre_el1
		; =r (val)
	}
	return val
}

fn write_icc_sre(v u64) {
	asm volatile aarch64 {
		msr icc_sre_el1, v
		isb
		; ; r (v)
		; memory
	}
}

fn write_icc_pmr(v u64) {
	asm volatile aarch64 {
		msr icc_pmr_el1, v
		; ; r (v)
		; memory
	}
}

fn write_icc_bpr1(v u64) {
	asm volatile aarch64 {
		msr icc_bpr1_el1, v
		; ; r (v)
		; memory
	}
}

fn write_icc_ctlr(v u64) {
	asm volatile aarch64 {
		msr icc_ctlr_el1, v
		; ; r (v)
		; memory
	}
}

fn write_icc_igrpen1(v u64) {
	asm volatile aarch64 {
		msr icc_igrpen1_el1, v
		; ; r (v)
		; memory
	}
}

// ── Diagnostic helpers ──

fn gic_put_hex(val u64) {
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

fn read_icc_pmr() u64 {
	mut val := u64(0)
	asm volatile aarch64 {
		mrs val, icc_pmr_el1
		; =r (val)
		; ; memory
	}
	return val
}

fn read_icc_igrpen1() u64 {
	mut val := u64(0)
	asm volatile aarch64 {
		mrs val, icc_igrpen1_el1
		; =r (val)
		; ; memory
	}
	return val
}

fn read_icc_ctlr() u64 {
	mut val := u64(0)
	asm volatile aarch64 {
		mrs val, icc_ctlr_el1
		; =r (val)
		; ; memory
	}
	return val
}

fn read_icc_hppir1() u32 {
	mut val := u64(0)
	asm volatile aarch64 {
		mrs val, icc_hppir1_el1
		; =r (val)
		; ; memory
	}
	return u32(val)
}

// Generate a self-targeted SGI (software-generated interrupt)
fn send_sgi1_self(intid u32) {
	// ICC_SGI1R_EL1: bits 27:24 = INTID, bits 15:0 = target list
	val := u64(intid & 0xf) << 24 | u64(1) << 0 // targetlist bit 0 = CPU 0
	asm volatile aarch64 {
		msr icc_sgi1r_el1, val
		isb
		; ; r (val)
		; memory
	}
}

// ── Public API ──

pub fn initialise(hhdm u64) {
	// With HVF platform vGIC, the distributor and redistributor are
	// pre-configured by the hypervisor. We only need to set up the
	// CPU interface via ICC system registers.

	uart.puts(c'  gic: configuring CPU interface (ICC regs only)...\n')

	// Enable system register access
	write_icc_sre(read_icc_sre() | 0x7) // SRE=1, DFB=1, DIB=1
	cpu.isb()

	sre := read_icc_sre()
	uart.puts(c'  gic: ICC_SRE=0x')
	gic_put_hex(sre)
	uart.putc(u8(`\n`))

	// Set priority mask to accept all priorities
	write_icc_pmr(0xFF)

	// No sub-priority bits
	write_icc_bpr1(0)

	// EOImode=0 (write to EOIR both drops priority and deactivates)
	write_icc_ctlr(0)

	// Enable Group 1 interrupts
	write_icc_igrpen1(1)

	// Also try enabling Group 0 (FIQ) interrupts -- the platform vGIC
	// may route some interrupts as Group 0.
	mut grp0_val := u64(1)
	asm volatile aarch64 {
		msr icc_igrpen0_el1, grp0_val
		; ; r (grp0_val)
		; memory
	}
	cpu.isb()

	// Read back Group 0 enable
	mut grp0_rb := u64(0)
	asm volatile aarch64 {
		mrs grp0_rb, icc_igrpen0_el1
		; =r (grp0_rb)
		; ; memory
	}
	uart.puts(c'  gic: ICC_IGRPEN0=0x')
	gic_put_hex(grp0_rb)
	uart.putc(u8(`\n`))

	// Readback ICC state
	uart.puts(c'  gic: ICC_PMR=0x')
	gic_put_hex(read_icc_pmr())
	uart.puts(c' IGRPEN1=0x')
	gic_put_hex(read_icc_igrpen1())
	uart.puts(c' CTLR=0x')
	gic_put_hex(read_icc_ctlr())
	uart.putc(u8(`\n`))

	// Register as global IRQ dispatch handler
	exception.register_irq_dispatch(gic_dispatch)

	uart.puts(c'  gic: GICv3 init complete (platform vGIC)\n')
}

pub fn set_timer_handler(handler fn (voidptr)) {
	gic_timer_callback = handler
}

// Test: send SGI 0 to self and check if HPPIR1 sees it (call with interrupts disabled)
pub fn test_sgi() {
	uart.puts(c'[gic] sending SGI 0 to self...\n')
	send_sgi1_self(0)
	cpu.isb()

	// Check HPPIR1
	hppir := read_icc_hppir1()
	uart.puts(c'[gic] HPPIR1 after SGI=')
	gic_put_hex(u64(hppir))
	uart.putc(u8(`\n`))

	// Also check Group 0
	mut hppir0 := u64(0)
	asm volatile aarch64 {
		mrs hppir0, icc_hppir0_el1
		; =r (hppir0)
		; ; memory
	}
	uart.puts(c'[gic] HPPIR0 after SGI=')
	gic_put_hex(hppir0)
	uart.putc(u8(`\n`))

	if hppir < 1023 {
		uart.puts(c'[gic] SGI visible in Group 1!\n')
		intid := read_icc_iar1()
		uart.puts(c'[gic] IAR1=')
		gic_put_hex(u64(intid))
		uart.putc(u8(`\n`))
		write_icc_eoir1(intid)
	} else if u32(hppir0) < 1023 {
		uart.puts(c'[gic] SGI visible in Group 0 (FIQ)!\n')
		// ACK via IAR0
		mut iar0_val := u64(0)
		asm volatile aarch64 {
			mrs iar0_val, icc_iar0_el1
			; =r (iar0_val)
			; ; memory
		}
		uart.puts(c'[gic] IAR0=')
		gic_put_hex(iar0_val)
		uart.putc(u8(`\n`))
		eoir0_v := iar0_val
		asm volatile aarch64 {
			msr icc_eoir0_el1, eoir0_v
			; ; r (eoir0_v)
			; memory
		}
	} else {
		uart.puts(c'[gic] SGI NOT visible in either group\n')
	}
}

fn gic_dispatch(gpr_state voidptr) {
	intid := read_icc_iar1()

	uart.puts(c'[gic] IRQ intid=')
	gic_put_hex(u64(intid))
	uart.putc(u8(`\n`))

	if intid >= intid_spurious {
		return
	}

	if intid == intid_timer {
		// Stop virtual timer to clear level-sensitive source before EOI
		cpu.write_cntv_ctl_el0(0x2)
		write_icc_eoir1(intid)

		if gic_timer_callback != unsafe { nil } {
			gic_timer_callback(gpr_state)
		}
		return
	}

	// SGI or other interrupt
	if intid < 16 {
		uart.puts(c'[gic] SGI ')
		gic_put_hex(u64(intid))
		uart.putc(u8(`\n`))
		write_icc_eoir1(intid)
		return
	}

	uart.puts(c'[gic] unknown intid=')
	gic_put_hex(u64(intid))
	uart.putc(u8(`\n`))
	write_icc_eoir1(intid)
}
