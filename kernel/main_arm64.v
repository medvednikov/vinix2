@[has_globals]
module main

import memory
import term
import lib.stubs
import aarch64.cpu
import aarch64.cpu.local as cpulocal
import aarch64.exception
import aarch64.aic
import aarch64.gic
import aarch64.timer
import aarch64.smp
import aarch64.pmgr
import aarch64.uart
import aarch64.kio
import devicetree
import initramfs
import fs
import sched
import stat
import pipe
import futex
import pci
import socket
import limine

@[_linker_section: '.requests']
@[cinit]
__global (
	volatile dtb_req = limine.LimineDTBRequest{
		response: unsafe { nil }
	}
)

fn kmain_thread() {
	uart.puts(c'kmain_thread: started\n')

	term.framebuffer_init()
	uart.puts(c'kmain_thread: framebuffer done\n')

	socket.initialise()
	uart.puts(c'kmain_thread: socket done\n')
	pipe.initialise()
	uart.puts(c'kmain_thread: pipe done\n')
	futex.initialise()
	uart.puts(c'kmain_thread: futex done\n')
	fs.initialise()
	uart.puts(c'kmain_thread: fs done\n')

	fs.mount(vfs_root, '', '/', 'tmpfs') or {}
	uart.puts(c'kmain_thread: root mount done\n')
	fs.create(vfs_root, '/dev', 0o644 | stat.ifdir) or {}
	fs.mount(vfs_root, '', '/dev', 'devtmpfs') or {}
	uart.puts(c'kmain_thread: devtmpfs done\n')

	initramfs.initialise()
	uart.puts(c'kmain_thread: initramfs done\n')

	uart.puts(c'\n*** aarch64: Kernel initialisation complete ***\n')
	uart.puts(c'*** aarch64: Device drivers and userland not yet ported ***\n')

	sched.dequeue_and_die()
}

fn get_dt_base(compat string, default_base u64) u64 {
	node := devicetree.find_compatible(compat) or { return default_base }
	regs := devicetree.get_reg(node) or { return default_base }
	if regs.len >= 2 {
		return regs[0]
	}
	return default_base
}

fn kmain() {
	// Ensure the base revision is supported.
	if limine_base_revision.revision != 0 {
		for {}
	}

	// Initialize the memory allocator.
	memory.pmm_init()

	// Init PL011 UART for serial debug (QEMU virt: 0x09000000)
	uart.initialise(memory.get_hhdm_offset() + 0x09000000)
	uart.puts(c'\n=== Vinix aarch64 booting ===\n')

	// Call Vinit to initialise the runtime
	C._vinit(0, 0)
	uart.puts(c'vinit done\n')

	// Set up exception vectors (replaces x86 GDT/IDT/ISR)
	exception.initialise()
	uart.puts(c'exceptions done\n')

	// Init terminal
	term.initialise()
	uart.puts(c'term done\n')

	_ = stubs.toupper(0)

	memory.vmm_init()
	uart.puts(c'vmm done\n')

	// Parse device tree (replaces ACPI on Apple Silicon)
	uart.puts(c'parsing device tree...\n')
	mut have_dt := false
	if dtb_req.response != unsafe { nil } {
		dtb_addr := dtb_req.response.dtb_addr
		uart.puts(c'dtb response present\n')
		if devicetree.parse(voidptr(dtb_addr)) {
			uart.puts(c'devicetree: FDT parsed OK\n')
			have_dt = true
		} else {
			uart.puts(c'devicetree: FDT parse FAILED\n')
		}
	} else {
		uart.puts(c'WARNING: No device tree blob\n')
	}

	// Apple-specific hardware init (only with device tree / Apple Silicon)
	if have_dt {
		// Apple Interrupt Controller
		aic_phys := get_dt_base('apple,aic2', 0)
		if aic_phys != 0 {
			uart.puts(c'init aic...\n')
			aic.initialise(aic_phys)
			uart.puts(c'aic done\n')
		}

		// Apple Power Manager
		pmgr_addr := get_dt_base('apple,pmgr', 0)
		if pmgr_addr != 0 {
			uart.puts(c'init pmgr...\n')
			pmgr.initialise(pmgr_addr)
			uart.puts(c'pmgr done\n')
		}
	} else {
		uart.puts(c'skipping Apple-specific HW init (no device tree)\n')
	}

	// ARM Generic Timer (works on both QEMU virt and Apple Silicon)
	uart.puts(c'init timer...\n')
	timer.initialise()
	uart.puts(c'timer done\n')

	// Test: MMIO read from UART address using kio (Device memory)
	uart.puts(c'testing MMIO read via kio...\n')
	uart_test_addr := memory.get_hhdm_offset() + u64(0x09000018) // UARTFR (flags register)
	uart_fr := kio.mmin32(unsafe { &u32(uart_test_addr) })
	uart.puts(c'UART FR=0x')
	// Print hex manually
	{
		hex := c'0123456789abcdef'
		mut v := u64(uart_fr)
		mut buf := [9]u8{}
		for i := 7; i >= 0; i-- {
			buf[i] = u8(unsafe { hex[v & 0xf] })
			v >>= 4
		}
		buf[8] = 0
		for i := 0; i < 8; i++ {
			uart.putc(buf[i])
		}
	}
	uart.putc(u8(`\n`))

	// Interrupt controller: GIC for QEMU virt, AIC for Apple Silicon
	if !have_dt {
		uart.puts(c'init gic (QEMU virt)...\n')
		gic.initialise(memory.get_hhdm_offset())
		uart.puts(c'gic done\n')
	}

	// PCI (requires ECAM base from device tree)
	if have_dt {
		uart.puts(c'init pci...\n')
		pci.initialise()
		uart.puts(c'pci done\n')
	} else {
		uart.puts(c'skipping PCI (no ECAM base)\n')
	}

	// SMP (requires spin-table addresses from device tree)
	if have_dt {
		uart.puts(c'init smp...\n')
		smp.initialise()
		uart.puts(c'smp done\n')
	} else {
		uart.puts(c'skipping SMP (no device tree)\n')
		// Bootstrap CPU 0 manually (normally done by SMP init)
		uart.puts(c'bootstrapping CPU 0...\n')
		mut cpu_local := unsafe { &cpulocal.Local(memory.malloc(sizeof(cpulocal.Local))) }
		cpu_local.cpu_number = 0
		cpu_local.timer_freq = cpu.read_cntfrq_el0()
		cpu_locals << cpu_local
		cpu.write_tpidr_el1(0)
		cpu.init_fpu_globals()
		uart.puts(c'CPU 0 bootstrap done\n')
	}

	uart.puts(c'init sched...\n')
	sched.initialise()
	// Wire scheduler's timer handler to the interrupt controller
	gic.set_timer_handler(sched.get_timer_handler())
	uart.puts(c'sched done\n')

	// Test SGI before spawning (with interrupts disabled)
	gic.test_sgi()

	uart.puts(c'spawning kmain_thread via scheduler...\n')
	spawn kmain_thread()
	uart.puts(c'spawn done, calling await...\n')

	sched.await()
}
