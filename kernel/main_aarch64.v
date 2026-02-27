@[has_globals]
module main

import lib.stubs
import memory
import term
import aarch64.cpu
import aarch64.cpu.local as cpulocal
import aarch64.cpu.initialisation as cpuinit
import aarch64.exception
import aarch64.aic
import aarch64.timer
import aarch64.pmgr
import aarch64.smp
import aarch64.pcie
import devicetree
import gpu.agx.driver as agx_driver
import gpu.dcp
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
import syscall.table
import socket
import time
import limine

#include <symbols.h>

fn C.text_start()
fn C.text_end()
fn C.rodata_start()
fn C.rodata_end()
fn C.data_start()
fn C.data_end()

@[_linker_section: '.requests']
@[cinit]
__global (
	volatile limine_base_revision = limine.LimineBaseRevision{
		revision: 2
	}
)

@[_linker_section: '.requests']
@[cinit]
__global (
	volatile dtb_req = limine.LimineDTBRequest{
		response: unsafe { nil }
	}
)

fn C._vinit(argc int, argv voidptr)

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

	// GPU and DCP initialization
	agx_driver.initialise()
	// DCP display init is handled via the device tree by agx_driver

	userland.start_program(false, vfs_root, '/sbin/init', ['/sbin/init'], [], '/dev/console',
		'/dev/console', '/dev/console') or { panic('Could not start init process') }

	sched.dequeue_and_die()
}

pub fn main() {
	kmain()
}

pub fn kmain() {
	// Ensure the base revision is supported.
	if limine_base_revision.revision != 0 {
		for {}
	}

	// Initialize the memory allocator.
	memory.pmm_init()

	// Call Vinit to initialise the runtime
	C._vinit(0, 0)

	// Initialize exception vectors
	exception.initialise()

	// Init terminal
	term.initialise()
	serial.early_initialise()

	// Dummy call to avoid V warning about unused stubs module
	_ := stubs.toupper(0)

	memory.vmm_init()

	// Parse device tree (provided by m1n1/U-Boot via Limine)
	if dtb_req.response != unsafe { nil } {
		devicetree.parse(u64(dtb_req.response.dtb_addr))
		println('dt: Device tree parsed successfully')
	} else {
		panic('Device tree bootloader response missing')
	}

	// Initialize Apple Interrupt Controller from device tree
	aic_node := devicetree.find_compatible('apple,aic2') or {
		panic('dt: Could not find AIC node')
	}
	aic_reg := devicetree.get_reg(aic_node) or { panic('dt: AIC has no reg property') }
	aic.initialise(aic_reg[0])

	// Initialize timer
	timer.initialise()

	// Initialize power manager from device tree
	pmgr_node := devicetree.find_compatible('apple,pmgr') or {
		panic('dt: Could not find PMGR node')
	}
	pmgr_reg := devicetree.get_reg(pmgr_node) or { panic('dt: PMGR has no reg property') }
	pmgr.initialise(pmgr_reg[0])

	// Initialize PCIe from device tree
	pcie_node := devicetree.find_compatible('apple,pcie') or {
		println('dt: No PCIe controller found (non-fatal)')
		unsafe { nil }
	}
	if pcie_node != unsafe { nil } {
		pcie_reg := devicetree.get_reg(pcie_node) or { []u64{} }
		if pcie_reg.len >= 2 {
			pcie.initialise(pcie_reg[0])
			pci.initialise()
		}
	}

	// SMP initialization
	smp.initialise()

	time.initialise()

	sched.initialise()

	spawn kmain_thread()

	sched.await()
}
