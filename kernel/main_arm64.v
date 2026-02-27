@[has_globals]
module main

import memory
import term
import lib.stubs
import aarch64.exception
import aarch64.aic
import aarch64.timer
import aarch64.smp
import aarch64.pmgr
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
	term.framebuffer_init()

	socket.initialise()
	pipe.initialise()
	futex.initialise()
	fs.initialise()

	fs.mount(vfs_root, '', '/', 'tmpfs') or {}
	fs.create(vfs_root, '/dev', 0o644 | stat.ifdir) or {}
	fs.mount(vfs_root, '', '/dev', 'devtmpfs') or {}

	initramfs.initialise()

	println('aarch64: Kernel initialisation complete')
	println('aarch64: Device drivers and userland not yet ported')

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

	// Call Vinit to initialise the runtime
	C._vinit(0, 0)

	// Set up exception vectors (replaces x86 GDT/IDT/ISR)
	exception.initialise()

	// Init terminal
	term.initialise()

	_ = stubs.toupper(0)

	memory.vmm_init()

	// Parse device tree (replaces ACPI on Apple Silicon)
	if dtb_req.response != unsafe { nil } {
		dtb_addr := dtb_req.response.dtb_addr
		if devicetree.parse(voidptr(dtb_addr)) {
			println('devicetree: FDT parsed successfully')
		} else {
			println('devicetree: Failed to parse FDT')
		}
	} else {
		println('WARNING: No device tree blob from bootloader')
	}

	// Apple Interrupt Controller
	aic.initialise(get_dt_base('apple,aic2', 0x23B100000))

	// ARM Generic Timer
	timer.initialise()

	// Apple Power Manager
	pmgr_addr := get_dt_base('apple,pmgr', 0)
	if pmgr_addr != 0 {
		pmgr.initialise(pmgr_addr)
	}

	// PCI (Apple PCIe via ECAM)
	pci.initialise()

	// SMP (spin-table on Apple Silicon)
	smp.initialise()

	sched.initialise()

	spawn kmain_thread()

	sched.await()
}
