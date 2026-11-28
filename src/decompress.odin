// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
package grepper

import "core:os"
import "core:strings"
import "core:thread"
import "core:unicode"
import "core:unicode/utf8"

// -z/--search-zip: grep-cli 0.1.10's decompress.rs and process.rs (ripgrep 14.1.1). A file
// whose name matches a rule is searched through the rule's command, its stdout read as the
// haystack. Two fixes from ripgrep 16.0.0:
// - #3222 (4065a9e): each command's flags end with "--", so a path that starts with '-' is
//   not taken for an option;
// - #3342 (76b7708): a file no rule's name matches is checked for a compressed format's magic
//   number in its first 8 bytes, and either goes through that rule's command or is searched as
//   it is, through a reader that hands those 8 bytes out first.

Decompression_Command :: struct {
	ext:   string,   // the rule's glob "*.ext": globset's extension strategy (case sensitive)
	magic: []u8,     // nil for LZMA and Brotli, which have no reliable one
	bin:   string,
	args:  []string,
}

Decompression_Matcher :: struct {
	commands: [dynamic]Decompression_Command,
}

// default_decompression_commands: a rule whose binary does not resolve is left out (on Windows
// only; elsewhere the name is spawned as it is, and a failed spawn searches the file itself)
decompression_matcher_new :: proc() -> (m: Decompression_Matcher) {
	@(static, rodata) GZIP := [?]string{"gzip", "-d", "-c", "--"}
	@(static, rodata) BZIP := [?]string{"bzip2", "-d", "-c", "--"}
	@(static, rodata) XZ := [?]string{"xz", "-d", "-c", "--"}
	@(static, rodata) LZ4 := [?]string{"lz4", "-d", "-c", "--"}
	@(static, rodata) LZMA := [?]string{"xz", "--format=lzma", "-d", "-c", "--"}
	@(static, rodata) BROTLI := [?]string{"brotli", "-d", "-c", "--"}
	@(static, rodata) ZSTD := [?]string{"zstd", "-q", "-d", "-c", "--"}
	@(static, rodata) UNCOMPRESS := [?]string{"uncompress", "-c", "--"}
	// one lookup per program: the 12 rules name 7 (ripgrep looks each rule's up, with the
	// same answer, since PATH does not change in between)
	Resolved :: struct { prog, bin: string, ok: bool }
	add :: proc(m: ^Decompression_Matcher, glob: string, magic: []u8, args: []string) {
		@(static) cache: [8]Resolved
		@(static) cached: int
		r := Resolved{prog = ""}
		for c in cache[:cached] {
			if c.prog == args[0] { r = c; break }
		}
		if r.prog == "" {
			bin, ok := resolve_binary(args[0])
			r = Resolved{args[0], bin, ok}
			cache[cached] = r
			cached += 1
		}
		if !r.ok { return }
		bin := r.bin
		append(&m.commands, Decompression_Command{ext = glob[1:], magic = magic, bin = bin, args = args[1:]})
	}
	@(static, rodata) MAGIC_GZIP := [?]u8{0x1F, 0x8B}
	@(static, rodata) MAGIC_BZIP := [?]u8{'B', 'Z', 'h'}
	@(static, rodata) MAGIC_XZ := [?]u8{0xFD, '7', 'z', 'X', 'Z', 0x00}
	@(static, rodata) MAGIC_LZ4 := [?]u8{0x04, 0x22, 0x4D, 0x18}
	@(static, rodata) MAGIC_ZSTD := [?]u8{0x28, 0xB5, 0x2F, 0xFD}
	@(static, rodata) MAGIC_Z := [?]u8{0x1F, 0x9D}
	add(&m, "*.gz", MAGIC_GZIP[:], GZIP[:])
	add(&m, "*.tgz", MAGIC_GZIP[:], GZIP[:])
	add(&m, "*.bz2", MAGIC_BZIP[:], BZIP[:])
	add(&m, "*.tbz2", MAGIC_BZIP[:], BZIP[:])
	add(&m, "*.xz", MAGIC_XZ[:], XZ[:])
	add(&m, "*.txz", MAGIC_XZ[:], XZ[:])
	add(&m, "*.lz4", MAGIC_LZ4[:], LZ4[:])
	add(&m, "*.lzma", nil, LZMA[:])
	add(&m, "*.br", nil, BROTLI[:])
	add(&m, "*.zst", MAGIC_ZSTD[:], ZSTD[:])
	add(&m, "*.zstd", MAGIC_ZSTD[:], ZSTD[:])
	add(&m, "*.Z", MAGIC_Z[:], UNCOMPRESS[:])
	return
}

// globset's file_name_ext: from the last '.' of the path's last component
@(private="file")
path_ext :: proc(path: string) -> string {
	name := path
	for i := len(path) - 1; i >= 0; i -= 1 {
		if path[i] == '/' || (ODIN_OS == .Windows && path[i] == '\\') { name = path[i + 1:]; break }
	}
	if dot := strings.last_index_byte(name, '.'); dot >= 0 { return name[dot:] }
	return ""
}

// DecompressionMatcher::command: the last rule that matches
decompression_command :: proc(m: ^Decompression_Matcher, path: string) -> ^Decompression_Command {
	ext := path_ext(path)
	if ext == "" { return nil }
	#reverse for &c in m.commands {
		if c.ext == ext { return &c }
	}
	return nil
}

decompression_has_magic_rules :: proc(m: ^Decompression_Matcher) -> bool {
	for c in m.commands { if c.magic != nil { return true } }
	return false
}

// command_by_magic: the first rule whose magic number starts the header
decompression_command_by_magic :: proc(m: ^Decompression_Matcher, header: []u8) -> ^Decompression_Command {
	for &c in m.commands {
		if c.magic != nil && len(header) >= len(c.magic) && string(header[:len(c.magic)]) == string(c.magic) {
			return &c
		}
	}
	return nil
}

// CommandReader: the child's stdout, its stderr read on a thread (async_stderr, as ripgrep
// builds it), and close's verdict on the exit status
Command_Reader :: struct {
	child:      Child,
	open:       bool,      // child.stdout is Some
	eof:        bool,
	stderr:     [dynamic]u8,
	stderr_t:   ^thread.Thread,
	failure:    string,    // the CommandError a read or close returned, as ripgrep displays it
}

// CommandReaderBuilder::build; false when the spawn fails (the caller falls back to the file)
command_reader_start :: proc(r: ^Command_Reader, c: ^Decompression_Command, path: string) -> bool {
	argv := make([]string, len(c.args) + 2, context.temp_allocator)
	argv[0] = c.bin
	copy(argv[1:], c.args)
	argv[len(argv) - 1] = path
	child, ok := child_spawn(argv)
	if !ok { return false }
	r^ = Command_Reader{child = child, open = true}
	r.stderr_t = thread.create_and_start_with_poly_data(r, proc(r: ^Command_Reader) {
		buf: [4096]u8
		for {
			n := child_read(r.child.stderr, buf[:]) or_break
			if n == 0 { break }
			append(&r.stderr, ..buf[:n])
		}
	})
	return true
}

// CommandReader::read
command_reader_read :: proc(r: ^Command_Reader, buf: []u8) -> (n: int, err: os.Error) {
	if !r.open { return 0, nil }
	n = child_read(r.child.stdout, buf) or_return
	if n == 0 {
		r.eof = true
		if !command_reader_close(r) { return 0, os.General_Error.Invalid_Command }
	}
	return
}

// CommandReader::close: false (with failure set) for an unsuccessful exit, unless the search
// stopped before EOF and stderr is empty (the child most likely died of the broken pipe)
command_reader_close :: proc(r: ^Command_Reader) -> bool {
	if !r.open { return true }
	r.open = false
	child_close_stdout(&r.child)
	success, werr := child_wait(&r.child)
	thread.join(r.stderr_t)
	if werr != nil {
		r.failure = os_error_message(werr)
		return false
	}
	if success { return true }
	if !r.eof && len(r.stderr) == 0 { return true }
	r.failure = command_error_stderr(r.stderr[:])
	return false
}

command_reader_destroy :: proc(r: ^Command_Reader) {
	command_reader_close(r)
	child_release(&r.child)
	thread.destroy(r.stderr_t)
	delete(r.stderr)
}

// CommandError's Display for Stderr: String::from_utf8_lossy, trimmed, between two lines of
// 79 dashes
@(private="file")
command_error_stderr :: proc(bytes: []u8) -> string {
	b: strings.Builder
	strings.builder_init(&b, context.temp_allocator)
	for i := 0; i < len(bytes); {
		n := utf8_decode_lossy_len(bytes[i:])
		if r, size := utf8.decode_rune(bytes[i:i + n]); r == utf8.RUNE_ERROR && size <= 1 {
			strings.write_string(&b, "�")
		} else {
			strings.write_bytes(&b, bytes[i:i + n])
		}
		i += n
	}
	msg := strings.trim_right_proc(strings.trim_left_proc(strings.to_string(b), unicode.is_white_space), unicode.is_white_space)
	if msg == "" { return "<stderr is empty>" }
	div := strings.repeat("-", 79, context.temp_allocator)
	return strings.concatenate({"\n", div, "\n", msg, "\n", div}, context.temp_allocator)
}

// try_resolve_binary: on Windows the program is looked up in PATH as ripgrep does (a file that
// is not a directory, then with .com and .exe when the name has no extension); elsewhere the
// name is kept and the spawn searches PATH
resolve_binary :: proc(prog: string) -> (string, bool) {
	when ODIN_OS != .Windows {
		return prog, true
	} else {
		path, found := os.lookup_env("PATH", context.allocator)
		if !found { return "", false }
		for dir in split_paths(path) {
			if dir == "" { continue }
			abs := path_join(dir, prog)
			if is_exe(abs) { return abs, true }
			if path_ext(abs) == "" {
				for ext in ([]string{".com", ".exe"}) {
					with := strings.concatenate({abs, ext})
					if is_exe(with) { return with, true }
				}
			}
		}
		return "", false
	}
}

when ODIN_OS == .Windows {
	// std::env::split_paths on Windows: ';' separates, double quotes group and are dropped
	@(private="file")
	split_paths :: proc(s: string) -> [dynamic]string {
		out: [dynamic]string
		cur: strings.Builder
		in_quote := false
		for i in 0 ..< len(s) {
			switch {
			case s[i] == '"': in_quote = !in_quote
			case s[i] == ';' && !in_quote:
				append(&out, strings.clone(strings.to_string(cur)))
				strings.builder_reset(&cur)
			case: strings.write_byte(&cur, s[i])
			}
		}
		append(&out, strings.clone(strings.to_string(cur)))
		return out
	}

	// Path::join: a separator unless the directory already ends with one
	@(private="file")
	path_join :: proc(dir, name: string) -> string {
		last := dir[len(dir) - 1]
		if last == '\\' || last == '/' { return strings.concatenate({dir, name}) }
		return strings.concatenate({dir, "\\", name})
	}

	// Path::metadata, then !is_dir (src/decompress_windows.odin)
	@(private="file")
	is_exe :: proc(path: string) -> bool { return path_exists_not_dir(path) }
}
