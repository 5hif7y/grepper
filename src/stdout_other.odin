// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
#+build !windows
package grepper

import "core:sys/posix"

// Rust's runtime ignores SIGPIPE before main, so a write to a pipe whose reader is gone fails
// with EPIPE (io::ErrorKind::BrokenPipe) instead of killing the process; children get the
// default disposition back (child_spawn). Without this, grepper died of the signal (exit 141
// in a shell) where rg exits by its own rules
stdout_init :: proc() {
	posix.signal(.SIGPIPE, auto_cast posix.SIG_IGN)
}

// std's Stdout::write_all on Unix: write(2) retried on EINTR; EBADF (no stdout at all)
// counts as written, as std's handle_ebadf does; a write of zero bytes is write_all's
// WriteZero
stdout_raw_write :: proc(b: []u8) -> (closed: bool, err: string) {
	b := b
	for len(b) > 0 {
		n := posix.write(posix.STDOUT_FILENO, raw_data(b), uint(min(len(b), 1 << 30)))
		if n < 0 {
			e := posix.errno()
			#partial switch e {
			case .EINTR: continue
			case .EPIPE: return true, ""
			case .EBADF: return false, ""
			}
			return false, errno_message(e)
		}
		if n == 0 { return false, "failed to write whole buffer" }
		b = b[n:]
	}
	return false, ""
}
