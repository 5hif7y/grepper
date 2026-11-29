// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
package grepper

import "core:fmt"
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
	Resolved :: struct { prog, bin, err: string, ok: bool }
	add :: proc(m: ^Decompression_Matcher, glob: string, magic: []u8, args: []string) {
		@(static) cache: [8]Resolved
		@(static) cached: int
		r := Resolved{prog = ""}
		for c in cache[:cached] {
			if c.prog == args[0] { r = c; break }
		}
		if r.prog == "" {
			bin, err := resolve_binary(args[0])
			r = Resolved{args[0], bin, err, err == ""}
			cache[cached] = r
			cached += 1
		}
		if !r.ok {
			// DecompressionMatcherBuilder::add: the lookup's error, one per rule
			if log_debug_on() { log_debug("grep_cli::decompress", r.err) }
			return
		}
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
	// the rules' glob set: every glob is *.ext, globset's extension strategy
	if log_debug_on() && len(m.commands) > 0 {
		exts := make(map[string]bool, allocator = context.temp_allocator)
		for c in m.commands { exts[c.ext] = true }
		log_debug("globset", fmt.tprintf("built glob set; 0 literals, 0 basenames, %d extensions, 0 prefixes, 0 suffixes, 0 required extensions, 0 regexes", len(exts)))
	}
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

// CommandReaderBuilder::build: the command spawned with stdout and stderr piped (stdin from
// the file when given), stderr read on a thread; "" or the spawn's io::Error text
command_reader_start :: proc(r: ^Command_Reader, argv: []string, stdin: Maybe(Hay_File) = nil) -> string {
	child, err := child_spawn(argv, stdin)
	if err != "" { return err }
	r^ = Command_Reader{child = child, open = true}
	r.stderr_t = thread.create_and_start_with_poly_data(r, proc(r: ^Command_Reader) {
		buf: [4096]u8
		for {
			n, e := child_read(r.child.stderr, buf[:])
			if e != nil || n == 0 { break }
			append(&r.stderr, ..buf[:n])
		}
	})
	return ""
}

// a decompression rule's command line: its program and flags, then the path
decompression_argv :: proc(c: ^Decompression_Command, path: string) -> []string {
	argv := make([]string, len(c.args) + 2, context.temp_allocator)
	argv[0] = c.bin
	copy(argv[1:], c.args)
	argv[len(argv) - 1] = path
	return argv
}

// CommandReader::read; an error (a failed read, or close's verdict at EOF) is left in failure
command_reader_read :: proc(r: ^Command_Reader, buf: []u8) -> (n: int, err: os.Error) {
	if !r.open { return 0, nil }
	n2, e := child_read(r.child.stdout, buf)
	if msg, bad := e.?; bad {
		r.failure = msg
		return 0, os.General_Error.Invalid_Command
	}
	n = n2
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
	if msg, bad := werr.?; bad {
		r.failure = msg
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

// grep-cli's resolve_binary: on Windows the program is looked up in PATH unless absolute (a
// file that is not a directory, then with .com and .exe when the name has no extension);
// elsewhere the name is kept and the spawn searches PATH. "" or grep-cli's error
resolve_binary :: proc(prog: string) -> (bin: string, err: string) {
	when ODIN_OS != .Windows {
		return prog, ""
	} else {
		if path_is_absolute(prog) { return prog, "" }
		path, found := os.lookup_env("PATH", context.allocator)
		if !found { return "", "system PATH environment variable not found" }
		for dir in split_paths(path) {
			if dir == "" { continue }
			abs := path_join(dir, prog)
			if is_exe(abs) { return abs, "" }
			if !has_extension(abs) {
				for ext in ([]string{".com", ".exe"}) {
					with := strings.concatenate({abs, ext})
					if is_exe(with) { return with, "" }
				}
			}
		}
		return "", strings.concatenate({prog, ": could not find executable in PATH"})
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

	// Path::is_absolute: a prefix and a root (C:\ or C:/, or a UNC or verbatim prefix)
	@(private="file")
	path_is_absolute :: proc(p: string) -> bool {
		if len(p) >= 3 && ((p[0] | 0x20) >= 'a' && (p[0] | 0x20) <= 'z') && p[1] == ':' && is_sep(p[2]) { return true }
		return len(p) >= 2 && is_sep(p[0]) && is_sep(p[1])
	}

	@(private="file")
	is_sep :: proc(b: u8) -> bool { return b == '/' || b == 0x5C }   // '/' or a backslash

	// Path::extension is some: a '.' in the file name after its first byte (and not "..")
	@(private="file")
	has_extension :: proc(p: string) -> bool {
		name := p
		for i := len(p) - 1; i >= 0; i -= 1 {
			if is_sep(p[i]) { name = p[i + 1:]; break }
		}
		if name == ".." { return false }
		return strings.last_index_byte(name, '.') > 0
	}

	// Path::metadata, then !is_dir (src/decompress_windows.odin)
	@(private="file")
	is_exe :: proc(path: string) -> bool { return path_exists_not_dir(path) }
}

// The command as ripgrep's messages show it: Command's Debug, the program then each argument,
// each an OsStr's Debug: in quotes, every character as char::escape_debug writes it (\0 \t \r
// \n \\ \" escaped, a grapheme extended or unprintable character, General_Category Cc Cf Cs Co
// Cn Zl Zp or a Zs other than the space, as \u{hex}), and on Unix each byte of invalid UTF-8
// as \xNN (Utf8Chunks). The single quote is escaped on Windows only: the official 14.1.1
// build's std escaped it (char::escape_debug), the std ripgrep builds with on Linux does not
// (str's Debug, escape_single_quote off); both checked against the binaries.
command_debug :: proc(argv: []string) -> string {
	b: strings.Builder
	strings.builder_init(&b, context.temp_allocator)
	for a, i in argv {
		if i > 0 { strings.write_byte(&b, ' ') }
		strings.write_byte(&b, '"')
		for j := 0; j < len(a); {
			r, size := utf8.decode_rune(a[j:])
			if r == utf8.RUNE_ERROR && size <= 1 {
				n := max(1, utf8_decode_lossy_len(transmute([]u8)a[j:]))
				for x in transmute([]u8)a[j:j + n] {
					strings.write_string(&b, `\x`)
					fmt.sbprintf(&b, "%02X", x)
				}
				j += n
				continue
			}
			j += size
			switch r {
			case 0: strings.write_string(&b, `\0`)
			case '\t': strings.write_string(&b, `\t`)
			case '\r': strings.write_string(&b, `\r`)
			case '\n': strings.write_string(&b, `\n`)
			case 0x5C: strings.write_string(&b, `\\`)
			case '"': strings.write_string(&b, `\"`)
			case:
				if r == 0x27 && ODIN_OS == .Windows {
					strings.write_string(&b, `\'`)
				} else if rune_in_table(UT_PROPERTY_BOOL_RANGES[:], UT_PROPERTY_BOOL[:], "Grapheme_Extend", r) || !rune_is_printable(r) {
					strings.write_string(&b, `\u{`)
					fmt.sbprintf(&b, "%x", r)
					strings.write_byte(&b, '}')
				} else {
					strings.write_rune(&b, r)
				}
			}
		}
		strings.write_byte(&b, '"')
	}
	return strings.to_string(b)
}

@(private="file")
rune_in_table :: proc(ranges: [][2]rune, index: []Unicode_Named, name: string, r: rune) -> bool {
	for e in index {
		if e.name != name { continue }
		rs := ranges[e.start:e.start + e.count]
		lo, hi := 0, len(rs)
		for lo < hi {
			mid := (lo + hi) / 2
			if r < rs[mid][0] { hi = mid } else if r > rs[mid][1] { lo = mid + 1 } else { return true }
		}
		return false
	}
	return false
}

// core::unicode::printable's verdict, from the categories its generator leaves out
@(private="file")
rune_is_printable :: proc(r: rune) -> bool {
	if r >= 0x20 && r < 0x7F { return true }
	if r < 0x20 || r == 0x7F { return false }
	for gc in ([]string{"Control", "Format", "Surrogate", "Private_Use", "Unassigned", "Line_Separator", "Paragraph_Separator", "Space_Separator"}) {
		if rune_in_table(UT_GENERAL_CATEGORY_RANGES[:], UT_GENERAL_CATEGORY[:], gc, r) { return false }
	}
	return true
}
