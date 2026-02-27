@[has_globals]
module main

import memory
import term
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
import dev.console
import userland
import pipe
import futex
import pci
import dev.fbdev
import dev.fbdev.simple
import dev.serial
import dev.streams
import dev.random
import dev.nvme
import syscall.table
import socket
import time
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

	table.init_syscall_table()
	socket.initialise()
	pipe.initialise()
	futex.initialise()
	fs.initialise()

	fs.mount(vfs_root, '', '/', 'tmpfs') or {}
	fs.create(vfs_root, '/dev', 0o644 | stat.ifdir) or {}
	fs.mount(vfs_root, '', '/dev', 'devtmpfs') or {}

	initramfs.initialise()

	streams.initialise()
	random.initialise()
	fbdev.initialise()
	fbdev.register_driver(simple.get_driver())
	console.initialise()
	serial.initialise()

	$if !prod {
		nvme.initialise()
	}

	// TODO: GPU and DCP initialisation
	// gpu_agx.initialise()
	// dcp.initialise()

	userland.start_program(false, vfs_root, '/sbin/init', ['/sbin/init'], [], '/dev/console',
		'/dev/console', '/dev/console') or { panic('Could not start init process') }

	sched.dequeue_and_die()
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
	serial.early_initialise()

	_ := stubs.toupper(0)

	memory.vmm_init()

	// Parse device tree (replaces ACPI on Apple Silicon)
	if dtb_req.response != unsafe { nil } {
		dtb_addr := u64(dtb_req.response.dtb_addr)
		devicetree.parse(dtb_addr) or {
			println('devicetree: Failed to parse FDT')
		}
		println('devicetree: FDT parsed successfully')
	} else {
		println('WARNING: No device tree blob from bootloader')
	}

	// Apple Interrupt Controller
	aic.initialise()

	// ARM Generic Timer
	timer.initialise()

	// Apple Power Manager
	pmgr.initialise()

	// PCI (Apple PCIe via ECAM)
	pci.initialise()

	// SMP (spin-table on Apple Silicon)
	smp.initialise()

	time.initialise()

	sched.initialise()

	spawn kmain_thread()

	sched.await()
}
