@[has_globals]
module uart

// PL011 UART registers (offsets from base)
const uartdr = u64(0x00) // Data register
const uartfr = u64(0x18) // Flag register
const uartfr_txff = u8(0x20) // TX FIFO full (bit 5)

__global (
	uart_base = u64(0) // HHDM-mapped UART base address
)

// Initialise the PL011 UART with a virtual (HHDM-mapped) base address.
pub fn initialise(virt_base u64) {
	uart_base = virt_base
}

pub fn putc(c u8) {
	if uart_base == 0 {
		return
	}
	// Wait until TX FIFO is not full
	for {
		fr := unsafe { *&u8(uart_base + uartfr) }
		if fr & uartfr_txff == 0 {
			break
		}
	}
	unsafe {
		*&u8(uart_base + uartdr) = c
	}
}

pub fn puts(s charptr) {
	if uart_base == 0 {
		return
	}
	mut p := s
	for unsafe { *p } != 0 {
		c := u8(unsafe { *p })
		if c == u8(`\n`) {
			putc(u8(`\r`))
		}
		putc(c)
		p = charptr(u64(p) + 1)
	}
}

pub fn write(s charptr, len u64) {
	if uart_base == 0 {
		return
	}
	for i := u64(0); i < len; i++ {
		c := u8(unsafe { *(charptr(u64(s) + i)) })
		if c == u8(`\n`) {
			putc(u8(`\r`))
		}
		putc(c)
	}
}
