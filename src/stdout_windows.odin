// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
#+build windows
package grepper

import win32 "core:sys/windows"

// std's Stdout::write_all on Windows, by WriteFile (as os.write did): a pipe whose reader is
// gone fails with ERROR_NO_DATA (or ERROR_BROKEN_PIPE), both io::ErrorKind::BrokenPipe in
// std; an invalid handle (no stdout at all) counts as written, as std's handle_ebadf does;
// a write of zero bytes is write_all's WriteZero
stdout_init :: proc() {}

stdout_raw_write :: proc(b: []u8) -> (closed: bool, err: string) {
	h := win32.GetStdHandle(win32.STD_OUTPUT_HANDLE)
	b := b
	for len(b) > 0 {
		n: win32.DWORD
		if !win32.WriteFile(h, raw_data(b), win32.DWORD(min(len(b), 1 << 30)), &n, nil) {
			e := win32.GetLastError()
			switch e {
			case win32.ERROR_NO_DATA, win32.ERROR_BROKEN_PIPE: return true, ""
			case win32.ERROR_INVALID_HANDLE: return false, ""
			}
			return false, win_error_message(e)
		}
		if n == 0 { return false, "failed to write whole buffer" }
		b = b[n:]
	}
	return false, ""
}
