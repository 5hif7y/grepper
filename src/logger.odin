// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
package grepper

import "core:fmt"
import "core:os"
import "base:runtime"
import "core:strings"
import "core:sync"
import "core:unicode/utf8"

// --debug and --trace: ripgrep 14.1.1's logger (crates/core/logger.rs) and the log::debug!
// and log::trace! calls of the crates grepper ports, with their messages. A line is
// `grepper: LEVEL|target|location: message`: the target is ripgrep's module path with `rg`
// read as `grepper` (the crates' own names kept), and the location is grepper's own source
// line, not ripgrep's (docs/PARITY.md).

Log_Level :: enum { Off, Debug, Trace }

log_level: Log_Level
log_lock: sync.Mutex

log_debug_on :: #force_inline proc() -> bool { return log_level >= .Debug }
log_trace_on :: #force_inline proc() -> bool { return log_level >= .Trace }

log_debug :: proc(target: string, msg: string, loc := #caller_location) {
	if log_level >= .Debug { log_write("DEBUG", target, msg, loc) }
}

log_trace :: proc(target: string, msg: string, loc := #caller_location) {
	if log_level >= .Trace { log_write("TRACE", target, msg, loc) }
}

@(private = "file")
log_write :: proc(level: string, target: string, msg: string, loc: runtime.Source_Code_Location) {
	file := loc.file_path
	if i := strings.last_index(file, "/src/"); i >= 0 { file = file[i + 1:] }
	if i := strings.last_index(file, "\\src\\"); i >= 0 { file = file[i + 1:] }
	b: strings.Builder
	strings.builder_init(&b, context.temp_allocator)
	fmt.sbprintf(&b, "grepper: %s|%s|%s:%d: ", level, target, file, loc.line)
	write_lossy(&b, msg)
	strings.write_byte(&b, '\n')
	sync.lock(&log_lock)
	os.write(os.stderr, b.buf[:])
	sync.unlock(&log_lock)
}

// whether Rust's Debug escapes this code point past ASCII (not printable, or a grapheme
// extender: DEBUG_ESCAPED, read from ripgrep itself by tools/debug_escape)
@(private = "file")
debug_escaped :: proc(c: rune) -> bool {
	lo, hi := 0, len(DEBUG_ESCAPED)
	for lo < hi {
		m := (lo + hi) / 2
		r := DEBUG_ESCAPED[m]
		if u32(c) < r[0] { hi = m } else if u32(c) > r[1] { lo = m + 1 } else { return true }
	}
	return false
}

// char::escape_debug_ext: \0 \t \r \n \\, the quotes asked for, \u{..} for ASCII controls and
// what debug_escaped says, the character itself otherwise
write_escape_debug :: proc(b: ^strings.Builder, c: rune, single_quote, double_quote: bool) {
	switch c {
	case 0: strings.write_string(b, `\0`)
	case '\t': strings.write_string(b, `\t`)
	case '\r': strings.write_string(b, `\r`)
	case '\n': strings.write_string(b, `\n`)
	case '\\': strings.write_string(b, `\\`)
	case '\'':
		if single_quote { strings.write_string(b, `\'`) } else { strings.write_byte(b, '\'') }
	case '"':
		if double_quote { strings.write_string(b, `\"`) } else { strings.write_byte(b, '"') }
	case:
		if c < 0x20 || c == 0x7f || (c >= 0x80 && debug_escaped(c)) {
			// written by hand: fmt reads a brace after % as an option
			HEX := "0123456789abcdef"
			digits: [8]u8
			n := 0
			for v := u32(c); ; v >>= 4 {
				digits[n] = HEX[v & 0xf]
				n += 1
				if v < 16 { break }
			}
			strings.write_string(b, `\u{`)
			for k := n - 1; k >= 0; k -= 1 { strings.write_byte(b, digits[k]) }
			strings.write_byte(b, '}')
		} else {
			strings.write_rune(b, c)
		}
	}
}

// Debug for str and String: the text in double quotes, escape_debug with the single quote
// left alone
debug_str :: proc(s: string) -> string {
	b: strings.Builder
	strings.builder_init(&b, context.temp_allocator)
	strings.write_byte(&b, '"')
	for c in s { write_escape_debug(&b, c, false, true) }
	strings.write_byte(&b, '"')
	return strings.to_string(b)
}

// Debug for Path and OsStr. On Windows (Wtf8's Debug) as a str. On Unix (Utf8Chunks's Debug):
// \0, ASCII through escape_ascii (\t \r \n \\ \' \" and \xNN), other characters through
// escape_debug, each byte outside valid UTF-8 as \xNN.
debug_path :: proc(p: string) -> string {
	when ODIN_OS == .Windows {
		return debug_str(p)
	} else {
		b: strings.Builder
		strings.builder_init(&b, context.temp_allocator)
		strings.write_byte(&b, '"')
		for i := 0; i < len(p); {
			c, size := utf8.decode_rune(p[i:])
			if c == utf8.RUNE_ERROR && size <= 1 {
				fmt.sbprintf(&b, "\\x%02X", p[i])
				i += 1
				continue
			}
			i += size
			switch c {
			case 0: strings.write_string(&b, `\0`)
			case '\t': strings.write_string(&b, `\t`)
			case '\r': strings.write_string(&b, `\r`)
			case '\n': strings.write_string(&b, `\n`)
			case '\\': strings.write_string(&b, `\\`)
			case '\'': strings.write_string(&b, `\'`)
			case '"': strings.write_string(&b, `\"`)
			case 0x01..=0x1f, 0x7f: fmt.sbprintf(&b, "\\x%02x", u32(c))
			case: write_escape_debug(&b, c, true, true)
			}
		}
		strings.write_byte(&b, '"')
		return strings.to_string(b)
	}
}

// regex-syntax's debug::Bytes: UTF-8 shown as characters (escape_debug, both quotes), \0, the
// controls \x01-\x08 \x0b \x0c \x0e-\x19 \x7f as \xNN, any other byte as \xNN, in quotes
debug_bytes :: proc(bytes: []u8) -> string {
	b: strings.Builder
	strings.builder_init(&b, context.temp_allocator)
	strings.write_byte(&b, '"')
	for i := 0; i < len(bytes); {
		c, size := utf8.decode_rune(bytes[i:])
		if c == utf8.RUNE_ERROR && size <= 1 {
			fmt.sbprintf(&b, "\\x%02x", bytes[i])
			i += 1
			continue
		}
		i += size
		switch c {
		case 0: strings.write_string(&b, `\0`)
		case 0x01..=0x08, 0x0b, 0x0c, 0x0e..=0x19, 0x7f: fmt.sbprintf(&b, "\\x%02x", u32(c))
		case: write_escape_debug(&b, c, true, true)
		}
	}
	strings.write_byte(&b, '"')
	return strings.to_string(b)
}

// Debug for a list: [a, b, c]
debug_list :: proc(items: []string) -> string {
	return strings.concatenate({"[", strings.join(items, ", ", context.temp_allocator), "]"}, context.temp_allocator)
}
