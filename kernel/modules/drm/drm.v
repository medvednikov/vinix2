@[has_globals]
module drm

// Minimal DRM (Direct Rendering Manager) subsystem for Vinix
// Implements only what Asahi GPU and DCP display drivers need.
// Skips legacy mode setting, DRM leases, writeback connectors.

import klock

// DRM driver feature flags
pub const driver_gem = u32(0x1)
pub const driver_render = u32(0x8)
pub const driver_compute = u32(0x10)

pub struct DrmIoctl {
pub:
	cmd     u32
	handler fn (&DrmDevice, voidptr) int = unsafe { nil }
	flags   u32
}

pub struct DrmDriver {
pub mut:
	name       string
	desc       string
	major      int
	minor      int
	patchlevel int
	features   u32
	ioctls     []DrmIoctl
}

pub struct DrmDevice {
pub mut:
	dev_id      u32
	driver      &DrmDriver = unsafe { nil }
	gem_objects []&GemObjectRef
	lock        klock.Lock
	registered  bool
}

// Forward-reference placeholder for GEM objects stored at device level.
// The actual GEM object type lives in drm.gem; this is a thin handle
// kept per-device so the core can track which objects belong to a card.
pub struct GemObjectRef {
pub mut:
	handle u32
}

__global (
	registered_devices [64]&DrmDevice
	next_dev_id        = u32(0)
	drm_devices_lock   klock.Lock
)

// Register a new DRM device backed by the given driver.
// Returns a reference to the newly created device or none on failure.
pub fn register_driver(driver &DrmDriver) ?&DrmDevice {
	drm_devices_lock.acquire()
	defer {
		drm_devices_lock.release()
	}

	if next_dev_id >= 64 {
		return none
	}

	id := next_dev_id
	next_dev_id++

	mut dev := &DrmDevice{
		dev_id:     id
		driver:     unsafe { driver }
		registered: true
	}

	registered_devices[id] = dev

	println('drm: Registered driver ${driver.name} as card${id}')
	return dev
}

// Unregister a DRM device and mark it as inactive.
pub fn unregister_device(dev &DrmDevice) {
	drm_devices_lock.acquire()
	defer {
		drm_devices_lock.release()
	}

	if dev.dev_id < 64 {
		mut d := unsafe { dev }
		d.registered = false
		registered_devices[dev.dev_id] = unsafe { nil }
		println('drm: Unregistered card${dev.dev_id}')
	}
}

// Dispatch a DRM ioctl to the appropriate handler registered by the driver.
// Returns 0 on success, negative errno on failure.
pub fn drm_ioctl(dev &DrmDevice, cmd u32, data voidptr) int {
	if dev.driver == unsafe { nil } {
		return -1
	}

	if !dev.registered {
		return -19 // ENODEV
	}

	for ioctl in dev.driver.ioctls {
		if ioctl.cmd == cmd {
			return ioctl.handler(dev, data)
		}
	}

	return -22 // EINVAL
}

// Look up a registered DRM device by its id.
pub fn get_device(id u32) ?&DrmDevice {
	if id >= 64 {
		return none
	}

	drm_devices_lock.acquire()
	dev := registered_devices[id]
	drm_devices_lock.release()

	if dev == unsafe { nil } || !dev.registered {
		return none
	}
	return dev
}
