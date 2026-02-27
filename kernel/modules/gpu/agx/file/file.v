@[has_globals]
module file

// Per-fd state and ioctl handlers for the Asahi GPU DRM driver
// Each open file descriptor gets a GpuFile that owns a VM context
// and a set of work queues. Implements all custom Asahi ioctls
// (GET_PARAMS through SUBMIT) for Phase 10 integration.

import drm
import drm.ioctl
import drm.gem
import drm.syncobj
import gpu.agx.mmu
import gpu.agx.workqueue
import klock
import memory

pub struct GpuFile {
pub mut:
	dev    &drm.DrmDevice             = unsafe { nil }
	vm     &mmu.UatContext             = unsafe { nil }
	queues []&workqueue.WorkQueue
	lock   klock.Lock
}

// Create a new GPU file associated with a DRM device.
// Allocates a fresh VM context for this file's GPU address space.
pub fn new_gpu_file(dev &drm.DrmDevice) ?&GpuFile {
	if dev == unsafe { nil } {
		return none
	}

	// Allocate a VM context from the UAT manager
	mgr := mmu.uat_mgr
	if mgr == unsafe { nil } {
		C.printf(c'agx file: UAT manager not initialized\n')
		return none
	}

	mut m := unsafe { mgr }
	vm := m.create_context() or {
		C.printf(c'agx file: failed to allocate VM context\n')
		return none
	}

	return &GpuFile{
		dev: unsafe { dev }
		vm:  vm
	}
}

// Close the GPU file: destroy all queues and release the VM context.
pub fn (mut f GpuFile) close() {
	f.lock.acquire()
	defer {
		f.lock.release()
	}

	// Destroy all work queues
	for mut q in f.queues {
		q.destroy()
	}
	f.queues.clear()

	// Destroy the VM context
	if f.vm != unsafe { nil } {
		mgr := mmu.uat_mgr
		if mgr != unsafe { nil } {
			mut m := unsafe { mgr }
			m.destroy_context(f.vm)
		}
		f.vm = unsafe { nil }
	}
}

// GET_PARAMS ioctl handler -- return GPU hardware parameters.
pub fn (f &GpuFile) ioctl_get_params(data &ioctl.DrmAsahiGetParams) int {
	mut params := unsafe { data }
	match params.param {
		0 { // GPU_UNSTABLE_UABI_VERSION
			params.value = 1
		}
		1 { // GPU_CHIP_ID
			params.value = 0x8103 // M1
		}
		2 { // GPU_NUM_CORES
			params.value = 8
		}
		3 { // GPU_NUM_CLUSTERS
			params.value = 1
		}
		else {
			return -22 // EINVAL
		}
	}
	return 0
}

// VM_CREATE ioctl handler -- create a new GPU VM context.
pub fn (f &GpuFile) ioctl_vm_create(data &ioctl.DrmAsahiVmCreate) int {
	mut vm := unsafe { data }

	mgr := mmu.uat_mgr
	if mgr == unsafe { nil } {
		return -19 // ENODEV
	}

	mut m := unsafe { mgr }
	ctx := m.create_context() or {
		return -12 // ENOMEM
	}

	vm.vm_id = ctx.id
	return 0
}

// VM_DESTROY ioctl handler -- destroy a GPU VM context.
pub fn (f &GpuFile) ioctl_vm_destroy(data &ioctl.DrmAsahiVmDestroy) int {
	vm := unsafe { data }

	mgr := mmu.uat_mgr
	if mgr == unsafe { nil } {
		return -19 // ENODEV
	}

	// Look up and destroy the context by ID
	// The UAT manager validates the ID range
	mut m := unsafe { mgr }
	ctx_opt := m.contexts[vm.vm_id]
	if ctx_opt == none {
		return -22 // EINVAL
	}
	ctx := ctx_opt or { return -22 }

	m.destroy_context(ctx)
	return 0
}

// GEM_CREATE ioctl handler -- allocate a GEM buffer object.
pub fn (f &GpuFile) ioctl_gem_create(data &ioctl.DrmAsahiGemCreate) int {
	mut gc := unsafe { data }

	obj := gem.create(gc.size) or {
		return -12 // ENOMEM
	}

	gc.handle = obj.handle
	return 0
}

// GEM_MMAP_OFFSET ioctl handler -- get mmap offset for a GEM object.
pub fn (f &GpuFile) ioctl_gem_mmap_offset(data &ioctl.DrmAsahiGemMmapOffset) int {
	mut mmo := unsafe { data }

	obj := gem.get_by_handle(mmo.handle) or {
		return -2 // ENOENT
	}

	mmo.offset = gem.create_mmap_offset(obj)
	return 0
}

// GEM_BIND ioctl handler -- bind a GEM object into a VM address space.
pub fn (f &GpuFile) ioctl_gem_bind(data &ioctl.DrmAsahiGemBind) int {
	bind := unsafe { data }

	obj := gem.get_by_handle(bind.handle) or {
		return -2 // ENOENT
	}

	mgr := mmu.uat_mgr
	if mgr == unsafe { nil } {
		return -19 // ENODEV
	}

	// Look up the target VM context
	ctx_opt := mgr.contexts[bind.vm_id]
	if ctx_opt == none {
		return -22 // EINVAL
	}
	ctx := ctx_opt or { return -22 }

	if ctx.pgtable == unsafe { nil } {
		return -22 // EINVAL
	}

	// Map the GEM object's physical pages into the VM at the requested address
	if !ctx.pgtable.map(bind.addr, obj.phys_addr + bind.offset, bind.range, 0x43) {
		return -12 // ENOMEM
	}

	return 0
}

// QUEUE_CREATE ioctl handler -- create a GPU work queue.
pub fn (mut f GpuFile) ioctl_queue_create(data &ioctl.DrmAsahiQueueCreate) int {
	mut qc := unsafe { data }

	vm_id := if f.vm != unsafe { nil } { f.vm.vm_id } else { qc.vm_id }

	wq := workqueue.new_workqueue(u32(f.queues.len), vm_id, qc.priority) or {
		return -12 // ENOMEM
	}

	f.lock.acquire()
	f.queues << wq
	qc.queue_id = wq.id
	f.lock.release()

	return 0
}

// QUEUE_DESTROY ioctl handler -- destroy a GPU work queue.
pub fn (mut f GpuFile) ioctl_queue_destroy(data &ioctl.DrmAsahiQueueDestroy) int {
	qd := unsafe { data }

	f.lock.acquire()
	defer {
		f.lock.release()
	}

	for i, mut q in f.queues {
		if q.id == qd.queue_id {
			q.destroy()
			f.queues.delete(i)
			return 0
		}
	}

	return -22 // EINVAL
}

// SUBMIT ioctl handler -- submit GPU work to a queue.
pub fn (mut f GpuFile) ioctl_submit(data &ioctl.DrmAsahiSubmit) int {
	submit := unsafe { data }

	// Find the target queue
	mut target_q := unsafe { &workqueue.WorkQueue(nil) }
	for q in f.queues {
		if q.id == submit.queue_id {
			target_q = q
			break
		}
	}

	if target_q == unsafe { nil } {
		return -22 // EINVAL
	}

	// Create a fence for out_sync tracking
	fence := syncobj.new_fence(0, 0)

	// Create a work item for this submission
	item := &workqueue.WorkItem{
		cmd_type:   0 // determined by command parsing
		fence:      fence
		timeout_ns: 5_000_000_000 // 5 second default timeout
	}

	mut tq := unsafe { target_q }
	_ := tq.submit(item) or {
		return -16 // EBUSY
	}

	// TODO: Parse the command array, build firmware descriptors,
	// and submit to the GPU pipe channels via GpuManager.
	// For now, immediately signal completion (stub behaviour).
	syncobj.signal(fence)

	return 0
}
