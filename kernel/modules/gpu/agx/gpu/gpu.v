@[has_globals]
module gpu

// GPU Manager -- top-level GPU control
// Handles RTKit endpoints, firmware initialization, ring buffer setup,
// and work submission coordination
// Translates gpu.rs from the Asahi Linux GPU driver

import apple.rtkit
import apple.dart
import gpu.agx.regs
import gpu.agx.hw
import gpu.agx.mmu
import gpu.agx.channel
import gpu.agx.alloc
import memory
import klock

// RTKit endpoint IDs for GPU firmware
pub const ep_firmware = u32(0x20)
pub const ep_doorbell = u32(0x21)

// GPU message types (encoded in upper bits of RTKit message data)
pub const msg_init = u64(0x81) << 48
pub const msg_tx_doorbell = u64(0x83) << 48
pub const msg_fwctl = u64(0x84) << 48
pub const msg_halt = u64(0x85) << 48

// GPU states
pub enum GpuState {
	idle     = 0
	starting = 1
	running  = 2
	error    = 3
	stopped  = 4
}

// All GPU firmware communication channels
pub struct GpuChannels {
pub mut:
	device_ctrl channel.TxChannel
	event       channel.RxChannel
	fw_log      channel.RxChannel
	fw_ctrl     channel.TxChannel
	ktrace      channel.RxChannel
	stats       channel.RxChannel
	pipes       [12]channel.TxChannel // 4 priorities x 3 types (vertex/fragment/compute)
}

pub struct GpuManager {
pub mut:
	res         regs.GpuResources
	hw_config   hw.HwConfig
	rtk         rtkit.RTKit
	gpu_dart    dart.DART
	channels    GpuChannels
	allocs      alloc.HeapAllocator
	initdata_va   u64
	initdata_phys u64
	state       GpuState
	lock        klock.Lock
}

pub fn new_gpu_manager(res &regs.GpuResources, cfg &hw.HwConfig, rtk &rtkit.RTKit, d &dart.DART) ?&GpuManager {
	version, core_count := res.get_gpu_id()
	println('agx: GPU ID version=0x${version:x} cores=${core_count}')

	mut mgr := &GpuManager{
		res:       unsafe { *res }
		hw_config: unsafe { *cfg }
		rtk:       unsafe { *rtk }
		gpu_dart:  unsafe { *d }
		state:     .idle
		allocs:    alloc.new_heap('agx-shared', alloc.gpu_shared_start, alloc.gpu_shared_end)
	}

	return mgr
}

// Full GPU initialization sequence
pub fn (mut mgr GpuManager) init() bool {
	mgr.lock.acquire()
	defer {
		mgr.lock.release()
	}

	mgr.state = .starting
	println('agx: Starting GPU initialization')

	// Step 1: Initialize DART IOMMU
	mgr.gpu_dart.init()

	// Step 2: Start the ASC CPU via ASC_CTL
	mgr.res.start_cpu()

	// Step 3: RTKit boot handshake
	if !mgr.rtk.boot() {
		C.printf(c'agx: RTKit boot failed\n')
		mgr.state = .error
		return false
	}

	// Step 4: Start GPU-specific firmware endpoint (0x20)
	if !mgr.rtk.start_endpoint(u8(ep_firmware)) {
		C.printf(c'agx: Failed to start firmware endpoint\n')
		mgr.state = .error
		return false
	}

	// Step 5: Start doorbell endpoint (0x21)
	if !mgr.rtk.start_endpoint(u8(ep_doorbell)) {
		C.printf(c'agx: Failed to start doorbell endpoint\n')
		mgr.state = .error
		return false
	}

	// Step 6: Allocate and initialize firmware init data
	if !mgr.init_firmware_data() {
		C.printf(c'agx: Failed to initialize firmware data\n')
		mgr.state = .error
		return false
	}

	// Step 7: Build and send MSG_INIT with initdata VA
	if !mgr.send_fw_msg(msg_init, mgr.initdata_va) {
		C.printf(c'agx: Failed to send MSG_INIT\n')
		mgr.state = .error
		return false
	}

	// Step 8: Wait for MSG_INIT acknowledgment
	_ := mgr.rtk.recv_msg_blocking(10000000) or {
		C.printf(c'agx: Timeout waiting for INIT ack\n')
		mgr.state = .error
		return false
	}

	// Step 9: Ring doorbell to kick firmware
	mgr.kick_firmware()

	mgr.state = .running
	println('agx: GPU firmware initialized and running')
	return true
}

fn (mut mgr GpuManager) init_firmware_data() bool {
	// Allocate physical memory for init data (4 pages = 16KB)
	initdata_phys := u64(memory.pmm_alloc(4))
	if initdata_phys == 0 {
		C.printf(c'agx: Failed to allocate initdata memory\n')
		return false
	}
	initdata_size := u64(0x10000)

	// Zero-initialise
	unsafe {
		C.memset(voidptr(initdata_phys + higher_half), 0, initdata_size)
	}

	mgr.initdata_phys = initdata_phys

	// Map into GPU VA space via DART
	mgr.gpu_dart.map(initdata_phys, initdata_phys, initdata_size)

	// Allocate a VA from the shared heap and map via the kernel page table
	initdata_va := mgr.allocs.alloc(initdata_size, alloc.gpu_page_size) or {
		C.printf(c'agx: Failed to allocate initdata VA\n')
		return false
	}

	if uat_mgr != unsafe { nil } {
		if !uat_mgr.map_kernel(initdata_va, initdata_phys, initdata_size, 0x43) {
			C.printf(c'agx: Failed to map initdata into kernel UAT\n')
			return false
		}
	}

	mgr.initdata_va = initdata_va
	return true
}

// Ring the firmware doorbell to trigger processing
pub fn (mut mgr GpuManager) kick_firmware() {
	mgr.send_fw_msg(msg_tx_doorbell, 0)
}

// Send a firmware message via RTKit
pub fn (mut mgr GpuManager) send_fw_msg(msg_type u64, data u64) bool {
	// Combine message type (upper bits) with data (lower 48 bits)
	combined := msg_type | (data & 0x0000ffffffffffff)
	return mgr.rtk.send_msg(u8(ep_firmware), u8(combined >> 56), data)
}

// Process an event from the event channel
pub fn (mut mgr GpuManager) handle_event() {
	mut buf := [64]u8{}
	for mgr.channels.event.dequeue(voidptr(&buf[0])) {
		// Dispatch based on event type at offset 4
		event_type := unsafe { *&u32(&buf[4]) }
		match event_type {
			0 { // init ack
				println('agx: Firmware init event received')
			}
			5 { // error
				C.printf(c'agx: GPU firmware error event\n')
				info := mgr.res.get_fault_info()
				C.printf(c'agx: Fault addr=0x%llx unit=%d\n', info.addr, info.unit_code)
				mgr.state = .error
			}
			else {
				C.printf(c'agx: Unhandled event type %d\n', event_type)
			}
		}
	}
}

// Shutdown the GPU
pub fn (mut mgr GpuManager) shutdown() {
	mgr.lock.acquire()
	defer {
		mgr.lock.release()
	}

	mgr.state = .stopped
	mgr.send_fw_msg(msg_halt, 0)
	mgr.res.stop_cpu()
	println('agx: GPU shutdown complete')
}
