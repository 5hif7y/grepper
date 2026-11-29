// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
#+build !windows
package grepper

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"

// The command line as the OS gives it: bytes, which ripgrep also takes as they are on Unix.
program_args :: proc() -> []string {
	return os.args
}

SEP :: "/"

// ripgrep's default path colour on Unix (crates/printer/src/color.rs)
COLOR_PATH_DEFAULT :: Color_Kind.Magenta

// grep-cli's is_readable_stdin on Unix: not a terminal, and a file, a FIFO or a socket
is_readable_stdin :: proc() -> bool {
	// `!stdin.is_terminal() && imp()`: nothing is logged for a terminal
	if os.is_tty(os.stdin) { return false }
	st: posix.stat_t
	if posix.fstat(posix.STDIN_FILENO, &st) != .OK {
		log_debug("grep_cli", strings.concatenate({"for heuristic stdin detection on Unix, could not get file metadata for stdin (thus assuming stdin is not readable): ", errno_message(posix.errno())}, context.temp_allocator))
		return false
	}
	is_file := posix.S_ISREG(st.st_mode)
	is_fifo := posix.S_ISFIFO(st.st_mode)
	is_socket := posix.S_ISSOCK(st.st_mode)
	is_readable := is_file || is_fifo || is_socket
	log_debug("grep_cli", fmt.tprintf("for heuristic stdin detection on Unix, found that is_file=%v, is_fifo=%v and is_socket=%v, and thus concluded that is_stdin_readable=%v", is_file, is_fifo, is_socket, is_readable))
	return is_readable
}

// std::env::var_os: set, possibly to the empty string
env_lookup :: proc(name: string, allocator := context.allocator) -> (value: string, found: bool) {
	return os.lookup_env(name, allocator)
}
