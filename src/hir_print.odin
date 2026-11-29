// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
package grepper

import "core:fmt"
import "core:strings"
import "core:unicode/utf8"

// regex-syntax 0.8.4's HIR printer (hir/print.rs), Hir's Display: the pattern a HIR stands
// for, every concatenation and alternation in (?:...), classes written out range by range.
// The --trace log's "final regex" and "extracted fast line regex" lines print it.
hir_to_string :: proc(h: ^Hir) -> string {
	b: strings.Builder
	strings.builder_init(&b, context.temp_allocator)
	hir_print(&b, h)
	return strings.to_string(b)
}

@(private = "file")
hir_print :: proc(b: ^strings.Builder, h: ^Hir) {
	// visit_pre
	switch h.kind {
	case .Empty:
		strings.write_string(b, "(?:)")
	case .Repetition:
	case .Literal:
		// a literal of more than one character is a concatenation: in (?:...)
		valid := utf8.valid_string(string(h.lit))
		n := utf8.rune_count(string(h.lit)) if valid else len(h.lit)
		if n > 1 { strings.write_string(b, "(?:") }
		if valid {
			for c in string(h.lit) { print_literal_char(b, c) }
		} else {
			for x in h.lit { print_literal_byte(b, x) }
		}
		if n > 1 { strings.write_string(b, ")") }
	case .Class:
		c := &h.class
		if len(c.ranges) == 0 {
			strings.write_string(b, "[a&&b]")
			break
		}
		if c.unicode {
			strings.write_string(b, "[")
			for r in c.ranges {
				print_literal_char(b, rune(r.lo))
				if r.lo + 1 == r.hi {
					print_literal_char(b, rune(r.hi))
				} else if r.lo != r.hi {
					strings.write_string(b, "-")
					print_literal_char(b, rune(r.hi))
				}
			}
			strings.write_string(b, "]")
		} else {
			strings.write_string(b, "(?-u:[")
			for r in c.ranges {
				print_class_byte(b, u8(r.lo))
				if r.lo + 1 == r.hi {
					print_class_byte(b, u8(r.hi))
				} else if r.lo != r.hi {
					strings.write_string(b, "-")
					print_class_byte(b, u8(r.hi))
				}
			}
			strings.write_string(b, "])")
		}
	case .Look:
		strings.write_string(b, look_string(h.look))
	case .Capture:
		strings.write_string(b, "(")
		if name, ok := h.name.?; ok { fmt.sbprintf(b, "?P<%s>", name) }
	case .Concat, .Alternation:
		strings.write_string(b, "(?:")
	}
	// the children
	switch h.kind {
	case .Repetition, .Capture:
		hir_print(b, h.sub)
	case .Concat:
		for s in h.subs { hir_print(b, s) }
	case .Alternation:
		for s, i in h.subs {
			if i > 0 { strings.write_string(b, "|") }
			hir_print(b, s)
		}
	case .Empty, .Literal, .Class, .Look:
	}
	// visit_post
	switch h.kind {
	case .Empty, .Literal, .Class, .Look:
	case .Repetition:
		max, bounded := h.max.?
		switch {
		case h.min == 0 && bounded && max == 1: strings.write_string(b, "?")
		case h.min == 0 && !bounded: strings.write_string(b, "*")
		case h.min == 1 && !bounded: strings.write_string(b, "+")
		case h.min == 1 && bounded && max == 1: return     // a{1} and a{1}? are a
		case !bounded: fmt.sbprintf(b, "{%d,}", h.min)
		case h.min == max:
			fmt.sbprintf(b, "{%d}", h.min)
			return                                           // a{m} and a{m}? are the same
		case: fmt.sbprintf(b, "{%d,%d}", h.min, max)
		}
		if !h.greedy { strings.write_string(b, "?") }
	case .Capture, .Concat, .Alternation:
		strings.write_string(b, ")")
	}
}

@(private = "file")
look_string :: proc(l: Look) -> string {
	switch l {
	case .Start: return `\A`
	case .End: return `\z`
	case .Start_LF: return "(?m:^)"
	case .End_LF: return "(?m:$)"
	case .Start_CRLF: return "(?mR:^)"
	case .End_CRLF: return "(?mR:$)"
	case .Word_Ascii: return `(?-u:\b)`
	case .Word_Ascii_Negate: return `(?-u:\B)`
	case .Word_Unicode: return `\b`
	case .Word_Unicode_Negate: return `\B`
	case .Word_Start_Ascii: return `(?-u:\b{start})`
	case .Word_End_Ascii: return `(?-u:\b{end})`
	case .Word_Start_Unicode: return `\b{start}`
	case .Word_End_Unicode: return `\b{end}`
	case .Word_Start_Half_Ascii: return `(?-u:\b{start-half})`
	case .Word_End_Half_Ascii: return `(?-u:\b{end-half})`
	case .Word_Start_Half_Unicode: return `\b{start-half}`
	case .Word_End_Half_Unicode: return `\b{end-half}`
	}
	return ""
}

@(private = "file")
print_literal_char :: proc(b: ^strings.Builder, c: rune) {
	if is_regex_meta_character(c) { strings.write_byte(b, '\\') }
	strings.write_rune(b, c)
}

// printable ASCII as a character, anything else as (?-u:\xNN)
@(private = "file")
print_literal_byte :: proc(b: ^strings.Builder, x: u8) {
	if x <= 0x7f && !is_ascii_control(x) && !is_ascii_whitespace(x) {
		print_literal_char(b, rune(x))
	} else {
		fmt.sbprintf(b, "(?-u:\\x%02X)", x)
	}
}

@(private = "file")
print_class_byte :: proc(b: ^strings.Builder, x: u8) {
	if x <= 0x7f && !is_ascii_control(x) && !is_ascii_whitespace(x) {
		print_literal_char(b, rune(x))
	} else {
		fmt.sbprintf(b, "\\x%02X", x)
	}
}

// u8::is_ascii_control and is_ascii_whitespace (Rust's: space, \t, \n, \x0C, \r; not \x0B)
@(private = "file")
is_ascii_control :: #force_inline proc(x: u8) -> bool { return x < 0x20 || x == 0x7f }

@(private = "file")
is_ascii_whitespace :: #force_inline proc(x: u8) -> bool {
	return x == ' ' || x == '\t' || x == '\n' || x == 0x0c || x == '\r'
}
