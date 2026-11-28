// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
#+build windows
package grepper

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import win32 "core:sys/windows"

// A child spawned the way std::process::Command does on Windows: stdout and stderr piped,
// stdin inherited, the program as lpApplicationName and argv quoted by std's make_command_line.
// Odin's os.process_start is not used: os.pipe makes both ends inheritable, so a child would
// inherit its own stdout's read end (and that of any child spawned at the same time) and
// never see the broken pipe when the search stops early. Here, as in std, only the child's
// ends are inheritable, and only while CreateProcessW runs, under one lock.

Child :: struct {
	process: win32.HANDLE,
	stdout:  win32.HANDLE,
	stderr:  win32.HANDLE,
}

@(private="file")
spawn_lock: sync.Mutex

// make_command_line's append_arg with Quote::Auto: quoted when empty or holding a space or a
// tab; backslashes doubled before a quote (escaped) and before the closing quote
@(private="file")
append_arg :: proc(b: ^strings.Builder, arg: string) {
	quote := len(arg) == 0 || strings.contains_any(arg, " \t")
	if quote { strings.write_byte(b, '"') }
	backslashes := 0
	for i in 0 ..< len(arg) {
		x := arg[i]
		if x == '\\' {
			backslashes += 1
		} else {
			if x == '"' {
				for _ in 0 ..= backslashes { strings.write_byte(b, '\\') }
			}
			backslashes = 0
		}
		strings.write_byte(b, x)
	}
	if quote {
		for _ in 0 ..< backslashes { strings.write_byte(b, '\\') }
		strings.write_byte(b, '"')
	}
}

@(private="file")
PIPE_SIZE :: 64 * 1024   // std's anon_pipe: PIPE_BUFFER_CAPACITY (process/windows/child_pipe.rs)

// make_bat_command_line's append_bat_arg (std 1.77.2 and later): quoted when empty, ending in
// a backslash, or holding an ASCII character other than alphanumerics and #$*+-./:?@\_, or a
// control character; inside, a quote is doubled (after its backslashes), and every % (or CR)
// is preceded by %%cd:~, so cmd.exe expands nothing
@(private="file")
append_bat_arg :: proc(b: ^strings.Builder, arg: string) {
	quote := len(arg) == 0 || arg[len(arg) - 1] == '\\'
	for r in arg {
		if r < 0x80 {
			c := u8(r)
			alnum := (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
			if !alnum && strings.index_byte(`#$*+-./:?@\_`, c) < 0 { quote = true }
		}
		if is_control_rune(r) { quote = true }
	}
	if quote { strings.write_byte(b, '"') }
	backslashes := 0
	for i in 0 ..< len(arg) {
		x := arg[i]
		if x == '\\' {
			backslashes += 1
		} else {
			if x == '"' {
				for _ in 0 ..< backslashes { strings.write_byte(b, '\\') }
				strings.write_byte(b, '"')
			} else if x == '%' || x == '\r' {
				strings.write_string(b, "%%cd:~,")
			}
			backslashes = 0
		}
		strings.write_byte(b, x)
	}
	if quote {
		for _ in 0 ..< backslashes { strings.write_byte(b, '\\') }
		strings.write_byte(b, '"')
	}
}

// char::is_control: General_Category Cc
@(private="file")
is_control_rune :: proc(r: rune) -> bool { return r < 0x20 || (r >= 0x7F && r <= 0x9F) }

// io::Error's Display for an OS error: FormatMessageW's text, trailing whitespace trimmed,
// then " (os error N)"
win_error_message :: proc(code: win32.DWORD) -> string {
	buf: [2048]u16
	n := win32.FormatMessageW(win32.FORMAT_MESSAGE_FROM_SYSTEM | win32.FORMAT_MESSAGE_IGNORE_INSERTS, nil, code, 0, raw_data(buf[:]), len(buf), nil)
	msg := ""
	if n > 0 {
		m, _ := win32.utf16_to_utf8(buf[:n], context.temp_allocator)
		msg = strings.trim_right_space(m)
	} else {
		msg = fmt.tprintf("OS Error %d (FormatMessageW() returned error %d)", code, win32.GetLastError())
	}
	return fmt.tprintf("%s (os error %d)", msg, code)
}

// Command::spawn with stdout and stderr piped and stdin inherited, or a file (Stdio::from):
// "" or the io::Error's text
child_spawn :: proc(argv: []string, stdin: Maybe(Hay_File) = nil) -> (c: Child, err: string) {
	// resolve_exe for a path: one that does not end in .exe (any case) is tried with .exe
	// appended (program_exists: GetFileAttributesW), and kept as it is otherwise
	app := argv[0]
	if len(app) < 4 || !strings.equal_fold(app[len(app) - 4:], ".exe") {
		with := strings.concatenate({app, ".exe"}, context.temp_allocator)
		if win32.GetFileAttributesW(win32.utf8_to_wstring(with, context.temp_allocator)) != win32.INVALID_FILE_ATTRIBUTES { app = with }
	}
	app_w := win32.utf8_to_wstring(app, context.temp_allocator)
	b: strings.Builder
	strings.builder_init(&b, context.temp_allocator)
	// a .bat or .cmd file (its full path's end, any case) runs through cmd.exe
	full: [1024]u16
	fl := win32.GetFullPathNameW(app_w, len(full), win32.LPCWSTR(raw_data(full[:])), nil)
	is_bat := false
	if fl >= 4 && fl < len(full) {
		ext, _ := win32.utf16_to_utf8(full[fl - 4:fl], context.temp_allocator)
		is_bat = strings.equal_fold(ext, ".bat") || strings.equal_fold(ext, ".cmd")
	}
	if is_bat {
		if strings.index_byte(app, '"') >= 0 || app[len(app) - 1] == '\\' {
			return {}, "Windows file names may not contain `\"` or end with `\\`"
		}
		strings.write_string(&b, "cmd.exe /e:ON /v:OFF /d /c \"\"")
		strings.write_string(&b, app)
		strings.write_byte(&b, '"')
		for arg in argv[1:] {
			if strings.index_any(arg, "\r\n") >= 0 { return {}, "batch file arguments are invalid" }
			strings.write_byte(&b, ' ')
			append_bat_arg(&b, arg)
		}
		strings.write_byte(&b, '"')
		sys: [512]u16
		sl := win32.GetSystemDirectoryW(raw_data(sys[:]), len(sys))
		dir, _ := win32.utf16_to_utf8(sys[:sl], context.temp_allocator)
		app_w = win32.utf8_to_wstring(strings.concatenate({dir, "\\cmd.exe"}, context.temp_allocator), context.temp_allocator)
	} else {
		strings.write_byte(&b, '"')
		strings.write_string(&b, argv[0])
		strings.write_byte(&b, '"')
		for arg in argv[1:] {
			strings.write_byte(&b, ' ')
			append_arg(&b, arg)
		}
	}
	cmd_w := win32.utf8_to_wstring(strings.to_string(b), context.temp_allocator)

	sync.lock(&spawn_lock)
	defer sync.unlock(&spawn_lock)
	out_r, out_w, err_r, err_w: win32.HANDLE
	if !win32.CreatePipe(&out_r, &out_w, nil, PIPE_SIZE) { return {}, win_error_message(win32.GetLastError()) }
	if !win32.CreatePipe(&err_r, &err_w, nil, PIPE_SIZE) {
		e := win32.GetLastError()
		win32.CloseHandle(out_r); win32.CloseHandle(out_w)
		return {}, win_error_message(e)
	}
	win32.SetHandleInformation(out_w, win32.HANDLE_FLAG_INHERIT, win32.HANDLE_FLAG_INHERIT)
	win32.SetHandleInformation(err_w, win32.HANDLE_FLAG_INHERIT, win32.HANDLE_FLAG_INHERIT)
	// Stdio::Inherit, or the file: a duplicate the child can inherit
	stdin_h: win32.HANDLE
	src := win32.GetStdHandle(win32.STD_INPUT_HANDLE)
	if f, ok := stdin.?; ok { src = win32.HANDLE(os.fd(f)) }
	if src != nil && src != win32.INVALID_HANDLE_VALUE {
		cur := win32.GetCurrentProcess()
		if !win32.DuplicateHandle(cur, src, cur, &stdin_h, 0, true, win32.DUPLICATE_SAME_ACCESS) { stdin_h = nil }
	}
	si := win32.STARTUPINFOW{
		cb = size_of(win32.STARTUPINFOW),
		dwFlags = win32.STARTF_USESTDHANDLES,
		hStdInput = stdin_h,
		hStdOutput = out_w,
		hStdError = err_w,
	}
	pi: win32.PROCESS_INFORMATION
	spawned := win32.CreateProcessW(app_w, cmd_w, nil, nil, true, win32.CREATE_UNICODE_ENVIRONMENT, nil, nil, &si, &pi)
	e := win32.GetLastError()
	win32.CloseHandle(out_w)
	win32.CloseHandle(err_w)
	if stdin_h != nil { win32.CloseHandle(stdin_h) }
	if !spawned {
		win32.CloseHandle(out_r); win32.CloseHandle(err_r)
		return {}, win_error_message(e)
	}
	win32.CloseHandle(pi.hThread)
	return Child{process = pi.hProcess, stdout = out_r, stderr = err_r}, ""
}

// try_resolve_binary's is_exe: metadata that is not a directory. GetFileAttributesW answers
// for all but a reparse point, whose target os.stat follows as metadata does; os.stat for
// every candidate cost 70 ms with 72 PATH entries and 12 rules (rg: 4 ms)
path_exists_not_dir :: proc(path: string) -> bool {
	attrs := win32.GetFileAttributesW(win32.utf8_to_wstring(path, context.temp_allocator))
	if attrs == win32.INVALID_FILE_ATTRIBUTES { return false }
	if attrs & win32.FILE_ATTRIBUTE_REPARSE_POINT != 0 {
		fi, err := os.stat(path, context.temp_allocator)
		return err == nil && fi.type != .Directory
	}
	return attrs & win32.FILE_ATTRIBUTE_DIRECTORY == 0
}

// ReadFile on a pipe end; the writer gone (ERROR_BROKEN_PIPE) is EOF, as in std
child_read :: proc(h: win32.HANDLE, buf: []u8) -> (n: int, err: Maybe(string)) {
	if len(buf) == 0 { return 0, nil }
	got: win32.DWORD
	if !win32.ReadFile(h, raw_data(buf), win32.DWORD(min(len(buf), int(max(u32)))), &got, nil) {
		e := win32.GetLastError()
		if e == win32.ERROR_BROKEN_PIPE { return 0, nil }
		return 0, win_error_message(e)
	}
	return int(got), nil
}

child_close_stdout :: proc(c: ^Child) {
	if c.stdout != nil { win32.CloseHandle(c.stdout); c.stdout = nil }
}

// Child::wait, then ExitStatus::success (exit code 0)
child_wait :: proc(c: ^Child) -> (success: bool, err: Maybe(string)) {
	if win32.WaitForSingleObject(c.process, win32.INFINITE) != win32.WAIT_OBJECT_0 {
		return false, win_error_message(win32.GetLastError())
	}
	code: win32.DWORD
	if !win32.GetExitCodeProcess(c.process, &code) { return false, win_error_message(win32.GetLastError()) }
	return code == 0, nil
}

child_release :: proc(c: ^Child) {
	child_close_stdout(c)
	if c.stderr != nil { win32.CloseHandle(c.stderr); c.stderr = nil }
	if c.process != nil { win32.CloseHandle(c.process); c.process = nil }
}
