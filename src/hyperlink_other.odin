// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
#+build !windows
package grepper

import "core:strings"
import "core:sys/posix"
import "core:unicode/utf8"

// HyperlinkPath::from_path on Unix: Path::canonicalize (realpath), which must give a path
// starting with /
canonical_hyperlink_path :: proc(path: string) -> (out: []u8, ok: bool) {
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	resolved := posix.realpath(cpath)
	if resolved == nil { return }
	defer posix.free(rawptr(resolved))
	s := strings.clone(string(resolved), context.temp_allocator)
	if !strings.has_prefix(s, "/") { return }
	return transmute([]u8)s, true
}

// grep-cli's gethostname: a buffer of sysconf(_SC_HOST_NAME_MAX) bytes and one more for the
// NUL (ripgrep 16.0.0's #3577: 14.1.1's buffer had no room for it), up to the first NUL
platform_hostname :: proc() -> Maybe(string) {
	limit := posix.sysconf(._HOST_NAME_MAX)
	if limit == -1 { return nil }
	buf := make([]u8, int(limit) + 1)
	if posix.gethostname(raw_data(buf), uint(len(buf))) != .OK { return nil }
	n := 0
	for n < len(buf) && buf[n] != 0 { n += 1 }
	s := string(buf[:n])
	// hiargs.rs's platform_hostname: none when it is not UTF-8
	if !utf8.valid_string(s) { return nil }
	return s
}
