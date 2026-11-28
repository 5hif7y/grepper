// pcre2_compile.c (PCRE2 10.43), part 1: the static tables, reading numbers and repeat
// counts, escapes (check_escape) and \p/\P names (get_ucp). BSD-3-Clause, src/pcre2/LICENCE.
package pcre2

// SIZEOFFSET is 2 on a 64-bit target: a PCRE2_SIZE takes two parsed-pattern elements
META_CODE :: #force_inline proc "contextless" (x: u32) -> u32 { return x & 0xffff0000 }
META_DATA :: #force_inline proc "contextless" (x: u32) -> u32 { return x & 0x0000ffff }
META_DIFF :: #force_inline proc "contextless" (x, y: u32) -> u32 { return (x - y) >> 16 }

IS_DIGIT :: #force_inline proc "contextless" (x: u32) -> bool { return x >= CHAR_0 && x <= CHAR_9 }

INT_MAX :: 2147483647

@(rodata)
meta_extra_lengths := [?]u8{
	0, // META_END
	0, // META_ALT
	0, // META_ATOMIC
	0, // META_BACKREF - more if group is >= 10
	1 + SIZEOFFSET, // META_BACKREF_BYNAME
	1, // META_BIGVALUE
	3, // META_CALLOUT_NUMBER
	3 + SIZEOFFSET, // META_CALLOUT_STRING
	0, // META_CAPTURE
	0, // META_CIRCUMFLEX
	0, // META_CLASS
	0, // META_CLASS_EMPTY
	0, // META_CLASS_EMPTY_NOT
	0, // META_CLASS_END
	0, // META_CLASS_NOT
	0, // META_COND_ASSERT
	SIZEOFFSET, // META_COND_DEFINE
	1 + SIZEOFFSET, // META_COND_NAME
	1 + SIZEOFFSET, // META_COND_NUMBER
	1 + SIZEOFFSET, // META_COND_RNAME
	1 + SIZEOFFSET, // META_COND_RNUMBER
	3, // META_COND_VERSION
	0, // META_DOLLAR
	0, // META_DOT
	0, // META_ESCAPE - more for ESC_P, ESC_p, ESC_g, ESC_k
	0, // META_KET
	0, // META_NOCAPTURE
	1, // META_OPTIONS
	1, // META_POSIX
	1, // META_POSIX_NEG
	0, // META_RANGE_ESCAPED
	0, // META_RANGE_LITERAL
	SIZEOFFSET, // META_RECURSE
	1 + SIZEOFFSET, // META_RECURSE_BYNAME
	0, // META_SCRIPT_RUN
	0, // META_LOOKAHEAD
	0, // META_LOOKAHEADNOT
	SIZEOFFSET, // META_LOOKBEHIND
	SIZEOFFSET, // META_LOOKBEHINDNOT
	0, // META_LOOKAHEAD_NA
	SIZEOFFSET, // META_LOOKBEHIND_NA
	1, // META_MARK - plus the string length
	0, // META_ACCEPT
	0, // META_FAIL
	0, // META_COMMIT
	1, // META_COMMIT_ARG - plus the string length
	0, // META_PRUNE
	1, // META_PRUNE_ARG - plus the string length
	0, // META_SKIP
	1, // META_SKIP_ARG - plus the string length
	0, // META_THEN
	1, // META_THEN_ARG - plus the string length
	0, // META_ASTERISK
	0, // META_ASTERISK_PLUS
	0, // META_ASTERISK_QUERY
	0, // META_PLUS
	0, // META_PLUS_PLUS
	0, // META_PLUS_QUERY
	0, // META_QUERY
	0, // META_QUERY_PLUS
	0, // META_QUERY_QUERY
	2, // META_MINMAX
	2, // META_MINMAX_PLUS
	2, // META_MINMAX_QUERY
}

// xdigitab: the binary value of a hex digit, 0xff otherwise
XDIGIT :: #force_inline proc "contextless" (c: u32) -> u32 {
	switch c {
	case '0' ..= '9': return c - '0'
	case 'a' ..= 'f': return c - 'a' + 10
	case 'A' ..= 'F': return c - 'A' + 10
	}
	return 0xff
}

UPPER_CASE :: #force_inline proc "contextless" (c: u32) -> u32 { return c - 32 }

// escapes[], from '0' (ESCAPES_FIRST) to 'z' (ESCAPES_LAST)
@(rodata)
escapes := [?]i16{
	0, 0,
	0, 0,
	0, 0,
	0, 0,
	0, 0,
	CHAR_COLON, CHAR_SEMICOLON,
	CHAR_LESS_THAN_SIGN, CHAR_EQUALS_SIGN,
	CHAR_GREATER_THAN_SIGN, CHAR_QUESTION_MARK,
	CHAR_COMMERCIAL_AT, -ESC_A,
	-ESC_B, -ESC_C,
	-ESC_D, -ESC_E,
	0, -ESC_G,
	-ESC_H, 0,
	0, -ESC_K,
	0, 0,
	-ESC_N, 0,
	-ESC_P, -ESC_Q,
	-ESC_R, -ESC_S,
	0, 0,
	-ESC_V, -ESC_W,
	-ESC_X, 0,
	-ESC_Z, CHAR_LEFT_SQUARE_BRACKET,
	CHAR_BACKSLASH, CHAR_RIGHT_SQUARE_BRACKET,
	CHAR_CIRCUMFLEX_ACCENT, CHAR_UNDERSCORE,
	CHAR_GRAVE_ACCENT, CHAR_BEL,
	-ESC_b, 0,
	-ESC_d, CHAR_ESC,
	CHAR_FF, 0,
	-ESC_h, 0,
	0, -ESC_k,
	0, 0,
	CHAR_LF, 0,
	-ESC_p, 0,
	CHAR_CR, -ESC_s,
	CHAR_HT, 0,
	-ESC_v, -ESC_w,
	0, 0,
	-ESC_z,
}

// verbs: the names in one string, as the C
Verbitem :: struct {
	len:     u32,
	meta:    u32,
	has_arg: i32,
}

verbnames := "\x00MARK\x00ACCEPT\x00F\x00FAIL\x00COMMIT\x00PRUNE\x00SKIP\x00THEN"

@(rodata)
verbs := [?]Verbitem{
	{0, META_MARK, +1}, // > 0 => must have an argument
	{4, META_MARK, +1},
	{6, META_ACCEPT, -1}, // < 0 => Optional argument, convert to pre-MARK
	{1, META_FAIL, -1},
	{4, META_FAIL, -1},
	{6, META_COMMIT, 0},
	{5, META_PRUNE, 0}, // Optional argument; bump META code if found
	{4, META_SKIP, 0},
	{4, META_THEN, 0},
}

@(rodata)
verbops := [?]u32{
	OP_MARK, OP_ACCEPT, OP_FAIL, OP_COMMIT, OP_COMMIT_ARG, OP_PRUNE,
	OP_PRUNE_ARG, OP_SKIP, OP_SKIP_ARG, OP_THEN, OP_THEN_ARG,
}

Alasitem :: struct {
	len:  u32,
	meta: u32,
}

alasnames := "pla\x00plb\x00napla\x00naplb\x00nla\x00nlb\x00positive_lookahead\x00positive_lookbehind\x00non_atomic_positive_lookahead\x00non_atomic_positive_lookbehind\x00negative_lookahead\x00negative_lookbehind\x00atomic\x00sr\x00asr\x00script_run\x00atomic_script_run"

@(rodata)
alasmeta := [?]Alasitem{
	{3, META_LOOKAHEAD},
	{3, META_LOOKBEHIND},
	{5, META_LOOKAHEAD_NA},
	{5, META_LOOKBEHIND_NA},
	{3, META_LOOKAHEADNOT},
	{3, META_LOOKBEHINDNOT},
	{18, META_LOOKAHEAD},
	{19, META_LOOKBEHIND},
	{29, META_LOOKAHEAD_NA},
	{30, META_LOOKBEHIND_NA},
	{18, META_LOOKAHEADNOT},
	{19, META_LOOKBEHINDNOT},
	{6, META_ATOMIC},
	{2, META_SCRIPT_RUN}, // sr = script run
	{3, META_ATOMIC_SCRIPT_RUN}, // asr = atomic script run
	{10, META_SCRIPT_RUN}, // script run
	{17, META_ATOMIC_SCRIPT_RUN}, // atomic script run
}

@(rodata)
chartypeoffset := [?]u32{OP_STAR - OP_STAR, OP_STARI - OP_STAR, OP_NOTSTAR - OP_STAR, OP_NOTSTARI - OP_STAR}

posix_names := "alpha\x00lower\x00upper\x00alnum\x00ascii\x00blank\x00cntrl\x00digit\x00graph\x00print\x00punct\x00space\x00word\x00xdigit"

@(rodata)
posix_name_lengths := [?]u8{5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 4, 6, 0}

@(rodata)
posix_class_maps := [?]i32{
	cbit_word, cbit_digit, -2, // alpha
	cbit_lower, -1, 0, // lower
	cbit_upper, -1, 0, // upper
	cbit_word, -1, 2, // alnum - word without underscore
	cbit_print, cbit_cntrl, 0, // ascii
	cbit_space, -1, 1, // blank - a GNU extension
	cbit_cntrl, -1, 0, // cntrl
	cbit_digit, -1, 0, // digit
	cbit_graph, -1, 0, // graph
	cbit_print, -1, 0, // print
	cbit_punct, -1, 0, // punct
	cbit_space, -1, 0, // space
	cbit_word, -1, 0, // word - a Perl extension
	cbit_xdigit, -1, 0, // xdigit
}

@(rodata)
posix_substitutes := [?]i32{
	PT_GC, ucp_L, // alpha
	PT_PC, ucp_Ll, // lower
	PT_PC, ucp_Lu, // upper
	PT_ALNUM, 0, // alnum
	-1, 0, // ascii, treat as non-UCP
	-1, 1, // blank, treat as \h
	PT_PC, ucp_Cc, // cntrl
	PT_PC, ucp_Nd, // digit
	PT_PXGRAPH, 0, // graph
	PT_PXPRINT, 0, // print
	PT_PXPUNCT, 0, // punct
	PT_PXSPACE, 0, // space
	PT_WORD, 0, // word
	PT_PXXDIGIT, 0, // xdigit
}

Pso :: struct {
	name:   string,
	length: u16,
	type:   u16,
	value:  u32,
}

@(rodata)
pso_list := [?]Pso{
	{"UTF8)", 5, PSO_OPT, PCRE2_UTF},
	{"UTF)", 4, PSO_OPT, PCRE2_UTF},
	{"UCP)", 4, PSO_OPT, PCRE2_UCP},
	{"NOTEMPTY)", 9, PSO_FLG, PCRE2_NOTEMPTY_SET},
	{"NOTEMPTY_ATSTART)", 17, PSO_FLG, PCRE2_NE_ATST_SET},
	{"NO_AUTO_POSSESS)", 16, PSO_OPT, PCRE2_NO_AUTO_POSSESS},
	{"NO_DOTSTAR_ANCHOR)", 18, PSO_OPT, PCRE2_NO_DOTSTAR_ANCHOR},
	{"NO_JIT)", 7, PSO_FLG, PCRE2_NOJIT},
	{"NO_START_OPT)", 13, PSO_OPT, PCRE2_NO_START_OPTIMIZE},
	{"LIMIT_HEAP=", 11, PSO_LIMH, 0},
	{"LIMIT_MATCH=", 12, PSO_LIMM, 0},
	{"LIMIT_DEPTH=", 12, PSO_LIMD, 0},
	{"LIMIT_RECURSION=", 16, PSO_LIMD, 0},
	{"CR)", 3, PSO_NL, PCRE2_NEWLINE_CR},
	{"LF)", 3, PSO_NL, PCRE2_NEWLINE_LF},
	{"CRLF)", 5, PSO_NL, PCRE2_NEWLINE_CRLF},
	{"ANY)", 4, PSO_NL, PCRE2_NEWLINE_ANY},
	{"NUL)", 4, PSO_NL, PCRE2_NEWLINE_NUL},
	{"ANYCRLF)", 8, PSO_NL, PCRE2_NEWLINE_ANYCRLF},
	{"BSR_ANYCRLF)", 12, PSO_BSR, PCRE2_BSR_ANYCRLF},
	{"BSR_UNICODE)", 12, PSO_BSR, PCRE2_BSR_UNICODE},
}

// opcode_possessify, truncated at OP_CALLOUT
@(rodata)
opcode_possessify := [?]u8{
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, // 0 - 15
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, // 16 - 31
	0, // NOTI
	OP_POSSTAR, 0, // STAR, MINSTAR
	OP_POSPLUS, 0, // PLUS, MINPLUS
	OP_POSQUERY, 0, // QUERY, MINQUERY
	OP_POSUPTO, 0, // UPTO, MINUPTO
	0, // EXACT
	0, 0, 0, 0, // POS{STAR,PLUS,QUERY,UPTO}
	OP_POSSTARI, 0, // STARI, MINSTARI
	OP_POSPLUSI, 0, // PLUSI, MINPLUSI
	OP_POSQUERYI, 0, // QUERYI, MINQUERYI
	OP_POSUPTOI, 0, // UPTOI, MINUPTOI
	0, // EXACTI
	0, 0, 0, 0, // POS{STARI,PLUSI,QUERYI,UPTOI}
	OP_NOTPOSSTAR, 0, // NOTSTAR, NOTMINSTAR
	OP_NOTPOSPLUS, 0, // NOTPLUS, NOTMINPLUS
	OP_NOTPOSQUERY, 0, // NOTQUERY, NOTMINQUERY
	OP_NOTPOSUPTO, 0, // NOTUPTO, NOTMINUPTO
	0, // NOTEXACT
	0, 0, 0, 0, // NOTPOS{STAR,PLUS,QUERY,UPTO}
	OP_NOTPOSSTARI, 0, // NOTSTARI, NOTMINSTARI
	OP_NOTPOSPLUSI, 0, // NOTPLUSI, NOTMINPLUSI
	OP_NOTPOSQUERYI, 0, // NOTQUERYI, NOTMINQUERYI
	OP_NOTPOSUPTOI, 0, // NOTUPTOI, NOTMINUPTOI
	0, // NOTEXACTI
	0, 0, 0, 0, // NOTPOS{STARI,PLUSI,QUERYI,UPTOI}
	OP_TYPEPOSSTAR, 0, // TYPESTAR, TYPEMINSTAR
	OP_TYPEPOSPLUS, 0, // TYPEPLUS, TYPEMINPLUS
	OP_TYPEPOSQUERY, 0, // TYPEQUERY, TYPEMINQUERY
	OP_TYPEPOSUPTO, 0, // TYPEUPTO, TYPEMINUPTO
	0, // TYPEEXACT
	0, 0, 0, 0, // TYPEPOS{STAR,PLUS,QUERY,UPTO}
	OP_CRPOSSTAR, 0, // CRSTAR, CRMINSTAR
	OP_CRPOSPLUS, 0, // CRPLUS, CRMINPLUS
	OP_CRPOSQUERY, 0, // CRQUERY, CRMINQUERY
	OP_CRPOSRANGE, 0, // CRRANGE, CRMINRANGE
	0, 0, 0, 0, // CRPOS{STAR,PLUS,QUERY,RANGE}
	0, 0, 0, // CLASS, NCLASS, XCLASS
	0, 0, // REF, REFI
	0, 0, // DNREF, DNREFI
	0, 0, // RECURSE, CALLOUT
}

// read_number: a number, possibly signed, at p[ptrptr^]. The bool is TRUE when a number was
// read; when FALSE, errorcode 0 means there was no number
read_number :: proc(p: []u8, ptrptr: ^int, ptrend: int, allow_sign: i32, max_value: u32,
	max_error: int, intptr: ^i32, errorcodeptr: ^int) -> bool {
	sign := 0
	n: u32 = 0
	maxv := max_value
	ptr := ptrptr^
	yield := false

	errorcodeptr^ = 0
	if allow_sign >= 0 && ptr < ptrend {
		if p[ptr] == CHAR_PLUS {
			sign = +1
			maxv -= u32(allow_sign)
			ptr += 1
		} else if p[ptr] == CHAR_MINUS {
			sign = -1
			ptr += 1
		}
	}

	if ptr >= ptrend || !IS_DIGIT(u32(p[ptr])) do return false
	exit: {
		for ptr < ptrend && IS_DIGIT(u32(p[ptr])) {
			n = n * 10 + u32(p[ptr]) - CHAR_0
			ptr += 1
			if n > maxv {
				errorcodeptr^ = max_error
				break exit
			}
		}

		if allow_sign >= 0 && sign != 0 {
			if n == 0 {
				errorcodeptr^ = ERR26 // +0 and -0 are not allowed
				break exit
			}
			if sign > 0 {
				n += u32(allow_sign)
			} else if i32(n) > allow_sign {
				errorcodeptr^ = ERR15 // Non-existent subpattern
				break exit
			} else {
				n = u32(allow_sign) + 1 - n
			}
		}
		yield = true
	}
	intptr^ = i32(n)
	ptrptr^ = ptr
	return yield
}

// read_repeat_counts: {n,m} after the '{' at p[ptrptr^]. FALSE with errorcode 0 when this is
// not a quantifier
read_repeat_counts :: proc(pat: []u8, ptrptr: ^int, ptrend: int, minp, maxp: ^u32, errorcodeptr: ^int) -> bool {
	p := ptrptr^
	yield := false
	had_minimum := false
	min: i32 = 0
	max: i32 = REPEAT_UNLIMITED // larger than MAX_REPEAT_COUNT

	is_sp :: #force_inline proc(c: u8) -> bool { return c == CHAR_SPACE || c == CHAR_HT }

	errorcodeptr^ = 0
	for p < ptrend && is_sp(pat[p]) do p += 1

	// check the syntax before interpreting
	pp := p
	if pp < ptrend && IS_DIGIT(u32(pat[pp])) {
		had_minimum = true
		pp += 1
		for pp < ptrend && IS_DIGIT(u32(pat[pp])) do pp += 1
	}
	for pp < ptrend && is_sp(pat[pp]) do pp += 1
	if pp >= ptrend do return false

	if pat[pp] == CHAR_RIGHT_CURLY_BRACKET {
		if !had_minimum do return false
	} else {
		c := pat[pp]
		pp += 1
		if c != CHAR_COMMA do return false
		for pp < ptrend && is_sp(pat[pp]) do pp += 1
		if pp >= ptrend do return false
		if IS_DIGIT(u32(pat[pp])) {
			pp += 1
			for pp < ptrend && IS_DIGIT(u32(pat[pp])) do pp += 1
		} else if !had_minimum {
			return false
		}
		for pp < ptrend && is_sp(pat[pp]) do pp += 1
		if pp >= ptrend || pat[pp] != CHAR_RIGHT_CURLY_BRACKET do return false
	}

	exit: {
		if !read_number(pat, &p, ptrend, -1, MAX_REPEAT_COUNT, ERR5, &min, errorcodeptr) {
			if errorcodeptr^ != 0 do break exit // n too big
			p += 1 // Skip comma and subsequent spaces
			for p < ptrend && is_sp(pat[p]) do p += 1
			if !read_number(pat, &p, ptrend, -1, MAX_REPEAT_COUNT, ERR5, &max, errorcodeptr) {
				if errorcodeptr^ != 0 do break exit // m too big
			}
		} else {
			for p < ptrend && is_sp(pat[p]) do p += 1
			if pat[p] == CHAR_RIGHT_CURLY_BRACKET {
				max = min
			} else {
				p += 1 // Skip comma and subsequent spaces
				for p < ptrend && is_sp(pat[p]) do p += 1
				if !read_number(pat, &p, ptrend, -1, MAX_REPEAT_COUNT, ERR5, &max, errorcodeptr) {
					if errorcodeptr^ != 0 do break exit // m too big
				}
				if max < min {
					errorcodeptr^ = ERR4
					break exit
				}
			}
		}

		for p < ptrend && is_sp(pat[p]) do p += 1
		p += 1
		yield = true
		if minp != nil do minp^ = u32(min)
		if maxp != nil do maxp^ = u32(max)
	}
	ptrptr^ = p
	return yield
}

// check_escape: after a backslash at p[ptrptr^ - 1]. Returns 0 for a data character (in
// chptr), a positive ESC_ value, or a negative back reference number; errors in errorcodeptr.
// cb is nil when called for a replacement string (pcre2_substitute, not ported)
check_escape :: proc(pat: []u8, ptrptr: ^int, ptrend: int, chptr: ^u32, errorcodeptr: ^int,
	options, xoptions: u32, isclass: bool, cb: ^Compile_Block) -> int {
	utf := options & PCRE2_UTF != 0
	alt_bsux := (options & PCRE2_ALT_BSUX) | (xoptions & PCRE2_EXTRA_ALT_BSUX) != 0
	ptr := ptrptr^
	c, cc: u32
	escape := 0
	i := 0

	is_sp :: #force_inline proc(c: u8) -> bool { return c == CHAR_SPACE || c == CHAR_HT }

	if ptr >= ptrend {
		errorcodeptr^ = ERR1
		return 0
	}

	c = GETCHARINCTEST(pat, &ptr, utf)
	errorcodeptr^ = 0

	come_from_nu := false

	if c < ESCAPES_FIRST || c > ESCAPES_LAST {
		// definitely literal
	} else if i = int(escapes[c - ESCAPES_FIRST]); i != 0 {
		if i > 0 {
			c = u32(i)
			if c == CHAR_CR && xoptions & PCRE2_EXTRA_ESCAPED_CR_IS_LF != 0 do c = CHAR_LF
		} else {
			escape = -i
			if cb != nil && (escape == ESC_P || escape == ESC_p || escape == ESC_X) {
				cb.external_flags |= PCRE2_HASBKPORX
			}
			// \N{U+dddd} is handled by the \x{ code; else \N{ must be a quantifier
			if escape == ESC_N && ptr < ptrend && pat[ptr] == CHAR_LEFT_CURLY_BRACKET {
				p := ptr + 1
				for p < ptrend && is_sp(pat[p]) do p += 1
				if ptrend - p > 1 && pat[p] == CHAR_U && pat[p + 1] == CHAR_PLUS {
					if utf {
						ptr = p + 2
						escape = 0
						come_from_nu = true
					} else {
						errorcodeptr^ = ERR93
					}
				} else {
					if !read_repeat_counts(pat, &p, ptrend, nil, nil, errorcodeptr) && errorcodeptr^ == 0 {
						errorcodeptr^ = ERR37
					}
				}
			}
		}
	}

	if come_from_nu || (c >= ESCAPES_FIRST && c <= ESCAPES_LAST && i == 0) {
		s: i32
		oldptr: int
		overflow: bool

		if cb == nil && !come_from_nu {
			if c != CHAR_c && c != CHAR_o && c != CHAR_x {
				errorcodeptr^ = ERR3
				return 0
			}
			alt_bsux = false
		}

		sw: switch {
		case come_from_nu:
			// the \x{ code, entered after \N{U+
			hex_braced(pat, &ptr, ptrend, &c, errorcodeptr, utf, xoptions)

		case c == CHAR_F || c == CHAR_l || c == CHAR_L:
			errorcodeptr^ = ERR37

		case c == CHAR_u:
			if !alt_bsux {
				errorcodeptr^ = ERR37
				break
			}
			xc: u32
			if ptr >= ptrend do break sw
			if pat[ptr] == CHAR_LEFT_CURLY_BRACKET && xoptions & PCRE2_EXTRA_ALT_BSUX != 0 {
				hptr := ptr + 1
				cc = 0
				for hptr < ptrend {
					xc = XDIGIT(u32(pat[hptr]))
					if xc == 0xff do break
					if cc & 0xf0000000 != 0 { // 32-bit overflow
						errorcodeptr^ = ERR77
						ptr = hptr
						break
					}
					cc = (cc << 4) | xc
					hptr += 1
				}
				if hptr == ptr + 1 || hptr >= ptrend || pat[hptr] != CHAR_RIGHT_CURLY_BRACKET {
					escape = ESC_ub
					ptr += 1
					break sw
				}
				c = cc
				ptr = hptr + 1
			} else {
				if ptrend - ptr < 4 do break sw
				if cc = XDIGIT(u32(pat[ptr])); cc == 0xff do break sw
				if xc = XDIGIT(u32(pat[ptr + 1])); xc == 0xff do break sw
				cc = (cc << 4) | xc
				if xc = XDIGIT(u32(pat[ptr + 2])); xc == 0xff do break sw
				cc = (cc << 4) | xc
				if xc = XDIGIT(u32(pat[ptr + 3])); xc == 0xff do break sw
				c = (cc << 4) | xc
				ptr += 4
			}
			if utf {
				if c > 0x10ffff {
					errorcodeptr^ = ERR77
				} else if c >= 0xd800 && c <= 0xdfff && xoptions & PCRE2_EXTRA_ALLOW_SURROGATE_ESCAPES == 0 {
					errorcodeptr^ = ERR73
				}
			} else if c > MAX_NON_UTF_CHAR {
				errorcodeptr^ = ERR77
			}

		case c == CHAR_U:
			if !alt_bsux do errorcodeptr^ = ERR37

		case c == CHAR_g:
			if isclass do break sw
			if ptr >= ptrend {
				errorcodeptr^ = ERR57
				break sw
			}
			if pat[ptr] == CHAR_LESS_THAN_SIGN || pat[ptr] == CHAR_APOSTROPHE {
				escape = ESC_g
				break sw
			}
			if pat[ptr] == CHAR_LEFT_CURLY_BRACKET {
				p := ptr + 1
				for p < ptrend && is_sp(pat[p]) do p += 1
				if !read_number(pat, &p, ptrend, i32(cb.bracount), MAX_GROUP_NUMBER, ERR61, &s, errorcodeptr) {
					if errorcodeptr^ == 0 do escape = ESC_k // No number found
					break sw
				}
				for p < ptrend && is_sp(pat[p]) do p += 1
				if p >= ptrend || pat[p] != CHAR_RIGHT_CURLY_BRACKET {
					errorcodeptr^ = ERR57
					break sw
				}
				ptr = p + 1
			} else {
				if !read_number(pat, &ptr, ptrend, i32(cb.bracount), MAX_GROUP_NUMBER, ERR61, &s, errorcodeptr) {
					if errorcodeptr^ == 0 do errorcodeptr^ = ERR57 // No number found
					break sw
				}
			}
			if s <= 0 {
				errorcodeptr^ = ERR15
				break sw
			}
			escape = -int(s)

		case c >= CHAR_1 && c <= CHAR_9, c == CHAR_0:
			if c != CHAR_0 {
				if !isclass {
					oldptr = ptr
					ptr -= 1 // Back to the digit
					if read_number(pat, &ptr, ptrend, -1, INT_MAX / 10 - 1, 0, &s, errorcodeptr) &&
					   (s < 10 || u32(pat[oldptr - 1]) >= CHAR_8 || s <= i32(cb.bracount)) {
						if s > i32(MAX_GROUP_NUMBER) {
							errorcodeptr^ = ERR61
						} else {
							escape = -int(s) // a back reference
						}
						break sw
					}
					ptr = oldptr // Put the pointer back and fall through
				}
				if c >= CHAR_8 do break sw
			}
			// \0 always starts an octal number; at most 3 octal digits
			c -= CHAR_0
			for {
				ok := i < 2
				i += 1
				if !ok || ptr >= ptrend || pat[ptr] < CHAR_0 || pat[ptr] > CHAR_7 do break
				c = c * 8 + u32(pat[ptr]) - CHAR_0
				ptr += 1
			}
			if !utf && c > 0xff do errorcodeptr^ = ERR51

		case c == CHAR_o:
			if ptr >= ptrend {
				ptr -= 1
				errorcodeptr^ = ERR55
				break sw
			}
			b := pat[ptr]
			ptr += 1
			if b != CHAR_LEFT_CURLY_BRACKET {
				ptr -= 1
				errorcodeptr^ = ERR55
				break sw
			}
			for ptr < ptrend && is_sp(pat[ptr]) do ptr += 1
			if ptr >= ptrend || pat[ptr] == CHAR_RIGHT_CURLY_BRACKET {
				errorcodeptr^ = ERR78
				break sw
			}
			c = 0
			overflow = false
			for ptr < ptrend && pat[ptr] >= CHAR_0 && pat[ptr] <= CHAR_7 {
				cc = u32(pat[ptr])
				ptr += 1
				if c == 0 && cc == CHAR_0 do continue // Leading zeroes
				c = (c << 3) + (cc - CHAR_0)
				if c > (utf ? 0x10ffff : 0xff) {
					overflow = true
					break
				}
			}
			for ptr < ptrend && is_sp(pat[ptr]) do ptr += 1
			if overflow {
				for ptr < ptrend && pat[ptr] >= CHAR_0 && pat[ptr] <= CHAR_7 do ptr += 1
				errorcodeptr^ = ERR34
			} else if ptr < ptrend && post_inc_eq(pat, &ptr, CHAR_RIGHT_CURLY_BRACKET) {
				if utf && c >= 0xd800 && c <= 0xdfff && xoptions & PCRE2_EXTRA_ALLOW_SURROGATE_ESCAPES == 0 {
					ptr -= 1
					errorcodeptr^ = ERR73
				}
			} else {
				ptr -= 1
				errorcodeptr^ = ERR64
			}

		case c == CHAR_x:
			if alt_bsux {
				xc: u32
				if ptrend - ptr < 2 do break sw
				if cc = XDIGIT(u32(pat[ptr])); cc == 0xff do break sw
				if xc = XDIGIT(u32(pat[ptr + 1])); xc == 0xff do break sw
				c = (cc << 4) | xc
				ptr += 2
			} else {
				if ptr < ptrend && pat[ptr] == CHAR_LEFT_CURLY_BRACKET {
					ptr += 1
					for ptr < ptrend && is_sp(pat[ptr]) do ptr += 1
					hex_braced(pat, &ptr, ptrend, &c, errorcodeptr, utf, xoptions)
				} else {
					c = 0
					if ptr >= ptrend do break sw
					if cc = XDIGIT(u32(pat[ptr])); cc == 0xff do break sw
					ptr += 1
					c = cc
					if ptr >= ptrend do break sw
					if cc = XDIGIT(u32(pat[ptr])); cc == 0xff do break sw
					ptr += 1
					c = (c << 4) | cc
				}
			}

		case c == CHAR_c:
			if ptr >= ptrend {
				errorcodeptr^ = ERR2
				break sw
			}
			c = u32(pat[ptr])
			if c >= CHAR_a && c <= CHAR_z do c = UPPER_CASE(c)
			if c < 32 || c > 126 {
				errorcodeptr^ = ERR68
				break sw
			}
			c ~= 0x40
			ptr += 1

		case:
			errorcodeptr^ = ERR3
			ptrptr^ = ptr - 1 // Point to the character at fault
			return 0
		}
	}

	ptrptr^ = ptr
	chptr^ = c
	return escape
}

// *ptr++ == want
@(private)
post_inc_eq :: #force_inline proc(pat: []u8, ptr: ^int, want: u32) -> bool {
	b := pat[ptr^]
	ptr^ += 1
	return u32(b) == want
}

// The body of \x{...} from COME_FROM_NU on: ptr is after the brace and any spaces
@(private)
hex_braced :: proc(pat: []u8, ptrp: ^int, ptrend: int, cp: ^u32, errorcodeptr: ^int, utf: bool, xoptions: u32) {
	ptr := ptrp^
	defer ptrp^ = ptr
	if ptr >= ptrend || pat[ptr] == CHAR_RIGHT_CURLY_BRACKET {
		errorcodeptr^ = ERR78
		return
	}
	c: u32 = 0
	cc: u32
	overflow := false
	for ptr < ptrend {
		cc = XDIGIT(u32(pat[ptr]))
		if cc == 0xff do break
		ptr += 1
		if c == 0 && cc == 0 do continue // Leading zeroes
		c = (c << 4) | cc
		if (utf && c > 0x10ffff) || (!utf && c > MAX_NON_UTF_CHAR) {
			overflow = true
			break
		}
	}
	cp^ = c
	for ptr < ptrend && (pat[ptr] == CHAR_SPACE || pat[ptr] == CHAR_HT) do ptr += 1
	if overflow {
		for ptr < ptrend && XDIGIT(u32(pat[ptr])) != 0xff do ptr += 1
		errorcodeptr^ = ERR34
	} else if ptr < ptrend && post_inc_eq(pat, &ptr, CHAR_RIGHT_CURLY_BRACKET) {
		if utf && c >= 0xd800 && c <= 0xdfff && xoptions & PCRE2_EXTRA_ALLOW_SURROGATE_ESCAPES == 0 {
			ptr -= 1
			errorcodeptr^ = ERR73
		}
	} else {
		ptr -= 1
		errorcodeptr^ = ERR67
	}
}

// C's isspace and tolower in the "C" locale
c_isspace :: #force_inline proc "contextless" (c: u32) -> bool { return c == ' ' || (c >= '\t' && c <= '\r') }
c_tolower :: #force_inline proc "contextless" (c: u32) -> u32 { return c >= 'A' && c <= 'Z' ? c + 32 : c }

// pcre2_string_utils.c's strcmp_c8 over two zero-terminated strings
strcmp_c8 :: proc "contextless" (a: []u8, ai: int, b: []u8, bi: int) -> int {
	i, j := ai, bi
	for {
		c1 := i < len(a) ? u32(a[i]) : 0
		c2 := j < len(b) ? u32(b[j]) : 0
		if c1 != c2 do return c1 > c2 ? 1 : -1
		if c1 == 0 do return 0
		i += 1
		j += 1
	}
}

// get_ucp: \p or \P, with p[ptrptr^] after the P or p
get_ucp :: proc(pat: []u8, ptrptr: ^int, negptr: ^bool, ptypeptr, pdataptr: ^u16, errorcodeptr: ^int, cb: ^Compile_Block) -> bool {
	c: u32
	i, bot, top: int
	ptr := ptrptr^
	name: [50]u8
	vptr := -1 // index in name of ':' or '='
	ptscript: u16 = PT_NOTSCRIPT
	end := cb.end_pattern

	error_return: {
		if ptr >= end do break error_return
		c = u32(pat[ptr])
		ptr += 1
		negptr^ = false

		if c == CHAR_LEFT_CURLY_BRACKET {
			if ptr >= end do break error_return
			if pat[ptr] == CHAR_CIRCUMFLEX_ACCENT {
				negptr^ = true
				ptr += 1
			}
			for i = 0; i < len(name) - 1; i += 1 {
				if ptr >= end do break error_return
				c = u32(pat[ptr])
				ptr += 1
				for c == '_' || c == '-' || c_isspace(c) {
					if ptr >= end do break error_return
					c = u32(pat[ptr])
					ptr += 1
				}
				if c == CHAR_NUL do break error_return
				if c == CHAR_RIGHT_CURLY_BRACKET do break
				name[i] = u8(c_tolower(c))
				if (c == ':' || c == '=') && vptr < 0 do vptr = i
			}
			if c != CHAR_RIGHT_CURLY_BRACKET do break error_return
			name[i] = 0
		} else if cb.ctypes[c] & ctype_letter != 0 {
			name[0] = u8(c_tolower(c))
			name[1] = 0
		} else {
			break error_return
		}

		ptrptr^ = ptr

		if vptr >= 0 {
			offset := 0
			sname: [8]u8
			name[vptr] = 0 // Terminate property name
			if strcmp_c8(name[:], 0, transmute([]u8)string("bidiclass"), 0) == 0 ||
			   strcmp_c8(name[:], 0, transmute([]u8)string("bc"), 0) == 0 {
				offset = 4
				sname[0] = CHAR_b
				sname[1] = CHAR_i
				sname[2] = CHAR_d
				sname[3] = CHAR_i
			} else if strcmp_c8(name[:], 0, transmute([]u8)string("script"), 0) == 0 ||
			   strcmp_c8(name[:], 0, transmute([]u8)string("sc"), 0) == 0 {
				ptscript = PT_SC
			} else if strcmp_c8(name[:], 0, transmute([]u8)string("scriptextensions"), 0) == 0 ||
			   strcmp_c8(name[:], 0, transmute([]u8)string("scx"), 0) == 0 {
				ptscript = PT_SCX
			} else {
				errorcodeptr^ = ERR47
				return false
			}
			// memmove(name + offset, vptr + 1, name + i - vptr)
			n := i - vptr
			copy(name[offset:offset + n], name[vptr + 1:vptr + 1 + n])
			if offset != 0 do copy(name[:offset], sname[:offset])
		}

		bot = 0
		top = len(utt)
		for bot < top {
			i = (bot + top) >> 1
			r := strcmp_c8(name[:], 0, utt_names[:], int(utt[i].name_offset))
			if r == 0 {
				pdataptr^ = utt[i].value
				if vptr < 0 || ptscript == PT_NOTSCRIPT {
					ptypeptr^ = utt[i].type
					return true
				}
				switch utt[i].type {
				case PT_SC:
					ptypeptr^ = PT_SC
					return true
				case PT_SCX:
					ptypeptr^ = ptscript
					return true
				}
				break // Non-script found
			}
			if r > 0 do bot = i + 1
			else do top = i
		}
		errorcodeptr^ = ERR47 // Unrecognized property
		return false
	}
	errorcodeptr^ = ERR46 // Malformed \P or \p
	ptrptr^ = ptr
	return false
}
