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
import aarch64.virtio_input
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
import gpu.agx.driver as agx_driver
import gpu.dcp
import syscall as _
import syscall.table
import dev.console
import dev.fbdev
import dev.fbdev.simple
import dev.streams
import time
import userland

@[_linker_section: '.requests']
@[cinit]
__global (
	volatile dtb_req = limine.LimineDTBRequest{
		response: unsafe { nil }
	}
)

fn segfault_kill_process(gpr_state voidptr, status int) {
	userland.syscall_exit(gpr_state, status)
}

fn kmain_thread() {
	print('kmain_thread: started\n')

	term.framebuffer_init()
	print('kmain_thread: framebuffer done\n')

	socket.initialise()
	print('kmain_thread: socket done\n')
	pipe.initialise()
	print('kmain_thread: pipe done\n')
	futex.initialise()
	print('kmain_thread: futex done\n')
	fs.initialise()
	print('kmain_thread: fs done\n')

	fs.mount(vfs_root, '', '/', 'tmpfs') or {}
	print('kmain_thread: root mount done\n')
	fs.create(vfs_root, '/dev', 0o644 | stat.ifdir) or {}
	fs.mount(vfs_root, '', '/dev', 'devtmpfs') or {}
	print('kmain_thread: devtmpfs done\n')

	initramfs.initialise()
	print('kmain_thread: initramfs done\n')

	// GPU and display drivers (Apple Silicon only, requires device tree)
	if devicetree.is_available() {
		print('kmain_thread: init GPU driver...\n')
		agx_driver.initialise()
		print('kmain_thread: GPU driver done\n')

		print('kmain_thread: init DCP driver...\n')
		dcp.initialise()
		print('kmain_thread: DCP driver done\n')
	} else {
		print('kmain_thread: skipping GPU/DCP (no device tree)\n')
	}

	table.init_syscall_table()
	print('kmain_thread: syscall table done\n')

	// Register segfault handler so user-space crashes kill the process
	// instead of hanging the kernel
	exception.register_segfault_handler(segfault_kill_process)

	streams.initialise()
	print('kmain_thread: streams done\n')

	fbdev.initialise()
	fbdev.register_driver(simple.get_driver())
	print('kmain_thread: fbdev done\n')

	console.initialise()
	print('kmain_thread: console done\n')

	print('\n*** aarch64: Kernel initialisation complete ***\n')
	print('*** Starting /sbin/init ***\n')

	userland.start_program(false, vfs_root, '/sbin/init', ['/sbin/init'], [],
		'/dev/console', '/dev/console', '/dev/console') or {
		panic('Could not start init process')
	}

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

	_ = stubs.toupper(0)

	memory.vmm_init()
	uart.puts(c'vmm done\n')

	// Init terminal (after vmm_init so page tables are active and framebuffer is mapped)
	term.initialise()
	print('\n=== Vinix aarch64 ===\n')

	// Parse device tree (replaces ACPI on Apple Silicon)
	print('parsing device tree...\n')
	mut have_dt := false
	if dtb_req.response != unsafe { nil } {
		dtb_addr := dtb_req.response.dtb_addr
		print('dtb response present\n')
		if devicetree.parse(voidptr(dtb_addr)) {
			print('devicetree: FDT parsed OK\n')
			have_dt = true
		} else {
			print('devicetree: FDT parse FAILED\n')
		}
	} else {
		print('WARNING: No device tree blob\n')
	}

	// Apple-specific hardware init (only with device tree / Apple Silicon)
	if have_dt {
		// Apple Interrupt Controller
		aic_phys := get_dt_base('apple,aic2', 0)
		if aic_phys != 0 {
			print('init aic...\n')
			aic.initialise(aic_phys)
			print('aic done\n')
		}

		// Apple Power Manager
		pmgr_addr := get_dt_base('apple,pmgr', 0)
		if pmgr_addr != 0 {
			print('init pmgr...\n')
			pmgr.initialise(pmgr_addr)
			print('pmgr done\n')
		}
	} else {
		print('skipping Apple-specific HW init (no device tree)\n')
	}

	// Virtio-input keyboard (QEMU virt with -device virtio-keyboard-device)
	print('init virtio-input...\n')
	virtio_input.initialise(memory.get_hhdm_offset())
	print('virtio-input done\n')

	// ARM Generic Timer (works on both QEMU virt and Apple Silicon)
	print('init timer...\n')
	timer.initialise()
	print('timer done\n')

	// Interrupt controller: GIC for QEMU virt, AIC for Apple Silicon
	if !have_dt {
		print('init gic (QEMU virt)...\n')
		gic.initialise(memory.get_hhdm_offset())
		print('gic done\n')
	}

	// PCI (requires ECAM base from device tree)
	if have_dt {
		print('init pci...\n')
		pci.initialise()
		print('pci done\n')
	} else {
		print('skipping PCI (no ECAM base)\n')
	}

	// SMP (requires spin-table addresses from device tree)
	if have_dt {
		print('init smp...\n')
		smp.initialise()
		print('smp done\n')
	} else {
		print('skipping SMP (no device tree)\n')
		// Bootstrap CPU 0 manually (normally done by SMP init)
		print('bootstrapping CPU 0...\n')
		mut cpu_local := unsafe { &cpulocal.Local(memory.malloc(sizeof(cpulocal.Local))) }
		cpu_local.cpu_number = 0
		cpu_local.timer_freq = cpu.read_cntfrq_el0()
		cpu_locals << cpu_local
		cpu.write_tpidr_el1(0)
		cpu.init_fpu_globals()
		print('CPU 0 bootstrap done\n')
	}

	print('init time...\n')
	time.initialise()
	print('time done\n')

	print('init sched...\n')
	sched.initialise()
	// Wire scheduler's timer handler to the interrupt controller
	gic.set_timer_handler(sched.get_timer_handler())
	print('sched done\n')

	print('spawning kmain_thread via scheduler...\n')
	spawn kmain_thread()
	print('spawn done, calling await...\n')

	sched.await()
}
