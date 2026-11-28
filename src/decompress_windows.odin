// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
#+build windows
package grepper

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

child_spawn :: proc(argv: []string) -> (c: Child, ok: bool) {
	// resolve_exe for a path: one that does not end in .exe (any case) is tried with .exe
	// appended first, and kept as it is when that does not exist
	app := argv[0]
	if len(app) < 4 || !strings.equal_fold(app[len(app) - 4:], ".exe") {
		with := strings.concatenate({app, ".exe"}, context.temp_allocator)
		if _, err := os.stat(with, context.temp_allocator); err == nil { app = with }
	}
	b: strings.Builder
	strings.builder_init(&b, context.temp_allocator)
	strings.write_byte(&b, '"')
	strings.write_string(&b, argv[0])
	strings.write_byte(&b, '"')
	for arg in argv[1:] {
		strings.write_byte(&b, ' ')
		append_arg(&b, arg)
	}
	app_w := win32.utf8_to_wstring(app, context.temp_allocator)
	cmd_w := win32.utf8_to_wstring(strings.to_string(b), context.temp_allocator)

	sync.lock(&spawn_lock)
	defer sync.unlock(&spawn_lock)
	out_r, out_w, err_r, err_w: win32.HANDLE
	if !win32.CreatePipe(&out_r, &out_w, nil, PIPE_SIZE) { return }
	if !win32.CreatePipe(&err_r, &err_w, nil, PIPE_SIZE) {
		win32.CloseHandle(out_r); win32.CloseHandle(out_w)
		return
	}
	win32.SetHandleInformation(out_w, win32.HANDLE_FLAG_INHERIT, win32.HANDLE_FLAG_INHERIT)
	win32.SetHandleInformation(err_w, win32.HANDLE_FLAG_INHERIT, win32.HANDLE_FLAG_INHERIT)
	// Stdio::Inherit: a duplicate of this process's stdin that the child can inherit
	stdin_h: win32.HANDLE
	if h := win32.GetStdHandle(win32.STD_INPUT_HANDLE); h != nil && h != win32.INVALID_HANDLE_VALUE {
		cur := win32.GetCurrentProcess()
		if !win32.DuplicateHandle(cur, h, cur, &stdin_h, 0, true, win32.DUPLICATE_SAME_ACCESS) { stdin_h = nil }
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
	win32.CloseHandle(out_w)
	win32.CloseHandle(err_w)
	if stdin_h != nil { win32.CloseHandle(stdin_h) }
	if !spawned {
		win32.CloseHandle(out_r); win32.CloseHandle(err_r)
		return
	}
	win32.CloseHandle(pi.hThread)
	return Child{process = pi.hProcess, stdout = out_r, stderr = err_r}, true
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
child_read :: proc(h: win32.HANDLE, buf: []u8) -> (n: int, err: os.Error) {
	if len(buf) == 0 { return 0, nil }
	got: win32.DWORD
	if !win32.ReadFile(h, raw_data(buf), win32.DWORD(min(len(buf), int(max(u32)))), &got, nil) {
		e := win32.GetLastError()
		if e == win32.ERROR_BROKEN_PIPE { return 0, nil }
		return 0, os.Platform_Error(e)
	}
	return int(got), nil
}

child_close_stdout :: proc(c: ^Child) {
	if c.stdout != nil { win32.CloseHandle(c.stdout); c.stdout = nil }
}

// Child::wait, then ExitStatus::success (exit code 0)
child_wait :: proc(c: ^Child) -> (success: bool, err: os.Error) {
	if win32.WaitForSingleObject(c.process, win32.INFINITE) != win32.WAIT_OBJECT_0 {
		return false, os.Platform_Error(win32.GetLastError())
	}
	code: win32.DWORD
	if !win32.GetExitCodeProcess(c.process, &code) { return false, os.Platform_Error(win32.GetLastError()) }
	return code == 0, nil
}

child_release :: proc(c: ^Child) {
	child_close_stdout(c)
	if c.stderr != nil { win32.CloseHandle(c.stderr); c.stderr = nil }
	if c.process != nil { win32.CloseHandle(c.process); c.process = nil }
}
