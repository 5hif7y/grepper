// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
package grepper

import "core:os"
import "core:strings"
import "core:unicode/utf8"

// --hyperlink-format and --hostname-bin: grep-printer 0.2.2's hyperlink.rs and
// hyperlink_aliases.rs, and hiargs.rs's take_hyperlink_config, ripgrep 14.1.1. A hyperlink is
// an OSC 8 escape around a path (and the line number, when the format has {line}), written
// only when colours are, as termcolor's Ansi writer supports both. Fixes adopted from later
// releases: #3526 (bytes outside valid UTF-8 percent-encoded) and #3577 (the hostname buffer
// one byte longer than HOST_NAME_MAX).

Hyperlink_Part_Kind :: enum { Text, Host, WSL_Prefix, Path, Line, Column }

Hyperlink_Part :: struct {
	kind: Hyperlink_Part_Kind,
	text: string,
}

Hyperlink_Format :: struct {
	parts:          []Hyperlink_Part,
	line_dependent: bool,
}

// the process-wide configuration: the format and the environment's {host} and {wslprefix}
Hyperlink_Config :: struct {
	format:     Hyperlink_Format,
	host:       Maybe(string),
	wsl_prefix: Maybe(string),
}

hyperlink_config: Hyperlink_Config

// ripgrep 16.0.0's hyperlink/aliases.rs (14.1.1's with cursor and zed, F11), sorted by name
HYPERLINK_ALIASES := [?][2]string{
	{"cursor", "cursor://file{path}:{line}:{column}"},
	{"default", "file://{path}" when ODIN_OS == .Windows else "file://{host}{path}"},
	{"file", "file://{host}{path}"},
	{"grep+", "grep+://{path}:{line}"},
	{"kitty", "file://{host}{path}#{line}"},
	{"macvim", "mvim://open?url=file://{path}&line={line}&column={column}"},
	{"none", ""},
	{"textmate", "txmt://open?url=file://{path}&line={line}&column={column}"},
	{"vscode", "vscode://file{path}:{line}:{column}"},
	{"vscode-insiders", "vscode-insiders://file{path}:{line}:{column}"},
	{"vscodium", "vscodium://file{path}:{line}:{column}"},
	{"zed", "zed://file{path}:{line}:{column}"},
}

// HyperlinkFormat::from_str: an alias, or a format whose {name} are variables ({{ and }} are
// literal braces); "" when it is valid, else HyperlinkFormatError's text
hyperlink_format_parse :: proc(s: string) -> (f: Hyperlink_Format, err: string) {
	input := s
	for a in HYPERLINK_ALIASES {
		if a[0] == s { input = a[1]; break }
	}
	parts: [dynamic]Hyperlink_Part
	text: strings.Builder
	name: strings.Builder
	flush :: proc(parts: ^[dynamic]Hyperlink_Part, text: ^strings.Builder) {
		if strings.builder_len(text^) == 0 { return }
		append(parts, Hyperlink_Part{kind = .Text, text = strings.clone(strings.to_string(text^))})
		strings.builder_reset(text)
	}
	var :: proc(parts: ^[dynamic]Hyperlink_Part, text: ^strings.Builder, name: string) -> string {
		k: Hyperlink_Part_Kind
		switch name {
		case "host": k = .Host
		case "wslprefix": k = .WSL_Prefix
		case "path": k = .Path
		case "line": k = .Line
		case "column": k = .Column
		case:
			return strings.concatenate({"invalid hyperlink format variable: '", name, "', choose from: path, line, column, host, wslprefix"})
		}
		flush(parts, text)
		append(parts, Hyperlink_Part{kind = k})
		return ""
	}
	State :: enum { Verbatim, Verbatim_Close, Open, In_Var }
	state := State.Verbatim
	for ch in input {
		switch state {
		case .Verbatim:
			if ch == '{' { state = .Open } else if ch == '}' { state = .Verbatim_Close } else { strings.write_rune(&text, ch) }
		case .Verbatim_Close:
			if ch != '}' { return {}, "unopened variable: found '}' without a corresponding '{' preceding it" }
			strings.write_rune(&text, '}')
			state = .Verbatim
		case .Open:
			if ch == '{' {
				strings.write_rune(&text, '{')
				state = .Verbatim
			} else {
				strings.builder_reset(&name)
				if ch == '}' {
					if e := var(&parts, &text, ""); e != "" { return {}, e }
					state = .Verbatim
				} else {
					strings.write_rune(&name, ch)
					state = .In_Var
				}
			}
		case .In_Var:
			if ch == '}' {
				if e := var(&parts, &text, strings.to_string(name)); e != "" { return {}, e }
				state = .Verbatim
			} else {
				strings.write_rune(&name, ch)
			}
		}
	}
	switch state {
	case .Verbatim:
	case .Verbatim_Close: return {}, "unopened variable: found '}' without a corresponding '{' preceding it"
	case .Open, .In_Var: return {}, "unclosed variable: found '{' without a corresponding '}' following it"
	}
	flush(&parts, &text)
	f.parts = parts[:]
	// FormatBuilder::validate
	if len(f.parts) == 0 { return f, "" }
	has :: proc(f: Hyperlink_Format, k: Hyperlink_Part_Kind) -> bool {
		for p in f.parts { if p.kind == k { return true } }
		return false
	}
	all_text := true
	for p in f.parts { if p.kind != .Text { all_text = false } }
	if all_text {
		// in display priority, as 16.0.0 lists them: default and none first, then by name
		names: [dynamic]string
		append(&names, "default", "none")
		for a in HYPERLINK_ALIASES {
			if a[0] != "default" && a[0] != "none" { append(&names, a[0]) }
		}
		return {}, strings.concatenate({"at least a {path} variable is required in a hyperlink format, or otherwise use a valid alias: ", strings.join(names[:], ", ")})
	}
	if !has(f, .Path) { return {}, "the {path} variable is required in a hyperlink format" }
	if has(f, .Column) && !has(f, .Line) {
		return {}, "the hyperlink format contains a {column} variable, but no {line} variable is present"
	}
	// validate_scheme: the first part is text starting with [0-9A-Za-z+-.]+:
	invalid_scheme :: "the hyperlink format must start with a valid URL scheme, i.e., [0-9A-Za-z+-.]+:"
	if f.parts[0].kind != .Text { return {}, invalid_scheme }
	first := f.parts[0].text
	colon := strings.index_byte(first, ':')
	if colon <= 0 { return {}, invalid_scheme }
	for c in transmute([]u8)first[:colon] {
		switch c {
		case '0'..='9', 'A'..='Z', 'a'..='z', '+', '-', '.':
		case: return {}, invalid_scheme
		}
	}
	f.line_dependent = has(f, .Line)
	return f, ""
}

// take_hyperlink_config: the environment, once the format is known. The hostname is looked up
// only for a format that uses it (ripgrep looks it up on every run; the result is the same)
hyperlink_config_init :: proc(format: Hyperlink_Format, hostname_bin: string) {
	hyperlink_config.format = format
	hyperlink_config.host = hostname(hostname_bin)
	if h, ok := hyperlink_config.host.?; ok {
		log_debug("grepper::flags::hiargs", strings.concatenate({"found hostname for hyperlink configuration: ", h}, context.temp_allocator))
	}
	hyperlink_config.wsl_prefix = wsl_prefix()
	if w, ok := hyperlink_config.wsl_prefix.?; ok {
		log_debug("grepper::flags::hiargs", strings.concatenate({"found wsl_prefix for hyperlink configuration: ", w}, context.temp_allocator))
	}
	if log_debug_on() {
		log_debug("grepper::flags::hiargs", strings.concatenate({"hyperlink format: ", debug_str(hyperlink_format_display(format))}, context.temp_allocator))
	}
}

// HyperlinkFormat's Display: the text parts and {name} for each variable
hyperlink_format_display :: proc(f: Hyperlink_Format) -> string {
	b: strings.Builder
	strings.builder_init(&b, context.temp_allocator)
	for p in f.parts {
		switch p.kind {
		case .Text: strings.write_string(&b, p.text)
		case .Host: strings.write_string(&b, "{host}")
		case .WSL_Prefix: strings.write_string(&b, "{wslprefix}")
		case .Path: strings.write_string(&b, "{path}")
		case .Line: strings.write_string(&b, "{line}")
		case .Column: strings.write_string(&b, "{column}")
		}
	}
	return strings.to_string(b)
}

// hiargs.rs's hostname: the trimmed output of --hostname-bin (run with no arguments and stdin
// from the null device), else the platform's (gethostname, GetComputerNameExW)
hostname :: proc(bin: string) -> Maybe(string) {
	T :: "grepper::flags::hiargs"
	if bin == "" { return platform_hostname() }
	prog, rerr := resolve_binary(bin)
	if rerr != "" {
		log_debug(T, strings.concatenate({"failed to run command '", debug_path(bin), "' to get hostname (falling back to platform hostname): ", rerr}, context.temp_allocator))
		return platform_hostname()
	}
	null, nerr := hay_open("NUL" when ODIN_OS == .Windows else "/dev/null")
	if nerr != nil { return platform_hostname() }
	defer hay_close(null)
	r: Command_Reader
	if serr := command_reader_start(&r, []string{prog}, null); serr != "" {
		log_debug(T, strings.concatenate({"failed to spawn command '", debug_path(prog), "' to get hostname (falling back to platform hostname): ", serr}, context.temp_allocator))
		return platform_hostname()
	}
	defer command_reader_destroy(&r)
	out: [dynamic]u8
	buf: [4096]u8
	for {
		n, e := command_reader_read(&r, buf[:])
		if e != nil {
			msg := r.failure if e == os.General_Error.Invalid_Command && r.failure != "" else os_error_message(e)
			log_debug(T, strings.concatenate({"failed to read output from command '", debug_path(prog), "' to get hostname (falling back to platform hostname): ", msg}, context.temp_allocator))
			return platform_hostname()
		}
		if n == 0 { break }
		append(&out, ..buf[:n])
	}
	// io::read_to_string fails on bytes that are not UTF-8
	if !utf8.valid_string(string(out[:])) {
		log_debug(T, strings.concatenate({"failed to read output from command '", debug_path(prog), "' to get hostname (falling back to platform hostname): stream did not contain valid UTF-8"}, context.temp_allocator))
		return platform_hostname()
	}
	h := strings.trim_space(string(out[:]))
	if h == "" {
		log_debug(T, strings.concatenate({"output from command '", debug_path(prog), "' is empty after trimming leading and trailing whitespace (falling back to platform hostname)"}, context.temp_allocator))
		return platform_hostname()
	}
	return strings.clone(h)
}

// the {wslprefix} variable: wsl$/ and the WSL distribution's name, on Unix only
wsl_prefix :: proc() -> Maybe(string) {
	when ODIN_OS == .Windows {
		return nil
	} else {
		distro, ok := os.lookup_env("WSL_DISTRO_NAME", context.allocator)
		if !ok { return nil }
		if !utf8.valid_string(distro) {
			log_debug("grepper::flags::hiargs", strings.concatenate({"found WSL_DISTRO_NAME=", debug_path(distro), ", but value is not UTF-8"}, context.temp_allocator))
			return nil
		}
		return strings.concatenate({"wsl$/", distro})
	}
}

// whether hyperlinks are written to this output: a format, and colours (Interpolator::begin)
hyperlink_active :: #force_inline proc(o: ^Out) -> bool {
	return o.color && len(hyperlink_config.format.parts) > 0
}

// a sink's {path}: computed once, on first use (PrinterPath's OnceCell)
Hyperlink_Path :: struct {
	src:  string,
	done: bool,
	ok:   bool,
	path: []u8,
}

// HyperlinkPath::from_path: the canonical path (an absolute one starting with /; on Windows
// \\?\C:\ becomes /C:\ and \\?\UNC\server\ //server\), percent-encoded
hyperlink_path :: proc(hp: ^Hyperlink_Path) -> (path: []u8, ok: bool) {
	if !hp.done {
		hp.done = true
		if canon, cok := canonical_hyperlink_path(hp.src); cok {
			hp.path = hyperlink_encode(canon)
			hp.ok = true
		}
	}
	return hp.path, hp.ok
}

// HyperlinkPath::encode: unreserved ASCII, / and : as they are, valid UTF-8 past ASCII as it
// is, \ as / on Windows; every other byte, and every byte outside valid UTF-8, as %XX
hyperlink_encode :: proc(input: []u8) -> []u8 {
	HEX := "0123456789ABCDEF"
	out := make([dynamic]u8, 0, len(input), context.temp_allocator)
	i := 0
	for i < len(input) {
		b := input[i]
		if b >= 0x80 {
			r, size := utf8.decode_rune(input[i:])
			if r != utf8.RUNE_ERROR || size > 1 {
				append(&out, ..input[i:i + size])
				i += size
				continue
			}
		}
		switch b {
		case '0'..='9', 'A'..='Z', 'a'..='z', '/', ':', '-', '.', '_', '~':
			append(&out, b)
		case:
			if ODIN_OS == .Windows && b == '\\' {
				append(&out, '/')
			} else {
				append(&out, u8('%'), HEX[b >> 4], HEX[b & 0xf])
			}
		}
		i += 1
	}
	return out[:]
}

// Interpolator::begin: the format with its variables filled in, as an OSC 8 opening (line
// and column default to 1); false when nothing was written
hyperlink_begin :: proc(o: ^Out, hp: ^Hyperlink_Path, line: Maybe(int), column: Maybe(int)) -> bool {
	if !hyperlink_active(o) { return false }
	path := hyperlink_path(hp) or_return
	out_str(o, "\x1b]8;;")
	for p in hyperlink_config.format.parts {
		switch p.kind {
		case .Text: out_str(o, p.text)
		case .Host: if h, ok := hyperlink_config.host.?; ok { out_str(o, h) }
		case .WSL_Prefix: if w, ok := hyperlink_config.wsl_prefix.?; ok { out_str(o, w) }
		case .Path: out_write(o, path)
		case .Line: out_decimal(o, u64(line.? or_else 1))
		case .Column: out_decimal(o, u64(column.? or_else 1))
		}
	}
	out_str(o, "\x1b\\")
	return true
}

// Interpolator::finish: the OSC 8 closing, when begin wrote an opening
hyperlink_end :: #force_inline proc(o: ^Out, active: bool) {
	if active { out_str(o, "\x1b]8;;\x1b\\") }
}
