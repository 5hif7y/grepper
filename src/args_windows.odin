// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
#+build windows
package grepper

import "core:fmt"
import "core:os"
import "core:strings"
import win32 "core:sys/windows"

// The command line as UTF-8. Odin's os.args comes from the C entry point's argv, in the ANSI
// code page, so a pattern such as `café` arrives altered on Windows; ripgrep reads the UTF-16
// command line, and so does this.
program_args :: proc() -> []string {
	n: i32
	argv := win32.CommandLineToArgvW(win32.GetCommandLineW(), &n)
	if argv == nil {
		return os.args
	}
	defer win32.LocalFree(rawptr(argv))
	out := make([]string, n)
	for i in 0 ..< int(n) {
		s, err := win32.wstring_to_utf8(argv[i], -1, context.allocator)
		if err != nil {
			return os.args
		}
		out[i] = s
	}
	return out
}

// the separator ripgrep joins walked paths with on Windows (the root stays as given)
SEP :: "\\"

// ripgrep's default path colour on Windows (crates/printer/src/color.rs)
COLOR_PATH_DEFAULT :: Color_Kind.Cyan

// grep-cli's is_readable_stdin on Windows: not a console, and a disk file or a pipe
is_readable_stdin :: proc() -> bool {
	h := win32.GetStdHandle(win32.STD_INPUT_HANDLE)
	// `!stdin.is_terminal() && imp()`: nothing is logged for a console
	if stdin_is_terminal(h) { return false }
	t := win32.GetFileType(h)
	if h == nil || h == win32.INVALID_HANDLE_VALUE || (t == 0 && win32.GetLastError() != 0) {
		log_debug("grep_cli", strings.concatenate({"for heuristic stdin detection on Windows, could not get file type of stdin (thus assuming stdin is not readable): ", win_error_message(win32.GetLastError())}, context.temp_allocator))
		return false
	}
	is_disk := t == win32.FILE_TYPE_DISK
	is_pipe := t == win32.FILE_TYPE_PIPE
	is_readable := is_disk || is_pipe
	log_debug("grep_cli", fmt.tprintf("for heuristic stdin detection on Windows, found that is_disk=%v and is_pipe=%v, and thus concluded that is_stdin_readable=%v", is_disk, is_pipe, is_readable))
	return is_readable
}

// std's IsTerminal on Windows: a console (GetConsoleMode succeeds), or an msys or cygwin pty
// (a named pipe whose name holds msys- or cygwin-, then -pty)
stdin_is_terminal :: proc(h: win32.HANDLE) -> bool {
	if h == nil || h == win32.INVALID_HANDLE_VALUE { return false }
	mode: win32.DWORD
	if win32.GetConsoleMode(h, &mode) { return true }
	FILE_NAME_INFO_CLASS :: 2      // FileNameInfo
	buf: [1024 + 2]u32             // FILE_NAME_INFO: a DWORD length, then the name
	if !win32.GetFileInformationByHandleEx(h, win32.FILE_INFO_BY_HANDLE_CLASS(FILE_NAME_INFO_CLASS), raw_data(buf[:]), size_of(buf)) { return false }
	n := int(buf[0]) / 2
	wname := ([^]u16)(&buf[1])[:min(n, 2048)]
	name, err := win32.utf16_to_utf8(wname, context.temp_allocator)
	if err != nil { return false }
	is_msys := strings.contains(name, "msys-") || strings.contains(name, "cygwin-")
	return is_msys && strings.contains(name, "-pty")
}

// std::env::var_os on Windows: a variable set to the empty string is set (Odin's lookup_env
// takes GetEnvironmentVariableW's 0 for both); ERROR_ENVVAR_NOT_FOUND alone means unset
env_lookup :: proc(name: string, allocator := context.allocator) -> (value: string, found: bool) {
	wname := win32.utf8_to_wstring(name, context.temp_allocator)
	win32.SetLastError(0)
	n := win32.GetEnvironmentVariableW(wname, nil, 0)
	if n == 0 {
		return "", win32.GetLastError() != win32.ERROR_ENVVAR_NOT_FOUND
	}
	buf := make([]u16, n, context.temp_allocator)
	m := win32.GetEnvironmentVariableW(wname, raw_data(buf), n)
	s, err := win32.utf16_to_utf8(buf[:m], allocator)
	if err != nil { return "", true }
	return s, true
}
