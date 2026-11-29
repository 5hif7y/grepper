// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
#+build !windows
package grepper

import "core:strings"
import "core:sys/posix"

// same-file's Handle on Unix: a file's device and inode
File_Ident :: struct {
	dev: u64,
	ino: u64,
}

// the ignore crate's stdout_handle: stdout's identity when it is a regular file
stdout_ident :: proc() -> Maybe(File_Ident) {
	st: posix.stat_t
	if posix.fstat(posix.STDOUT_FILENO, &st) != .OK { return nil }
	if !posix.S_ISREG(st.st_mode) { return nil }
	return File_Ident{u64(st.st_dev), u64(st.st_ino)}
}

// path_equals: whether the entry is the file stdout writes to. An inode that differs (the
// entry's d_ino, 0 when not known) settles it without opening the path; otherwise the path
// is opened (Handle::from_path) and its device and inode compared. "" or the open's error.
path_equals :: proc(path: string, ino: u64, h: File_Ident) -> (equal: bool, err: string) {
	if ino != 0 && ino != h.ino { return false, "" }
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	fd := posix.open(cpath, {})
	if fd < 0 { return false, errno_message(posix.errno()) }
	defer posix.close(fd)
	st: posix.stat_t
	if posix.fstat(fd, &st) != .OK { return false, errno_message(posix.errno()) }
	return u64(st.st_dev) == h.dev && u64(st.st_ino) == h.ino, ""
}
