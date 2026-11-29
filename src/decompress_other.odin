// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
#+build !windows
package grepper

import "core:c"
import "core:fmt"
import "core:strings"
import "core:sys/posix"

// A child spawned as std::process::Command does on Unix when nothing stops it from using
// posix_spawn: posix_spawnp (PATH looked up for a name without '/'), stdout and stderr dup2'd
// onto pipes made with O_CLOEXEC, stdin inherited or dup2'd from a file, an empty signal mask.
// The errno an exec fails with comes back from posix_spawnp, so the message is std's ("No
// such file or directory (os error 2)", "Permission denied (os error 13)"); Odin's
// os.process_start reports every unexecutable path as not found. grepper ignores SIGPIPE
// (stdout_init), and the child gets the default back through POSIX_SPAWN_SETSIGDEF, as std
// resets it, so one stopped early dies of it with nothing on stderr.

Child :: struct {
	pid:    posix.pid_t,
	stdout: posix.FD,
	stderr: posix.FD,
}

foreign import libc "system:c"

@(private="file", default_calling_convention="c")
foreign libc {
	posix_spawn_file_actions_init :: proc(fa: rawptr) -> c.int ---
	posix_spawn_file_actions_destroy :: proc(fa: rawptr) -> c.int ---
	posix_spawn_file_actions_adddup2 :: proc(fa: rawptr, fd, newfd: c.int) -> c.int ---
	posix_spawnattr_init :: proc(attr: rawptr) -> c.int ---
	posix_spawnattr_destroy :: proc(attr: rawptr) -> c.int ---
	posix_spawnattr_setflags :: proc(attr: rawptr, flags: c.short) -> c.int ---
	posix_spawnattr_setsigmask :: proc(attr: rawptr, mask: rawptr) -> c.int ---
	posix_spawnattr_setsigdefault :: proc(attr: rawptr, set: ^posix.sigset_t) -> c.int ---
	pipe2 :: proc(fds: ^[2]c.int, flags: c.int) -> c.int ---
}

@(private="file") POSIX_SPAWN_SETSIGMASK :: 0x08 when ODIN_OS == .Linux else 0x08
@(private="file") POSIX_SPAWN_SETSIGDEF :: 0x04 when ODIN_OS == .Linux else 0x04
@(private="file") O_CLOEXEC :: 0o2000000 when ODIN_OS == .Linux else 0x01000000

// io::Error's Display for an OS error: strerror_r's text, then " (os error N)"
errno_message :: proc(e: posix.Errno) -> string {
	return fmt.tprintf("%s (os error %d)", posix.strerror(e), int(e))
}

child_spawn :: proc(argv: []string, stdin: Maybe(Hay_File) = nil) -> (ch: Child, err: string) {
	cargs := make([]cstring, len(argv) + 1, context.temp_allocator)
	for a, i in argv { cargs[i] = strings.clone_to_cstring(a, context.temp_allocator) }
	out, errp: [2]c.int
	if pipe2(&out, O_CLOEXEC) != 0 { return {}, errno_message(posix.errno()) }
	if pipe2(&errp, O_CLOEXEC) != 0 {
		e := posix.errno()
		posix.close(posix.FD(out[0])); posix.close(posix.FD(out[1]))
		return {}, errno_message(e)
	}
	// opaque storage, larger than glibc's x86-64 sizes: posix_spawn_file_actions_t 80 bytes,
	// posix_spawnattr_t 336, sigset_t 128 (left empty)
	Opaque :: struct #align(16) { b: [512]u8 }
	fa, attr, mask: Opaque
	posix_spawn_file_actions_init(&fa)
	posix_spawnattr_init(&attr)
	if f, ok := stdin.?; ok { posix_spawn_file_actions_adddup2(&fa, c.int(f), 0) }
	posix_spawn_file_actions_adddup2(&fa, out[1], 1)
	posix_spawn_file_actions_adddup2(&fa, errp[1], 2)
	posix_spawnattr_setsigmask(&attr, &mask)
	pipe_default: posix.sigset_t
	posix.sigemptyset(&pipe_default)
	posix.sigaddset(&pipe_default, .SIGPIPE)
	posix_spawnattr_setsigdefault(&attr, &pipe_default)
	posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF)
	pid: posix.pid_t
	e := posix.posix_spawnp(&pid, cargs[0], &fa, &attr, raw_data(cargs), posix.environ)
	posix_spawn_file_actions_destroy(&fa)
	posix_spawnattr_destroy(&attr)
	posix.close(posix.FD(out[1]))
	posix.close(posix.FD(errp[1]))
	if e != .NONE {
		posix.close(posix.FD(out[0])); posix.close(posix.FD(errp[0]))
		return {}, errno_message(e)
	}
	return Child{pid = pid, stdout = posix.FD(out[0]), stderr = posix.FD(errp[0])}, ""
}

// read(2), retried when a signal interrupts it
child_read :: proc(fd: posix.FD, buf: []u8) -> (n: int, err: Maybe(string)) {
	if len(buf) == 0 { return 0, nil }
	for {
		r := posix.read(fd, raw_data(buf), uint(len(buf)))
		if r >= 0 { return int(r), nil }
		if e := posix.errno(); e != .EINTR { return 0, errno_message(e) }
	}
}

child_close_stdout :: proc(ch: ^Child) {
	if ch.stdout >= 0 { posix.close(ch.stdout); ch.stdout = -1 }
}

// Child::wait, then ExitStatus::success: exited with 0 (a signal is a failure)
child_wait :: proc(ch: ^Child) -> (success: bool, err: Maybe(string)) {
	status: c.int
	for {
		if posix.waitpid(ch.pid, &status, {}) >= 0 { break }
		if e := posix.errno(); e != .EINTR { return false, errno_message(e) }
	}
	return posix.WIFEXITED(status) && posix.WEXITSTATUS(status) == 0, nil
}

child_release :: proc(ch: ^Child) {
	child_close_stdout(ch)
	if ch.stderr >= 0 { posix.close(ch.stderr); ch.stderr = -1 }
}
