// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
#+build !windows
package grepper

import "core:os"

// A child spawned with stdout and stderr piped and stdin inherited, as std::process::Command
// does: Odin's os.process_start (fork and execve, the program looked up in PATH), over pipes
// made with O_CLOEXEC, so no other child inherits them. The child keeps the default SIGPIPE,
// as std leaves it, so one stopped early dies of it with nothing on stderr.

Child :: struct {
	process: os.Process,
	stdout:  ^os.File,
	stderr:  ^os.File,
}

child_spawn :: proc(argv: []string) -> (c: Child, ok: bool) {
	out_r, out_w, e1 := os.pipe()
	if e1 != nil { return }
	err_r, err_w, e2 := os.pipe()
	if e2 != nil {
		os.close(out_r); os.close(out_w)
		return
	}
	p, e3 := os.process_start(os.Process_Desc{command = argv, stdin = os.stdin, stdout = out_w, stderr = err_w})
	os.close(out_w)
	os.close(err_w)
	if e3 != nil {
		os.close(out_r); os.close(err_r)
		return
	}
	return Child{process = p, stdout = out_r, stderr = err_r}, true
}

child_read :: proc(f: ^os.File, buf: []u8) -> (n: int, err: os.Error) {
	if len(buf) == 0 { return 0, nil }
	for {
		n, err = os.read(f, buf)
		if err == .EOF { return 0, nil }
		if err != nil && err != os.Platform_Error(4) { return }   // EINTR is retried
		if err == nil { return }
	}
}

child_close_stdout :: proc(c: ^Child) {
	if c.stdout != nil { os.close(c.stdout); c.stdout = nil }
}

child_wait :: proc(c: ^Child) -> (success: bool, err: os.Error) {
	st := os.process_wait(c.process) or_return
	return st.success, nil   // exited with 0 (a signal is a failure); the wait reaps it
}

child_release :: proc(c: ^Child) {
	child_close_stdout(c)
	if c.stderr != nil { os.close(c.stderr); c.stderr = nil }
}
