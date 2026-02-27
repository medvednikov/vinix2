module kprint

import term

pub fn syscall_kprint(_ voidptr, message charptr) {
	// TODO: ARM64 serial output (UART/SIO)
}

pub fn kwrite(message charptr, msglen u64) {
	kprint_lock.acquire()

	// TODO: ARM64 serial debug output

	term.print(message, msglen)

	kprint_lock.release()
}
