// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
package grepper

import "core:fmt"
import "core:strings"

// globset 0.4.15's debug logging (lib.rs's GlobSet::new): for each glob that only the regex
// can decide, "glob converted to regex: {Glob:?}", then for the whole set "built glob set; N
// literals, N basenames, ...". The Glob's Debug holds the regex string globset builds from the
// tokens (Tokens::to_regex_with), which grepper otherwise never builds: it runs its own NFA.

// Glob's Debug: Glob { glob, re, opts, tokens }
glob_debug :: proc(glob: string, tokens: []Glob_Token, opts: Glob_Options) -> string {
	b: strings.Builder
	strings.builder_init(&b, context.temp_allocator)
	strings.write_string(&b, "Glob { glob: ")
	strings.write_string(&b, debug_str(glob))
	strings.write_string(&b, ", re: ")
	strings.write_string(&b, debug_str(glob_regex_string(tokens, opts)))
	// written without fmt, which reads a brace after a space as an option
	tf :: proc(x: bool) -> string { return "true" if x else "false" }
	strings.write_string(&b, ", opts: GlobOptions { case_insensitive: ")
	strings.write_string(&b, tf(opts.case_insensitive))
	strings.write_string(&b, ", literal_separator: ")
	strings.write_string(&b, tf(opts.literal_separator))
	strings.write_string(&b, ", backslash_escape: ")
	strings.write_string(&b, tf(opts.backslash_escape))
	strings.write_string(&b, ", empty_alternates: ")
	strings.write_string(&b, tf(opts.empty_alternates))
	strings.write_string(&b, " }, tokens: ")
	tokens_debug(&b, tokens)
	strings.write_string(&b, " }")
	return strings.clone(strings.to_string(b))
}

// Tokens's Debug: Tokens([Literal('a'), ZeroOrMore, Class { negated: false, ranges: [('a', 'z')] },
// Alternates([Tokens([...]), ...])])
@(private = "file")
tokens_debug :: proc(b: ^strings.Builder, tokens: []Glob_Token) {
	strings.write_string(b, "Tokens([")
	for t, i in tokens {
		if i > 0 { strings.write_string(b, ", ") }
		switch t.kind {
		case .Literal:
			strings.write_string(b, "Literal(")
			char_debug(b, t.c)
			strings.write_string(b, ")")
		case .Any: strings.write_string(b, "Any")
		case .Zero_Or_More: strings.write_string(b, "ZeroOrMore")
		case .Recursive_Prefix: strings.write_string(b, "RecursivePrefix")
		case .Recursive_Suffix: strings.write_string(b, "RecursiveSuffix")
		case .Recursive_Zero_Or_More: strings.write_string(b, "RecursiveZeroOrMore")
		case .Class:
			strings.write_string(b, "Class { negated: ")
			strings.write_string(b, "true" if t.negated else "false")
			strings.write_string(b, ", ranges: [")
			for r, k in t.ranges {
				if k > 0 { strings.write_string(b, ", ") }
				strings.write_string(b, "(")
				char_debug(b, r[0])
				strings.write_string(b, ", ")
				char_debug(b, r[1])
				strings.write_string(b, ")")
			}
			strings.write_string(b, "] }")
		case .Alternates:
			strings.write_string(b, "Alternates([")
			for alt, k in t.alts {
				if k > 0 { strings.write_string(b, ", ") }
				tokens_debug(b, alt[:])
			}
			strings.write_string(b, "])")
		}
	}
	strings.write_string(b, "])")
}

// char's Debug: in single quotes, escape_debug with the single quote escaped
@(private = "file")
char_debug :: proc(b: ^strings.Builder, c: rune) {
	strings.write_byte(b, '\'')
	write_escape_debug(b, c, true, false)
	strings.write_byte(b, '\'')
}

// Tokens::to_regex_with: (?-u), (?i) when folding, then ^...$; a glob that is only ** is .*
glob_regex_string :: proc(tokens: []Glob_Token, opts: Glob_Options) -> string {
	b: strings.Builder
	strings.builder_init(&b, context.temp_allocator)
	strings.write_string(&b, "(?-u)")
	if opts.case_insensitive { strings.write_string(&b, "(?i)") }
	strings.write_byte(&b, '^')
	if len(tokens) == 1 && tokens[0].kind == .Recursive_Prefix {
		strings.write_string(&b, ".*$")
		return strings.to_string(b)
	}
	tokens_to_regex(&b, tokens, opts)
	strings.write_byte(&b, '$')
	return strings.to_string(b)
}

@(private = "file")
tokens_to_regex :: proc(b: ^strings.Builder, tokens: []Glob_Token, opts: Glob_Options) {
	for t in tokens {
		switch t.kind {
		case .Literal: char_to_escaped_literal(b, t.c)
		case .Any: strings.write_string(b, "[^/]" if opts.literal_separator else ".")
		case .Zero_Or_More: strings.write_string(b, "[^/]*" if opts.literal_separator else ".*")
		case .Recursive_Prefix: strings.write_string(b, "(?:/?|.*/)")
		case .Recursive_Suffix: strings.write_string(b, "/.*")
		case .Recursive_Zero_Or_More: strings.write_string(b, "(?:/|/.*/)")
		case .Class:
			strings.write_byte(b, '[')
			if t.negated { strings.write_byte(b, '^') }
			for r in t.ranges {
				char_to_escaped_literal(b, r[0])
				if r[0] != r[1] {
					strings.write_byte(b, '-')
					char_to_escaped_literal(b, r[1])
				}
			}
			strings.write_byte(b, ']')
		case .Alternates:
			parts: [dynamic]string
			parts.allocator = context.temp_allocator
			for alt in t.alts {
				ab: strings.Builder
				strings.builder_init(&ab, context.temp_allocator)
				tokens_to_regex(&ab, alt[:], opts)
				if strings.builder_len(ab) > 0 || opts.empty_alternates { append(&parts, strings.to_string(ab)) }
			}
			if len(parts) > 0 {
				strings.write_string(b, "(?:")
				strings.write_string(b, strings.join(parts[:], "|", context.temp_allocator))
				strings.write_byte(b, ')')
			}
		}
	}
}

// char_to_escaped_literal: each UTF-8 byte; ASCII through regex_syntax::escape, the rest \xNN
@(private = "file")
char_to_escaped_literal :: proc(b: ^strings.Builder, c: rune) {
	buf, n := encode_rune_bytes(c)
	for x in buf[:n] {
		if x <= 0x7f {
			if is_regex_meta_character(rune(x)) { strings.write_byte(b, '\\') }
			strings.write_byte(b, x)
		} else {
			fmt.sbprintf(b, "\\x%02x", x)
		}
	}
}

@(private = "file")
encode_rune_bytes :: proc(c: rune) -> (buf: [4]u8, n: int) {
	x := u32(c)
	switch {
	case x < 0x80: buf[0] = u8(x); n = 1
	case x < 0x800: buf[0] = u8(0xc0 | x >> 6); buf[1] = u8(0x80 | x & 0x3f); n = 2
	case x < 0x10000:
		buf[0] = u8(0xe0 | x >> 12); buf[1] = u8(0x80 | (x >> 6) & 0x3f); buf[2] = u8(0x80 | x & 0x3f); n = 3
	case:
		buf[0] = u8(0xf0 | x >> 18); buf[1] = u8(0x80 | (x >> 12) & 0x3f); buf[2] = u8(0x80 | (x >> 6) & 0x3f); buf[3] = u8(0x80 | x & 0x3f); n = 4
	}
	return
}

// GlobSet::new's log lines for these globs, in their order (nothing for an empty set): the
// distinct literals, basenames, extensions and required extensions, every prefix, suffix and
// regex; a suffix that is a whole component also counts its literal (without the slash)
globset_log :: proc(ms: []^Glob_Matcher) {
	if !log_debug_on() || len(ms) == 0 { return }
	lits := make(map[string]bool, allocator = context.temp_allocator)
	bases := make(map[string]bool, allocator = context.temp_allocator)
	exts := make(map[string]bool, allocator = context.temp_allocator)
	req := make(map[string]bool, allocator = context.temp_allocator)
	prefixes, suffixes, regexes := 0, 0, 0
	for m in ms {
		switch m.strategy {
		case .Literal: lits[m.lit] = true
		case .Basename_Literal: bases[m.lit] = true
		case .Extension: exts[m.lit] = true
		case .Prefix: prefixes += 1
		case .Suffix:
			if m.component { lits[m.lit[1:]] = true }
			suffixes += 1
		case .Required_Extension: req[m.lit] = true
		case .Regex:
			log_debug("globset", strings.concatenate({"glob converted to regex: ", m.debug}, context.temp_allocator))
			regexes += 1
		}
	}
	log_debug("globset", fmt.tprintf("built glob set; %d literals, %d basenames, %d extensions, %d prefixes, %d suffixes, %d required extensions, %d regexes",
	          len(lits), len(bases), len(exts), prefixes, suffixes, len(req), regexes))
}
