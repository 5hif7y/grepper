// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
package grepper

import "core:fmt"
import "core:strings"
import "core:unicode/utf8"
import pcre2 "pcre2"

// -P/--pcre2 and --engine pcre2: grep-pcre2 0.1.7's RegexMatcher over the pcre2 crate 0.2.9,
// as ripgrep 14.1.1's hiargs.rs (matcher_pcre2) configures it, on grepper's port of PCRE2
// 10.43 (src/pcre2). The port is PCRE2's interpreter; ripgrep runs PCRE2's JIT, which
// answers differently in a few places (docs/PARITY.md, section 5b).

// RegexMatcherBuilder::build_many: each pattern in (?:...), escaped with pcre2::escape under
// -F, joined with |; smart case from has_uppercase_literal; -x and -w wrapped around
build_matcher_pcre2 :: proc(h: ^Hi_Args) -> (m: Matcher, err: Maybe(string)) {
	b: strings.Builder
	if len(h.patterns) == 0 {
		// a way to spell a pattern that can never match anything
		strings.write_string(&b, `[^\S\s]`)
	}
	for p, i in h.patterns {
		if i > 0 { strings.write_byte(&b, '|') }
		strings.write_string(&b, "(?:")
		strings.write_string(&b, pcre2_escape(p) if h.fixed_strings else p)
		strings.write_byte(&b, ')')
	}
	pattern := strings.to_string(b)
	// multi_line(true) always; the pcre2 crate's ucp() also sets UTF and MATCH_INVALID_UTF
	options: u32 = pcre2.PCRE2_MULTILINE
	switch h.case_mode {
	case .Sensitive:
	case .Insensitive: options |= pcre2.PCRE2_CASELESS
	case .Smart: if !has_uppercase_literal(pattern) { options |= pcre2.PCRE2_CASELESS }
	}
	switch h.boundary {
	case .Line: pattern = strings.concatenate({`(?m:^)(?:`, pattern, `)(?m:$)`})
	case .Word: pattern = strings.concatenate({`(?<!\w)(?:`, pattern, `)(?!\w)`})
	case .None:
	}
	if log_trace_on() { log_trace("grep_pcre2::matcher", strings.concatenate({"final regex: ", debug_str(pattern)}, context.temp_allocator)) }
	if !h.no_unicode { options |= pcre2.PCRE2_UTF | pcre2.PCRE2_UCP | pcre2.PCRE2_MATCH_INVALID_UTF }
	if h.multiline && h.multiline_dotall { options |= pcre2.PCRE2_DOTALL }
	ctx := pcre2.default_compile_context()
	if h.crlf { ctx.newline_convention = pcre2.PCRE2_NEWLINE_ANYCRLF }
	code, ec, off := pcre2.compile(transmute([]u8)pattern, options, &ctx)
	if code == nil {
		return m, fmt.aprintf("PCRE2: error compiling pattern at offset %d: %s", off, pcre2.get_error_message(ec))
	}
	m.kind = .PCRE2
	m.pcre = code
	m.pcre_md = pcre2.match_data_create_from_pattern(code)
	// grep-pcre2 gives the searcher no line terminator: outside multi line mode every line is
	// searched on its own (the slow line path), and in it the whole haystack at once
	m.line_term = false
	return m, nil
}

// pcre2::escape: a backslash before each of \ . + * ? ( ) | [ ] { } ^ $ # -
pcre2_escape :: proc(p: string) -> string {
	b: strings.Builder
	for c in transmute([]u8)p {
		switch c {
		case '\\', '.', '+', '*', '?', '(', ')', '|', '[', ']', '{', '}', '^', '$', '#', '-':
			strings.write_byte(&b, '\\')
		}
		strings.write_byte(&b, c)
	}
	return strings.to_string(b)
}

// grep-pcre2's has_uppercase_literal: an uppercase character not right after a backslash
// (so `\S` and `\W` do not count, and `\p{Lu}` does, a known imperfection)
has_uppercase_literal :: proc(pattern: string) -> bool {
	skip := false
	for c in pattern {
		if skip { skip = false; continue }
		if c == '\\' { skip = true } else if is_uppercase(c) { return true }
	}
	return false
}

// Regex::find_at: the leftmost match in hay from at, the whole hay as the subject so that
// look-behind sees what lies before at. A match error (the match, depth or heap limit) is
// kept in m.pcre_err and reported as not found; the searcher then stops the haystack, as
// grep-searcher does when the matcher returns an error.
pcre2_find :: proc(m: ^Matcher, hay: []u8, at_in: int) -> (s, e: int, ok: bool) {
	if m.pcre_err != "" { return }
	at := at_in
	if m.pcre.overall_options & pcre2.PCRE2_UTF != 0 { at = next_char_boundary(hay, at) }
	rc := pcre2.pcre2_match(m.pcre, hay, uint(at), 0, m.pcre_md, nil)
	if rc == pcre2.PCRE2_ERROR_NOMATCH { return }
	if rc < 0 {
		m.pcre_err = strings.concatenate({"PCRE2: error matching: ", pcre2.get_error_message(rc)}, context.temp_allocator)
		return
	}
	ov := m.pcre_md.ovector
	return int(ov[0]), int(ov[1]), true
}

// Fix over 14.1.1 (P-PCRE2-3): after an empty match grep-matcher and the pcre2 crate search
// again one byte on, which on UTF-8 text is inside a character. There the JIT that ripgrep
// runs reports empty matches inside the character (`-o` columns and `-r` splits that cut it
// in two), and the interpreter takes the rest of the character as invalid UTF-8 and the
// next character as a new subject's start, where look-behind, \b and \B cannot see what
// precedes it. A start inside a valid character moves to the character's end, as the regex
// crate's UTF-8 mode does: matches start only at characters, with their context.
next_char_boundary :: proc(hay: []u8, at: int) -> int {
	if at <= 0 || at >= len(hay) || hay[at] & 0xc0 != 0x80 { return at }
	lead := at - 1
	for lead > 0 && at - lead < 4 && hay[lead] & 0xc0 == 0x80 { lead -= 1 }
	r, size := utf8.decode_rune(hay[lead:])
	if r == utf8.RUNE_ERROR || lead + size <= at { return at }
	return lead + size
}

// CaptureLocations::get: group i of the last match, unless it did not take part
pcre2_group :: proc(m: ^Matcher, i: int) -> (r: Range, ok: bool) {
	ov := m.pcre_md.ovector
	if i < 0 || 2 * i + 1 >= len(ov) || ov[2 * i] == pcre2.UNSET { return }
	return {int(ov[2 * i]), int(ov[2 * i + 1])}, true
}

// capture_names: the group a name stands for, from the pattern's name table (entries of
// name_entry_size code units: the group number in two bytes, then the name and a NUL)
pcre2_capture_index :: proc(m: ^Matcher, name: string) -> (idx: int, ok: bool) {
	re := m.pcre
	size := int(re.name_entry_size)
	for i in 0 ..< int(re.name_count) {
		entry := re.block[i * size:][:size]
		n := 2
		for n < size && entry[n] != 0 { n += 1 }
		if string(entry[2:n]) == name { return int(entry[0]) << 8 | int(entry[1]), true }
	}
	return
}
