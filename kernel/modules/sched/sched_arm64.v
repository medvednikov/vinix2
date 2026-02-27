@[has_globals]
module sched

import aarch64.cpu
import aarch64.cpu.local as cpulocal
import aarch64.timer
import aarch64.exception
import katomic
import proc
import memory
import memory.mmap
import elf
import lib
import errno

pub fn initialise() {
	// Register the scheduler timer handler with the exception subsystem
	exception.register_irq_dispatch(scheduler_timer_handler)

	kernel_process = &proc.Process{
		pagemap: &kernel_pagemap
	}

	println('sched: ARM64 scheduler initialised')
}

fn get_next_thread() &proc.Thread {
	mut cpu_local := cpulocal.current()

	mut orig_i := cpu_local.last_run_queue_index

	if orig_i >= max_running_threads {
		orig_i = 0
	}

	mut index := orig_i + 1

	for {
		if index >= max_running_threads {
			index = 0
		}

		mut t := scheduler_running_queue[index]

		if unsafe { t != 0 } {
			if t.l.test_and_acquire() == true {
				cpu_local.last_run_queue_index = index
				return t
			}
		}

		if index == orig_i {
			break
		}

		index++
	}

	cpu_local.last_run_queue_index = index
	return unsafe { nil }
}

fn scheduler_timer_handler(gpr_state &cpulocal.GPRState) {
	timer.stop()

	mut cpu_local := cpulocal.current()
	katomic.store(mut &cpu_local.is_idle, false)

	mut current_thread := proc.current_thread()
	mut next_thread := get_next_thread()

	if unsafe { current_thread != 0 } {
		current_thread.yield_await.release()

		if unsafe { next_thread == nil } && current_thread.is_in_queue {
			timer.oneshot(current_thread.timeslice)
			return
		}
		unsafe {
			current_thread.gpr_state = *gpr_state
		}
		current_thread.tpidr_el0 = cpu.read_tpidr_el0()
		current_thread.ttbr0 = cpu.read_ttbr0_el1()
		fpu_save(current_thread.fpu_storage)
		katomic.store(mut &current_thread.running_on, u64(-1))
		current_thread.l.release()
	}

	if unsafe { next_thread == nil } {
		cpu.write_tpidr_el1(cpu_local.cpu_number)
		proc.set_current_thread(cpu_local.cpu_number, unsafe { nil })
		katomic.store(mut &cpu_local.is_idle, true)
		kernel_pagemap.switch_to()
		await()
	}

	current_thread = next_thread
	proc.set_current_thread(cpu_local.cpu_number, current_thread)

	cpu.write_tpidr_el0(current_thread.tpidr_el0)

	if cpu.read_ttbr0_el1() != current_thread.ttbr0 {
		cpu.write_ttbr0_el1(current_thread.ttbr0)
		cpu.isb()
		cpu.tlbi_vmalle1()
	}

	fpu_restore(current_thread.fpu_storage)
	katomic.store(mut &current_thread.running_on, cpu_local.cpu_number)

	timer.oneshot(current_thread.timeslice)

	new_gpr_state := &current_thread.gpr_state

	// Restore ARM64 GPR state and return via eret.
	// GPRState layout: x0(0) x1(8) .. x30(240) sp(248) pc(256) pstate(264)
	asm volatile aarch64 {
		mov x28, new_gpr_state
		// Restore system state
		ldr x0, [x28, 248]
		msr sp_el0, x0
		ldr x0, [x28, 256]
		msr elr_el1, x0
		ldr x0, [x28, 264]
		msr spsr_el1, x0
		// Restore general purpose registers
		ldp x2, x3, [x28, 16]
		ldp x4, x5, [x28, 32]
		ldp x6, x7, [x28, 48]
		ldp x8, x9, [x28, 64]
		ldp x10, x11, [x28, 80]
		ldp x12, x13, [x28, 96]
		ldp x14, x15, [x28, 112]
		ldp x16, x17, [x28, 128]
		ldp x18, x19, [x28, 144]
		ldp x20, x21, [x28, 160]
		ldp x22, x23, [x28, 176]
		ldp x24, x25, [x28, 192]
		ldp x26, x27, [x28, 208]
		ldr x29, [x28, 232]
		ldr x30, [x28, 240]
		ldp x0, x1, [x28, 0]
		ldr x28, [x28, 224]
		eret
		; ; rm (new_gpr_state)
		; memory
	}

	for {}
}

pub fn enqueue_thread(_thread &proc.Thread, by_signal bool) bool {
	mut t := unsafe { _thread }

	if t.is_in_queue == true {
		return true
	}

	katomic.store(mut &t.enqueued_by_signal, by_signal)

	for i := u64(0); i < max_running_threads; i++ {
		if katomic.cas[&proc.Thread](mut &scheduler_running_queue[i], unsafe { nil },
			t)
		{
			t.is_in_queue = true

			// Wake any idle CPUs via SEV
			for cpu_entry in cpu_locals {
				if katomic.load(&cpu_entry.is_idle) == true {
					cpu.sev()
					break
				}
			}

			return true
		}
	}

	return false
}

pub fn dequeue_thread(_thread &proc.Thread) bool {
	mut t := unsafe { _thread }

	if t.is_in_queue == false {
		return true
	}

	for i := u64(0); i < max_running_threads; i++ {
		if katomic.cas[&proc.Thread](mut &scheduler_running_queue[i], t, unsafe { nil }) {
			t.is_in_queue = false
			return true
		}
	}

	return false
}

pub fn intercept_thread(_thread &proc.Thread) ? {
	mut t := unsafe { _thread }

	if voidptr(t) == voidptr(proc.current_thread()) {
		return none
	}

	dequeue_thread(t)

	running_on := t.running_on
	if running_on == u64(-1) {
		return
	}

	// On ARM64, send an SGI (software-generated interrupt) to wake the target CPU.
	// For now, use SEV as a simple cross-CPU notification.
	cpu.sev()

	t.l.acquire()
	t.l.release()
}

pub fn yield(save_ctx bool) {
	cpu.interrupt_toggle(false) // disable interrupts

	timer.stop()

	mut cpu_local := cpulocal.current()
	mut current_thread := proc.current_thread()

	if save_ctx == true {
		current_thread.yield_await.acquire()
	}

	// Trigger scheduler via timer
	timer.oneshot(1)

	cpu.interrupt_toggle(true) // enable interrupts

	if save_ctx == true {
		current_thread.yield_await.acquire()
		current_thread.yield_await.release()
	} else {
		for {
			cpu.wfi()
		}
	}
}

pub fn dequeue_and_yield() {
	cpu.interrupt_toggle(false)
	dequeue_thread(proc.current_thread())
	yield(true)
}

@[noreturn]
pub fn dequeue_and_die() {
	cpu.interrupt_toggle(false)
	mut t := proc.current_thread()
	dequeue_thread(t)
	unsafe {
	}
	yield(false)
	for {}
}

pub fn new_kernel_thread(pc voidptr, arg voidptr, autoenqueue bool) &proc.Thread {
	mut stacks := []voidptr{}

	stack_phys := memory.pmm_alloc(stack_size / page_size)
	stacks << stack_phys
	stack := u64(stack_phys) + stack_size + higher_half

	gpr_state := cpulocal.GPRState{
		pc:     u64(pc) // elr_el1 = entry point
		x0:     u64(arg) // first argument in x0
		sp:     stack
		pstate: 0x3c5 // EL1h, DAIF masked
	}

	mut t := &proc.Thread{
		process:     kernel_process
		ttbr0:       u64(kernel_process.pagemap.top_level)
		gpr_state:   gpr_state
		timeslice:   5000
		running_on:  u64(-1)
		stacks:      stacks
		fpu_storage: voidptr(u64(memory.pmm_alloc(lib.div_roundup(fpu_storage_size, page_size))) +
			higher_half)
	}

	unsafe { stacks.free() }

	t.self = voidptr(t)

	if autoenqueue == true {
		enqueue_thread(t, false)
	}

	return t
}

pub fn syscall_new_thread(_ voidptr, pc voidptr, stack u64) (u64, u64) {
	mut current_thread := proc.current_thread()
	mut process := current_thread.process

	C.printf(c'\n\e[32m%s\e[m: new_thread(0x%llx, 0x%llx)\n', process.name.str, pc, stack)
	defer {
		C.printf(c'\e[32m%s\e[m: returning\n', process.name.str)
	}

	mut empty_string_array := []string{}
	defer {
		unsafe { empty_string_array.free() }
	}

	mut new_thread := new_user_thread(process, false, pc, unsafe { nil }, stack, empty_string_array,
		empty_string_array, unsafe { nil }, false) or { return errno.err, errno.get() }

	enqueue_thread(new_thread, false)

	return u64(new_thread.tid), 0
}

pub fn new_user_thread(_process &proc.Process, want_elf bool, pc voidptr, arg voidptr, _stack u64, argv []string, envp []string, auxval &elf.Auxval, autoenqueue bool) ?&proc.Thread {
	mut process := unsafe { _process }

	mut stacks := []voidptr{}
	defer {
		unsafe { stacks.free() }
	}

	mut stack := unsafe { &u64(0) }
	mut stack_vma := u64(0)

	if _stack == 0 {
		stack_phys := memory.pmm_alloc(stack_size / page_size)
		stack = unsafe { &u64(u64(stack_phys) + stack_size + higher_half) }

		stack_vma = process.thread_stack_top
		process.thread_stack_top -= stack_size
		stack_bottom_vma := process.thread_stack_top
		process.thread_stack_top -= page_size

		mmap.map_range(mut process.pagemap, stack_bottom_vma, u64(stack_phys), stack_size,
			mmap.prot_read | mmap.prot_write, mmap.map_anonymous) or { return none }
	} else {
		stack = &u64(voidptr(_stack))
		stack_vma = _stack
	}

	kernel_stack_phys := memory.pmm_alloc(stack_size / page_size)
	stacks << kernel_stack_phys
	kernel_stack := u64(kernel_stack_phys) + stack_size + higher_half

	gpr_state := cpulocal.GPRState{
		pc:     u64(pc)
		x0:     u64(arg)
		sp:     u64(stack_vma)
		pstate: 0x000 // EL0t, no DAIF masking
	}

	mut t := &proc.Thread{
		process:      process
		ttbr0:        u64(process.pagemap.top_level)
		gpr_state:    gpr_state
		timeslice:    5000
		running_on:   u64(-1)
		kernel_stack: kernel_stack
		stacks:       stacks
		fpu_storage:  voidptr(u64(memory.pmm_alloc(lib.div_roundup(fpu_storage_size, page_size))) +
			higher_half)
	}

	t.self = voidptr(t)
	t.tpidr_el0 = u64(0)

	// Set all sigactions to default
	for mut sa in t.sigactions {
		sa.sa_sigaction = voidptr(-2)
	}

	if want_elf == true {
		unsafe {
			stack_top := stack
			mut orig_stack_vma := stack_vma

			for elem in envp {
				stack = &u64(u64(stack) - u64(elem.len + 1))
				C.memcpy(voidptr(stack), elem.str, elem.len + 1)
			}
			for elem in argv {
				stack = &u64(u64(stack) - u64(elem.len + 1))
				C.memcpy(voidptr(stack), elem.str, elem.len + 1)
			}

			stack = &u64(u64(stack) - (u64(stack) & 0x0f))

			if (argv.len + envp.len + 1) & 1 != 0 {
				stack = &stack[-1]
			}

			stack[-1] = 0
			stack = &stack[-1]
			stack[-1] = 0
			stack = &stack[-1]

			stack = &stack[-2]
			stack[0] = elf.at_secure
			stack[1] = 0
			stack = &stack[-2]
			stack[0] = elf.at_entry
			stack[1] = auxval.at_entry
			stack = &stack[-2]
			stack[0] = elf.at_phdr
			stack[1] = auxval.at_phdr
			stack = &stack[-2]
			stack[0] = elf.at_phent
			stack[1] = auxval.at_phent
			stack = &stack[-2]
			stack[0] = elf.at_phnum
			stack[1] = auxval.at_phnum

			stack[-1] = 0
			stack = &stack[-1]
			stack = &stack[-envp.len]
			for i := u64(0); i < envp.len; i++ {
				orig_stack_vma -= u64(envp[i].len) + 1
				stack[i] = orig_stack_vma
			}

			stack[-1] = 0
			stack = &stack[-1]
			stack = &stack[-argv.len]
			for i := u64(0); i < argv.len; i++ {
				orig_stack_vma -= u64(argv[i].len) + 1
				stack[i] = orig_stack_vma
			}

			stack[-1] = u64(argv.len)
			stack = &stack[-1]

			t.gpr_state.sp -= u64(stack_top) - u64(stack)
		}
	}

	if autoenqueue == true {
		enqueue_thread(t, false)
	}

	t.tid = process.threads.len
	process.threads << t

	return t
}

pub fn new_process(old_process &proc.Process, pagemap &memory.Pagemap) ?&proc.Process {
	mut new_proc := &proc.Process{
		pagemap: unsafe { nil }
	}

	new_proc.pid = proc.allocate_pid(new_proc) or { return none }

	if unsafe { old_process != 0 } {
		new_proc.ppid = old_process.pid
		new_proc.pagemap = mmap.fork_pagemap(old_process.pagemap) or { return none }
		new_proc.thread_stack_top = old_process.thread_stack_top
		new_proc.mmap_anon_non_fixed_base = old_process.mmap_anon_non_fixed_base
		new_proc.current_directory = old_process.current_directory
	} else {
		new_proc.ppid = 0
		new_proc.pagemap = unsafe { pagemap }
		new_proc.thread_stack_top = u64(0x70000000000)
		new_proc.mmap_anon_non_fixed_base = u64(0x80000000000)
		new_proc.current_directory = voidptr(vfs_root)
	}

	return new_proc
}

pub fn await() {
	cpu.interrupt_toggle(false)
	timer.oneshot(20000)
	cpu.interrupt_toggle(true)
	for {
		cpu.wfi()
	}
}
