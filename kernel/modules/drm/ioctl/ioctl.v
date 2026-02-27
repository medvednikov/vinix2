module ioctl

// DRM ioctl definitions for standard DRM commands and Asahi custom ioctls.
// No imports needed -- this module contains only constants and data structures.

// ---- Standard DRM ioctl numbers ----
pub const drm_ioctl_version = u32(0x00)
pub const drm_ioctl_get_cap = u32(0x0C)
pub const drm_ioctl_gem_close = u32(0x09)
pub const drm_ioctl_gem_open = u32(0x0B)
pub const drm_ioctl_prime_handle_to_fd = u32(0x2D)
pub const drm_ioctl_prime_fd_to_handle = u32(0x2E)
pub const drm_ioctl_syncobj_create = u32(0xBF)
pub const drm_ioctl_syncobj_destroy = u32(0xC0)
pub const drm_ioctl_syncobj_handle_to_fd = u32(0xC1)
pub const drm_ioctl_syncobj_fd_to_handle = u32(0xC2)
pub const drm_ioctl_syncobj_wait = u32(0xC7)
pub const drm_ioctl_syncobj_timeline_wait = u32(0xCA)

// ---- Asahi custom ioctl numbers (driver-specific, base 0x40) ----
pub const drm_asahi_base = u32(0x40)

pub const drm_asahi_get_params = u32(0x00)
pub const drm_asahi_vm_create = u32(0x01)
pub const drm_asahi_vm_destroy = u32(0x02)
pub const drm_asahi_gem_create = u32(0x03)
pub const drm_asahi_gem_mmap_offset = u32(0x04)
pub const drm_asahi_gem_bind = u32(0x05)
pub const drm_asahi_queue_create = u32(0x06)
pub const drm_asahi_queue_destroy = u32(0x07)
pub const drm_asahi_submit = u32(0x08)
pub const drm_asahi_get_time = u32(0x09)

// ---- Asahi ioctl data structures ----

pub struct DrmAsahiGetParams {
pub mut:
	param u32
	pad   u32
	value u64
}

pub struct DrmAsahiVmCreate {
pub mut:
	vm_id u32
	pad   u32
}

pub struct DrmAsahiVmDestroy {
pub mut:
	vm_id u32
	pad   u32
}

pub struct DrmAsahiGemCreate {
pub mut:
	size   u64
	flags  u32
	handle u32
	offset u64
}

pub struct DrmAsahiGemMmapOffset {
pub mut:
	handle u32
	pad    u32
	offset u64
}

pub struct DrmAsahiGemBind {
pub mut:
	op     u32
	flags  u32
	handle u32
	vm_id  u32
	offset u64
	range  u64
	addr   u64
}

pub struct DrmAsahiQueueCreate {
pub mut:
	flags    u32
	vm_id    u32
	queue_id u32
	priority u32
}

pub struct DrmAsahiQueueDestroy {
pub mut:
	queue_id u32
	pad      u32
}

pub struct DrmAsahiSubmit {
pub mut:
	queue_id       u32
	result_handle  u32
	cmds           u64 // pointer to command array
	cmd_count      u32
	flags          u32
	in_syncs       u64
	in_sync_count  u32
	out_syncs      u64
	out_sync_count u32
	pad            u32
}
