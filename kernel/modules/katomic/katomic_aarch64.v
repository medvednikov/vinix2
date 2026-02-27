module katomic

// AArch64 atomic operations using LSE atomics and LDXR/STXR.
// This file provides the same API as katomic.v but for ARM64.
// The build system selects between this and the x86 version.

pub fn bts_aarch64[T](mut var T, bit u8) bool {
	mask := unsafe { T(1) << bit }
	mut old := unsafe { T(0) }
	unsafe {
		asm volatile aarch64 {
			ldset mask, old, [var]
			; =r (old)
			; r (mask)
			  r (var)
			; memory
		}
	}
	return old & mask != 0
}

pub fn btr_aarch64[T](mut var T, bit u8) bool {
	mask := unsafe { T(1) << bit }
	nmask := ~mask
	mut old := unsafe { T(0) }
	unsafe {
		asm volatile aarch64 {
			ldclr nmask, old, [var]
			; =r (old)
			; r (nmask)
			  r (var)
			; memory
		}
	}
	return old & mask != 0
}

pub fn cas_aarch64[T](mut here T, _ifthis T, writethis T) bool {
	mut ifthis := _ifthis
	unsafe {
		asm volatile aarch64 {
			cas ifthis, writethis, [here]
			; +r (ifthis)
			; r (writethis)
			  r (here)
			; memory
		}
	}
	return ifthis == _ifthis
}

pub fn inc_aarch64[T](mut var T) T {
	mut ret := unsafe { T(0) }
	one := unsafe { T(1) }
	unsafe {
		asm volatile aarch64 {
			ldadd one, ret, [var]
			; =r (ret)
			; r (one)
			  r (var)
			; memory
		}
	}
	return ret
}

pub fn dec_aarch64[T](mut var T) bool {
	mut old := unsafe { T(0) }
	neg_one := unsafe { T(-1) }
	unsafe {
		asm volatile aarch64 {
			ldadd neg_one, old, [var]
			; =r (old)
			; r (neg_one)
			  r (var)
			; memory
		}
	}
	return old + neg_one != 0
}

pub fn store_aarch64[T](mut var T, value T) {
	unsafe {
		asm volatile aarch64 {
			stlr value, [var]
			; ; r (value)
			  r (var)
			; memory
		}
	}
}

pub fn load_aarch64[T](var &T) T {
	mut ret := unsafe { T(0) }
	unsafe {
		asm volatile aarch64 {
			ldar ret, [var]
			; =r (ret)
			; r (var)
			; memory
		}
	}
	return ret
}
