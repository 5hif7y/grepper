// pcre2_compile.c (PCRE2 10.43), part 2: the compile block and the first pass, parse_regex,
// which checks the syntax, numbers the groups, collects the names and writes the parsed
// pattern. BSD-3-Clause, src/pcre2/LICENCE.
package pcre2

// named_group: a name is an offset and a length in the pattern
Named_Group :: struct {
	name:   int,
	number: u32,
	length: u16,
	isdup:  u16,
}

// compile_block. The C's start_workspace is a PCRE2_UCHAR vector that holds the nest stack
// while parsing and the code of the lengths pass while compiling; here the two are separate
// (nests, workspace) with the C's sizes. buf is the vector compile_branch writes: the
// workspace in the lengths pass, the code block in the real one
Compile_Block :: struct {
	cx:                    ^Compile_Context,
	lcc:                   []u8, // lower casing table
	fcc:                   []u8, // case-flipping table
	cbits:                 []u8, // character type table
	ctypes:                []u8, // table of type maps
	workspace:             []u8,
	workspace_size:        int,
	buf:                   []u8,
	start_code:            int, // in buf, the start of the compiled code
	pattern:               []u8, // start_pattern is index 0
	end_pattern:           int,
	name_table:            int, // in buf (the real pass), the name/number table
	small_ref_offset:      [10]uint, // offsets for \1 to \9
	erroroffset:           uint,
	names_found:           u16,
	name_entry_size:       u16,
	parens_depth:          u16,
	assert_depth:          u16,
	named_groups:          [dynamic]Named_Group,
	external_options:      u32,
	external_flags:        u32,
	bracount:              u32,
	lastcapture:           u32,
	parsed_pattern:        []u32,
	parsed_pattern_end:    int,
	groupinfo:             []u32,
	top_backref:           u32,
	backref_map:           u32,
	nltype:                u32,
	nllen:                 u32,
	class_range_start:     u32,
	class_range_end:       u32,
	nl:                    [4]u8,
	req_varyopt:           u32,
	max_varlookbehind:     u32,
	max_lookbehind:        int,
	had_accept:            bool,
	had_pruneorskip:       bool,
	had_recurse:           bool,
	dupnames:              bool,
	nests:                 []Nest_Save, // parse_regex's nest stack (in the workspace in C)
}

// nest_save: 16 bytes, so the workspace of COMPILE_WORK_SIZE code units holds
// COMPILE_WORK_SIZE / 16 of them
Nest_Save :: struct {
	nest_depth:  u16,
	reset_group: u16,
	max_group:   u16,
	flags:       u16,
	options:     u32,
	xoptions:    u32,
}

// PUTOFFSET with SIZEOFFSET 2
PUTOFFSET :: #force_inline proc "contextless" (s: uint, p: []u32, pp: ^int) {
	p[pp^] = u32(u64(s) >> 32)
	p[pp^ + 1] = u32(u64(s) & 0xffffffff)
	pp^ += 2
}

// GETOFFSET: reads at p[pp^] and advances
GETOFFSET :: #force_inline proc "contextless" (p: []u32, pp: ^int) -> uint {
	s := uint(p[pp^]) << 32 | uint(p[pp^ + 1])
	pp^ += 2
	return s
}

// GETPLUSOFFSET: s from p[pp+1], p[pp+2]; pp += 2
GETPLUSOFFSET :: #force_inline proc "contextless" (p: []u32, pp: ^int) -> uint {
	s := uint(p[pp^ + 1]) << 32 | uint(p[pp^ + 2])
	pp^ += 2
	return s
}

READPLUSOFFSET :: #force_inline proc "contextless" (p: []u32, pp: int) -> uint {
	return uint(p[pp + 1]) << 32 | uint(p[pp + 2])
}

// strncmp_c8 of the pattern at p[i:] against a C string, over n code units
strncmp_c8 :: proc "contextless" (p: []u8, i: int, s: string, n: int) -> int {
	for k in 0 ..< n {
		c1 := i + k < len(p) ? u32(p[i + k]) : 0
		c2 := k < len(s) ? u32(s[k]) : 0
		if c1 != c2 do return c1 > c2 ? 1 : -1
	}
	return 0
}

// check_posix_syntax: after "[:" "[." or "[=" (ptr at the ':' '.' or '='), whether a
// terminating ":]" etc. follows; endptr gets the terminator's position
check_posix_syntax :: proc(pat: []u8, ptr_in: int, ptrend: int, endptr: ^int) -> bool {
	ptr := ptr_in
	terminator := pat[ptr]
	ptr += 1
	for ; ptrend - ptr >= 2; ptr += 1 {
		if pat[ptr] == CHAR_BACKSLASH && (pat[ptr + 1] == CHAR_RIGHT_SQUARE_BRACKET || pat[ptr + 1] == CHAR_BACKSLASH) {
			ptr += 1
		} else if (pat[ptr] == CHAR_LEFT_SQUARE_BRACKET && pat[ptr + 1] == terminator) || pat[ptr] == CHAR_RIGHT_SQUARE_BRACKET {
			return false
		} else if pat[ptr] == terminator && pat[ptr + 1] == CHAR_RIGHT_SQUARE_BRACKET {
			endptr^ = ptr
			return true
		}
	}
	return false
}

// check_posix_name: the index of a POSIX class name, or -1
check_posix_name :: proc(pat: []u8, ptr: int, len: int) -> int {
	pn := 0
	yield := 0
	for posix_name_lengths[yield] != 0 {
		if len == int(posix_name_lengths[yield]) && strncmp_c8(pat, ptr, posix_names[pn:], len) == 0 do return yield
		pn += int(posix_name_lengths[yield]) + 1
		yield += 1
	}
	return -1
}

// read_name: a group, verb or alpha assertion name. ptrptr^ is at the preceding character
// ('*' for a verb or alpha assertion)
read_name :: proc(pat: []u8, ptrptr: ^int, ptrend: int, utf: bool, terminator: u32, offsetptr: ^uint,
	nameptr: ^int, namelenptr: ^u32, errorcodeptr: ^int, cb: ^Compile_Block) -> bool {
	ptr := ptrptr^
	is_group := pat[ptr] != CHAR_ASTERISK
	ptr += 1
	is_braced := terminator == CHAR_RIGHT_CURLY_BRACKET

	failed: {
		if is_braced {
			for ptr < ptrend && (pat[ptr] == CHAR_SPACE || pat[ptr] == CHAR_HT) do ptr += 1
		}
		if ptr >= ptrend {
			errorcodeptr^ = is_group ? ERR62 : ERR60
			break failed
		}
		nameptr^ = ptr
		offsetptr^ = uint(ptr)

		if utf && is_group {
			c := GETCHAR(pat, ptr)
			type := ucd_chartype(c)
			if type == ucp_Nd {
				errorcodeptr^ = ERR44
				break failed
			}
			for {
				if type != ucp_Nd && ucp_gentype[type] != ucp_L && c != CHAR_UNDERSCORE do break
				ptr += 1
				for ptr < ptrend && pat[ptr] & 0xc0 == 0x80 do ptr += 1 // FORWARDCHARTEST
				if ptr >= ptrend do break
				c = GETCHAR(pat, ptr)
				type = ucd_chartype(c)
			}
		} else {
			if is_group && IS_DIGIT(u32(pat[ptr])) {
				errorcodeptr^ = ERR44
				break failed
			}
			for ptr < ptrend && cb.ctypes[pat[ptr]] & ctype_word != 0 do ptr += 1
		}

		if ptr > nameptr^ + MAX_NAME_SIZE {
			errorcodeptr^ = ERR48
			break failed
		}
		namelenptr^ = u32(ptr - nameptr^)

		if is_group {
			if ptr == nameptr^ {
				errorcodeptr^ = ERR62
				break failed
			}
			if is_braced {
				for ptr < ptrend && (pat[ptr] == CHAR_SPACE || pat[ptr] == CHAR_HT) do ptr += 1
			}
			if ptr >= ptrend || u32(pat[ptr]) != terminator {
				errorcodeptr^ = ERR42
				break failed
			}
			ptr += 1
		}
		ptrptr^ = ptr
		return true
	}
	ptrptr^ = ptr
	return false
}

// manage_callouts: records the previous callout's item length and sets up an automatic
// callout if enabled. previous is an index in the parsed pattern, -1 for none
manage_callouts :: proc(ptr: int, pcalloutptr: ^int, auto_callout: bool, pp: int, cb: ^Compile_Block) -> int {
	p := cb.parsed_pattern
	parsed_pattern := pp
	previous_callout := pcalloutptr^
	if previous_callout >= 0 {
		p[previous_callout + 2] = u32(uint(ptr) - uint(p[previous_callout + 1]))
	}
	if !auto_callout {
		previous_callout = -1
	} else {
		if previous_callout < 0 || previous_callout != parsed_pattern - 4 || p[previous_callout + 3] != 255 {
			previous_callout = parsed_pattern // Set up new automatic callout
			parsed_pattern += 4
			p[previous_callout] = META_CALLOUT_NUMBER
			p[previous_callout + 2] = 0
			p[previous_callout + 3] = 255
		}
		p[previous_callout + 1] = u32(ptr)
	}
	pcalloutptr^ = previous_callout
	return parsed_pattern
}

// handle_escdsw: \d \D \s \S \w \W, turned into \p tests under UCP
handle_escdsw :: proc(escape: int, p: []u32, pp: int, options, xoptions: u32) -> int {
	parsed_pattern := pp
	ascii_option: u32 = 0
	prop := ESC_p

	switch escape {
	case ESC_D:
		prop = ESC_P
		ascii_option = PCRE2_EXTRA_ASCII_BSD
	case ESC_d:
		ascii_option = PCRE2_EXTRA_ASCII_BSD
	case ESC_S:
		prop = ESC_P
		ascii_option = PCRE2_EXTRA_ASCII_BSS
	case ESC_s:
		ascii_option = PCRE2_EXTRA_ASCII_BSS
	case ESC_W:
		prop = ESC_P
		ascii_option = PCRE2_EXTRA_ASCII_BSW
	case ESC_w:
		ascii_option = PCRE2_EXTRA_ASCII_BSW
	}

	if options & PCRE2_UCP == 0 || xoptions & ascii_option != 0 {
		p[parsed_pattern] = META_ESCAPE + u32(escape)
		parsed_pattern += 1
	} else {
		p[parsed_pattern] = META_ESCAPE + u32(prop)
		parsed_pattern += 1
		switch escape {
		case ESC_d, ESC_D:
			p[parsed_pattern] = (PT_PC << 16) | ucp_Nd
			parsed_pattern += 1
		case ESC_s, ESC_S:
			p[parsed_pattern] = PT_SPACE << 16
			parsed_pattern += 1
		case ESC_w, ESC_W:
			p[parsed_pattern] = PT_WORD << 16
			parsed_pattern += 1
		}
	}
	return parsed_pattern
}

// The targets of parse_regex's gotos within the handling of an opening parenthesis
@(private)
Paren_Jump :: enum {
	None,
	Atomic_Group,
	Positive_Look_Ahead,
	Positive_Nonatomic_Look_Ahead,
	Negative_Look_Ahead,
	Post_Lookbehind,
	Post_Assertion,
	Define_Name,
	Recurse_By_Name,
	Recursion_Bynumber,
	Set_Recursion,
}

// parse_regex: the pre-scan. Returns 0 or an error code, with cb.erroroffset set
parse_regex :: proc(ptr_in: int, options_in: u32, has_lookbehind: ^bool, cb: ^Compile_Block) -> int {
	pat := cb.pattern
	P := cb.parsed_pattern
	ptr := ptr_in
	options := options_in
	c: u32
	delimiter: u32
	namelen: u32
	class_range_state: u32
	verblengthptr := -1
	verbstartptr := -1
	previous_callout := -1
	parsed_pattern := 0
	parsed_pattern_end := cb.parsed_pattern_end
	this_parsed_item := -1
	prev_parsed_item := -1
	meta_quantifier: u32 = 0
	add_after_mark: u32 = 0
	xoptions := cb.cx.extra_options
	nest_depth: u16 = 0
	after_manual_callout := 0
	expect_cond_assert := 0
	errorcode := 0
	escape: int
	i: i32
	inescq := false
	inverbname := false
	utf := options & PCRE2_UTF != 0
	auto_callout := options & PCRE2_AUTO_CALLOUT != 0
	isdupname: bool
	negate_class: bool
	okquantifier := false
	thisptr: int
	name: int
	ptrend := cb.end_pattern
	verbnamestart := 0
	top_nest := -1 // index in cb.nests, -1 for NULL
	end_nests := len(cb.nests)
	fail_back := false

	push :: #force_inline proc(v: u32, P: []u32, pp: ^int) {
		P[pp^] = v
		pp^ += 1
	}

	failed: {
		if xoptions & PCRE2_EXTRA_MATCH_LINE != 0 {
			push(META_CIRCUMFLEX, P, &parsed_pattern)
			push(META_NOCAPTURE, P, &parsed_pattern)
		} else if xoptions & PCRE2_EXTRA_MATCH_WORD != 0 {
			push(META_ESCAPE + ESC_b, P, &parsed_pattern)
			push(META_NOCAPTURE, P, &parsed_pattern)
		}

		if options & PCRE2_LITERAL != 0 {
			for ptr < ptrend {
				if parsed_pattern >= parsed_pattern_end {
					errorcode = ERR63 // Internal error (parsed pattern overflow)
					break failed
				}
				thisptr = ptr
				c = GETCHARINCTEST(pat, &ptr, utf)
				if auto_callout do parsed_pattern = manage_callouts(thisptr, &previous_callout, auto_callout, parsed_pattern, cb)
				push(c, P, &parsed_pattern)
				okquantifier = true
			}
		} else {
			// PCRE2_EXTENDED_MORE implies PCRE2_EXTENDED
			if options & PCRE2_EXTENDED_MORE != 0 do options |= PCRE2_EXTENDED

			scan: for ptr < ptrend {
				prev_expect_cond_assert: int
				min_repeat, max_repeat: u32
				set, unset: u32
				optset: ^u32
				xset, xunset: u32
				xoptset: ^u32
				terminator: u32
				prev_meta_quantifier: u32
				prev_okquantifier: bool
				tempptr: int
				offset: uint

				if parsed_pattern >= parsed_pattern_end {
					errorcode = ERR63
					break failed
				}
				if u32(nest_depth) > cb.cx.parens_nest_limit {
					errorcode = ERR19
					break failed // Parentheses too deeply nested
				}

				if this_parsed_item != parsed_pattern {
					prev_parsed_item = this_parsed_item
					this_parsed_item = parsed_pattern
				}

				thisptr = ptr
				c = GETCHARINCTEST(pat, &ptr, utf)

				// Copy quoted literals until \E
				if inescq {
					if c == CHAR_BACKSLASH && ptr < ptrend && pat[ptr] == CHAR_E {
						inescq = false
						ptr += 1
					} else {
						if expect_cond_assert > 0 {
							ptr -= 1
							errorcode = ERR28
							break failed
						}
						if inverbname {
							push(c, P, &parsed_pattern)
						} else {
							amc := after_manual_callout
							after_manual_callout -= 1
							if amc <= 0 do parsed_pattern = manage_callouts(thisptr, &previous_callout, auto_callout, parsed_pattern, cb)
							push(c, P, &parsed_pattern)
							okquantifier = true
						}
						meta_quantifier = 0
					}
					continue scan
				}

				// the "name" part of a (*VERB:NAME)
				if inverbname &&
				   (options & (PCRE2_EXTENDED | PCRE2_ALT_VERBNAMES) != (PCRE2_EXTENDED | PCRE2_ALT_VERBNAMES) ||
						   (c > 255 && (c | 1) != 0x200f && (c | 1) != 0x2029) ||
						   (c < 256 && c != CHAR_NUMBER_SIGN && cb.ctypes[c] & ctype_space == 0 && c != CHAR_NEL)) {
					switch c {
					case CHAR_RIGHT_PARENTHESIS:
						inverbname = false
						verbnamelength := uint(parsed_pattern - verblengthptr - 1)
						if ptr - verbnamestart - 1 > int(MAX_MARK) {
							ptr -= 1
							errorcode = ERR76
							break failed
						}
						P[verblengthptr] = u32(verbnamelength)
						if add_after_mark != 0 {
							push(add_after_mark, P, &parsed_pattern)
							add_after_mark = 0
						}
					case CHAR_BACKSLASH:
						if options & PCRE2_ALT_VERBNAMES != 0 {
							escape = check_escape(pat, &ptr, ptrend, &c, &errorcode, options, xoptions, false, cb)
							if errorcode != 0 do break failed
						} else {
							escape = 0 // Treat all as literal
						}
						switch escape {
						case 0:
							push(c, P, &parsed_pattern)
						case ESC_ub:
							push(CHAR_u, P, &parsed_pattern)
							push(CHAR_LEFT_CURLY_BRACKET, P, &parsed_pattern)
							okquantifier = true
						case ESC_Q:
							inescq = true
						case ESC_E: // Ignore
						case:
							errorcode = ERR40 // Invalid in verb name
							break failed
						}
					case:
						push(c, P, &parsed_pattern)
					}
					continue scan
				}

				// \Q and \E, which must not change the quantification state
				if c == CHAR_BACKSLASH && ptr < ptrend {
					if pat[ptr] == CHAR_Q || pat[ptr] == CHAR_E {
						inescq = pat[ptr] == CHAR_Q
						ptr += 1
						continue scan
					}
				}

				// white space and # comments in extended mode
				if options & PCRE2_EXTENDED != 0 {
					if c < 256 && cb.ctypes[c] & ctype_space != 0 do continue scan
					if c == CHAR_NEL || (c | 1) == 0x200f || (c | 1) == 0x2029 do continue scan
					if c == CHAR_NUMBER_SIGN {
						for ptr < ptrend {
							if is_newline_cb(cb, ptr, utf) {
								ptr += int(cb.nllen)
								break
							}
							ptr += 1
							if utf {
								for ptr < ptrend && pat[ptr] & 0xc0 == 0x80 do ptr += 1
							}
						}
						continue scan
					}
				}

				// bracketed comments
				if c == CHAR_LEFT_PARENTHESIS && ptrend - ptr >= 2 && pat[ptr] == CHAR_QUESTION_MARK && pat[ptr + 1] == CHAR_NUMBER_SIGN {
					for {
						ptr += 1
						if ptr >= ptrend || pat[ptr] == CHAR_RIGHT_PARENTHESIS do break
					}
					if ptr >= ptrend {
						errorcode = ERR18
						break failed
					}
					ptr += 1
					continue scan
				}

				// not a quantifier next: complete any previous callout, maybe an automatic one
				not_quant := c != CHAR_ASTERISK && c != CHAR_PLUS && c != CHAR_QUESTION_MARK
				if not_quant && c == CHAR_LEFT_CURLY_BRACKET {
					tempptr = ptr
					not_quant = !read_repeat_counts(pat, &tempptr, ptrend, nil, nil, &errorcode)
				}
				if not_quant {
					amc := after_manual_callout
					after_manual_callout -= 1
					if amc <= 0 {
						parsed_pattern = manage_callouts(thisptr, &previous_callout, auto_callout, parsed_pattern, cb)
						this_parsed_item = parsed_pattern
					}
				}

				// expecting a conditional assertion
				if expect_cond_assert > 0 {
					ok := c == CHAR_LEFT_PARENTHESIS && ptrend - ptr >= 3 && (pat[ptr] == CHAR_QUESTION_MARK || pat[ptr] == CHAR_ASTERISK)
					if ok {
						if pat[ptr] == CHAR_ASTERISK {
							ok = cb.ctypes[pat[ptr + 1]] & ctype_lcletter != 0
						} else {
							switch pat[ptr + 1] {
							case CHAR_C:
								ok = expect_cond_assert == 2
							case CHAR_EQUALS_SIGN, CHAR_EXCLAMATION_MARK:
							case CHAR_LESS_THAN_SIGN:
								ok = pat[ptr + 2] == CHAR_EQUALS_SIGN || pat[ptr + 2] == CHAR_EXCLAMATION_MARK
							case:
								ok = false
							}
						}
					}
					if !ok {
						ptr -= 1
						errorcode = ERR28
						break failed
					}
				}

				prev_expect_cond_assert = expect_cond_assert
				expect_cond_assert = 0

				prev_okquantifier = okquantifier
				prev_meta_quantifier = meta_quantifier
				okquantifier = false
				meta_quantifier = 0

				// a + or ? modifier after a quantifier
				if prev_meta_quantifier != 0 && (c == CHAR_QUESTION_MARK || c == CHAR_PLUS) {
					P[parsed_pattern + (prev_meta_quantifier == META_MINMAX ? -3 : -1)] =
						prev_meta_quantifier + (c == CHAR_QUESTION_MARK ? 0x00020000 : 0x00010000)
					continue scan
				}

				switch c {
				case:
					push(c, P, &parsed_pattern)
					okquantifier = true

				// ---- Escape sequence ----
				case CHAR_BACKSLASH:
					tempptr = ptr
					escape = check_escape(pat, &ptr, ptrend, &c, &errorcode, options, xoptions, false, cb)
					esc_failed := errorcode != 0
					esc: for {
						if esc_failed {
							// ESCAPE_FAILED
							if xoptions & PCRE2_EXTRA_BAD_ESCAPE_IS_LITERAL == 0 do break failed
							ptr = tempptr
							if ptr >= ptrend do c = CHAR_BACKSLASH
							else do c = GETCHARINCTEST(pat, &ptr, utf)
							escape = 0
							esc_failed = false
						}

						if escape == 0 {
							push(c, P, &parsed_pattern)
							okquantifier = true
						} else if escape < 0 {
							offset = uint(ptr - 1)
							escape = -escape
							push(META_BACKREF | u32(escape), P, &parsed_pattern)
							if escape < 10 {
								if cb.small_ref_offset[escape] == ~uint(0) do cb.small_ref_offset[escape] = offset
							} else {
								PUTOFFSET(offset, P, &parsed_pattern)
							}
							okquantifier = true
						} else {
							switch escape {
							case ESC_C:
								if options & PCRE2_NEVER_BACKSLASH_C != 0 {
									errorcode = ERR83
									esc_failed = true
									continue esc
								}
								okquantifier = true
								push(META_ESCAPE + u32(escape), P, &parsed_pattern)

							case ESC_ub:
								push(CHAR_u, P, &parsed_pattern)
								push(CHAR_LEFT_CURLY_BRACKET, P, &parsed_pattern)
								okquantifier = true

							case ESC_X, ESC_H, ESC_h, ESC_N, ESC_R, ESC_V, ESC_v:
								okquantifier = true
								push(META_ESCAPE + u32(escape), P, &parsed_pattern)

							case: // \A, \B, \b, \G, \K, \Z, \z cannot be quantified
								push(META_ESCAPE + u32(escape), P, &parsed_pattern)

							case ESC_d, ESC_D, ESC_s, ESC_S, ESC_w, ESC_W:
								okquantifier = true
								parsed_pattern = handle_escdsw(escape, P, parsed_pattern, options, xoptions)

							case ESC_P, ESC_p:
								negated: bool
								ptype, pdata: u16
								if !get_ucp(pat, &ptr, &negated, &ptype, &pdata, &errorcode, cb) {
									esc_failed = true
									continue esc
								}
								if negated do escape = escape == ESC_P ? ESC_p : ESC_P
								push(META_ESCAPE + u32(escape), P, &parsed_pattern)
								push(u32(ptype) << 16 | u32(pdata), P, &parsed_pattern)
								okquantifier = true

							case ESC_g, ESC_k:
								if ptr >= ptrend || (pat[ptr] != CHAR_LEFT_CURLY_BRACKET && pat[ptr] != CHAR_LESS_THAN_SIGN && pat[ptr] != CHAR_APOSTROPHE) {
									errorcode = escape == ESC_g ? ERR57 : ERR69
									esc_failed = true
									continue esc
								}
								terminator = pat[ptr] == CHAR_LESS_THAN_SIGN ? CHAR_GREATER_THAN_SIGN : pat[ptr] == CHAR_APOSTROPHE ? CHAR_APOSTROPHE : CHAR_RIGHT_CURLY_BRACKET

								// a non-braced \g: a numerical recursion?
								if escape == ESC_g && terminator != CHAR_RIGHT_CURLY_BRACKET {
									p := ptr + 1
									if read_number(pat, &p, ptrend, i32(cb.bracount), MAX_GROUP_NUMBER, ERR61, &i, &errorcode) {
										if p >= ptrend || u32(pat[p]) != terminator {
											errorcode = ERR57
											esc_failed = true
											continue esc
										}
										ptr = p
										// SET_RECURSION
										push(META_RECURSE | u32(i), P, &parsed_pattern)
										offset = uint(ptr)
										ptr += 1
										PUTOFFSET(offset, P, &parsed_pattern)
										okquantifier = true
										break esc
									}
									if errorcode != 0 {
										esc_failed = true
										continue esc
									}
								}

								if !read_name(pat, &ptr, ptrend, utf, terminator, &offset, &name, &namelen, &errorcode, cb) {
									esc_failed = true
									continue esc
								}
								push((escape == ESC_k || terminator == CHAR_RIGHT_CURLY_BRACKET) ? META_BACKREF_BYNAME : META_RECURSE_BYNAME, P, &parsed_pattern)
								push(namelen, P, &parsed_pattern)
								PUTOFFSET(offset, P, &parsed_pattern)
								okquantifier = true
							}
						}
						break esc
					}

				// ---- Single-character special items ----
				case CHAR_CIRCUMFLEX_ACCENT:
					push(META_CIRCUMFLEX, P, &parsed_pattern)
				case CHAR_DOLLAR_SIGN:
					push(META_DOLLAR, P, &parsed_pattern)
				case CHAR_DOT:
					push(META_DOT, P, &parsed_pattern)
					okquantifier = true

				// ---- Quantifiers ----
				case CHAR_ASTERISK, CHAR_PLUS, CHAR_QUESTION_MARK, CHAR_LEFT_CURLY_BRACKET:
					if c == CHAR_ASTERISK {
						meta_quantifier = META_ASTERISK
					} else if c == CHAR_PLUS {
						meta_quantifier = META_PLUS
					} else if c == CHAR_QUESTION_MARK {
						meta_quantifier = META_QUERY
					} else {
						if !read_repeat_counts(pat, &ptr, ptrend, &min_repeat, &max_repeat, &errorcode) {
							if errorcode != 0 do break failed // Error in quantifier
							push(c, P, &parsed_pattern) // Not a quantifier
							okquantifier = true
							break
						}
						meta_quantifier = META_MINMAX
					}

					// CHECK_QUANTIFIER
					if !prev_okquantifier {
						errorcode = ERR9
						fail_back = true
						break failed
					}

					// a quantified (*ACCEPT) is wrapped in non-capturing brackets
					if P[prev_parsed_item] == META_ACCEPT {
						for p := parsed_pattern - 1; p >= verbstartptr; p -= 1 do P[p + 1] = P[p]
						P[verbstartptr] = META_NOCAPTURE
						P[parsed_pattern + 1] = META_KET
						parsed_pattern += 2
					}

					push(meta_quantifier, P, &parsed_pattern)
					if c == CHAR_LEFT_CURLY_BRACKET {
						push(min_repeat, P, &parsed_pattern)
						push(max_repeat, P, &parsed_pattern)
					}

				// ---- Character class ----
				case CHAR_LEFT_SQUARE_BRACKET:
					okquantifier = true

					// [[:<:]] and [[:>:]]: \b(?=\w) and \b(?<=\w)
					if ptrend - ptr >= 6 && (strncmp_c8(pat, ptr, "[:<:]]", 6) == 0 || strncmp_c8(pat, ptr, "[:>:]]", 6) == 0) {
						push(META_ESCAPE + ESC_b, P, &parsed_pattern)
						if pat[ptr + 2] == CHAR_LESS_THAN_SIGN {
							push(META_LOOKAHEAD, P, &parsed_pattern)
						} else {
							push(META_LOOKBEHIND, P, &parsed_pattern)
							has_lookbehind^ = true
							PUTOFFSET(0, P, &parsed_pattern)
						}
						if options & PCRE2_UCP == 0 {
							push(META_ESCAPE + ESC_w, P, &parsed_pattern)
						} else {
							push(META_ESCAPE + ESC_p, P, &parsed_pattern)
							push(PT_WORD << 16, P, &parsed_pattern)
						}
						push(META_KET, P, &parsed_pattern)
						ptr += 6
						break
					}

					// POSIX class syntax at the top level is an error, as in Perl
					if ptr < ptrend && (pat[ptr] == CHAR_COLON || pat[ptr] == CHAR_DOT || pat[ptr] == CHAR_EQUALS_SIGN) &&
					   check_posix_syntax(pat, ptr, ptrend, &tempptr) {
						errorcode = pat[ptr] == CHAR_COLON ? ERR12 : ERR13
						ptr -= 1
						break failed
					}

					negate_class = false
					for ptr < ptrend {
						c = GETCHARINCTEST(pat, &ptr, utf)
						if c == CHAR_BACKSLASH {
							if ptr < ptrend && pat[ptr] == CHAR_E {
								ptr += 1
							} else if ptrend - ptr >= 3 && strncmp_c8(pat, ptr, "Q\\E", 3) == 0 {
								ptr += 3
							} else {
								break
							}
						} else if options & PCRE2_EXTENDED_MORE != 0 && (c == CHAR_SPACE || c == CHAR_HT) {
							continue
						} else if !negate_class && c == CHAR_CIRCUMFLEX_ACCENT {
							negate_class = true
						} else {
							break
						}
					}

					// empty classes only with the option
					if c == CHAR_RIGHT_SQUARE_BRACKET && cb.external_options & PCRE2_ALLOW_EMPTY_CLASS != 0 {
						push(negate_class ? META_CLASS_EMPTY_NOT : META_CLASS_EMPTY, P, &parsed_pattern)
						break
					}

					push(negate_class ? META_CLASS_NOT : META_CLASS, P, &parsed_pattern)
					class_range_state = RANGE_NO

					class: for {
						char_is_literal := true
						class_literal := false

						class_continue: {
							if inescq {
								if c == CHAR_BACKSLASH && ptr < ptrend && pat[ptr] == CHAR_E {
									inescq = false
									ptr += 1
									break class_continue
								}
								class_literal = true
							} else if options & PCRE2_EXTENDED_MORE != 0 && (c == CHAR_SPACE || c == CHAR_HT) {
								break class_continue
							} else if c == CHAR_LEFT_SQUARE_BRACKET && ptrend - ptr >= 3 &&
							   (pat[ptr] == CHAR_COLON || pat[ptr] == CHAR_DOT || pat[ptr] == CHAR_EQUALS_SIGN) &&
							   check_posix_syntax(pat, ptr, ptrend, &tempptr) {
								posix_negate := false
								if class_range_state == RANGE_STARTED {
									errorcode = ERR50
									break failed
								}
								if pat[ptr] != CHAR_COLON {
									errorcode = ERR13
									fail_back = true
									break failed
								}
								ptr += 1
								if pat[ptr] == CHAR_CIRCUMFLEX_ACCENT {
									posix_negate = true
									ptr += 1
								}
								posix_class := check_posix_name(pat, ptr, tempptr - ptr)
								if posix_class < 0 {
									errorcode = ERR30
									break failed
								}
								ptr = tempptr + 2

								if ptr < ptrend - 1 && pat[ptr] == CHAR_MINUS && pat[ptr + 1] != CHAR_RIGHT_SQUARE_BRACKET {
									errorcode = ERR50
									break failed
								}
								class_range_state = RANGE_NO

								if options & PCRE2_UCP != 0 && xoptions & PCRE2_EXTRA_ASCII_POSIX == 0 &&
								   !(xoptions & PCRE2_EXTRA_ASCII_DIGIT != 0 && (posix_class == PC_DIGIT || posix_class == PC_XDIGIT)) {
									ptype := posix_substitutes[2 * posix_class]
									pvalue := posix_substitutes[2 * posix_class + 1]
									if ptype >= 0 {
										push(META_ESCAPE + (posix_negate ? ESC_P : ESC_p), P, &parsed_pattern)
										push(u32(ptype) << 16 | u32(pvalue), P, &parsed_pattern)
										break class_continue
									}
									if pvalue != 0 {
										push(META_ESCAPE + (posix_negate ? ESC_H : ESC_h), P, &parsed_pattern)
										break class_continue
									}
								}
								push(posix_negate ? META_POSIX_NEG : META_POSIX, P, &parsed_pattern)
								push(u32(posix_class), P, &parsed_pattern)
							} else if c == CHAR_MINUS && class_range_state >= RANGE_OK_ESCAPED {
								push(class_range_state == RANGE_OK_LITERAL ? META_RANGE_LITERAL : META_RANGE_ESCAPED, P, &parsed_pattern)
								class_range_state = RANGE_STARTED
							} else if c != CHAR_BACKSLASH {
								class_literal = true
							} else {
								// escapes in a class
								tempptr = ptr
								escape = check_escape(pat, &ptr, ptrend, &c, &errorcode, options, xoptions, true, cb)
								if errorcode != 0 {
									if xoptions & PCRE2_EXTRA_BAD_ESCAPE_IS_LITERAL == 0 do break failed
									ptr = tempptr
									if ptr >= ptrend do c = CHAR_BACKSLASH
									else do c = GETCHARINCTEST(pat, &ptr, utf)
									escape = 0
								}

								switch escape {
								case 0: // Escaped character code point is in c
									char_is_literal = false
									class_literal = true
								case ESC_b:
									c = CHAR_BS // \b is backspace in a class
									char_is_literal = false
									class_literal = true
								case ESC_Q:
									inescq = true
									break class_continue
								case ESC_E: // Ignore orphan \E
									break class_continue
								case ESC_B, ESC_R, ESC_X:
									errorcode = ERR7
									ptr -= 1
									break failed
								}

								if !class_literal {
									if class_range_state == RANGE_STARTED {
										errorcode = ERR50
										break failed
									}
									class_range_state = RANGE_NO
									switch escape {
									case ESC_N:
										errorcode = ERR71
										break failed
									case ESC_H, ESC_h, ESC_V, ESC_v:
										push(META_ESCAPE + u32(escape), P, &parsed_pattern)
									case ESC_d, ESC_D, ESC_s, ESC_S, ESC_w, ESC_W:
										parsed_pattern = handle_escdsw(escape, P, parsed_pattern, options, xoptions)
									case ESC_P, ESC_p:
										negated: bool
										ptype, pdata: u16
										if !get_ucp(pat, &ptr, &negated, &ptype, &pdata, &errorcode, cb) do break failed
										if negated do escape = escape == ESC_P ? ESC_p : ESC_P
										push(META_ESCAPE + u32(escape), P, &parsed_pattern)
										push(u32(ptype) << 16 | u32(pdata), P, &parsed_pattern)
									case:
										errorcode = ERR7
										ptr -= 1
										break failed
									}

									if ptr < ptrend - 1 && pat[ptr] == CHAR_MINUS && pat[ptr + 1] != CHAR_RIGHT_SQUARE_BRACKET {
										errorcode = ERR50
										break failed
									}
								}
							}

							if class_literal {
								// CLASS_LITERAL
								if class_range_state == RANGE_STARTED {
									if c == P[parsed_pattern - 2] {
										parsed_pattern -= 1 // Optimize one-char range
									} else if P[parsed_pattern - 2] > c {
										errorcode = ERR8
										fail_back = true
										break failed
									} else {
										if !char_is_literal && P[parsed_pattern - 1] == META_RANGE_LITERAL {
											P[parsed_pattern - 1] = META_RANGE_ESCAPED
										}
										push(c, P, &parsed_pattern)
										okquantifier = true
									}
									class_range_state = RANGE_NO
								} else {
									class_range_state = char_is_literal ? RANGE_OK_LITERAL : RANGE_OK_ESCAPED
									push(c, P, &parsed_pattern)
									okquantifier = true
								}
							}
						}

						// CLASS_CONTINUE
						if ptr >= ptrend {
							errorcode = ERR6 // Missing terminating ']'
							break failed
						}
						c = GETCHARINCTEST(pat, &ptr, utf)
						if c == CHAR_RIGHT_SQUARE_BRACKET && !inescq do break class
					}

					// -] at the end of a class is a literal '-'
					if class_range_state == RANGE_STARTED {
						P[parsed_pattern - 1] = CHAR_MINUS
						class_range_state = RANGE_NO
					}
					push(META_CLASS_END, P, &parsed_pattern)

				// ---- Opening parenthesis ----
				case CHAR_LEFT_PARENTHESIS:
					if ptr >= ptrend {
						errorcode = ERR14
						break failed
					}
					jump := Paren_Jump.None

					if pat[ptr] != CHAR_QUESTION_MARK {
						if pat[ptr] != CHAR_ASTERISK {
							nest_depth += 1
							if options & PCRE2_NO_AUTO_CAPTURE == 0 {
								if cb.bracount >= MAX_GROUP_NUMBER {
									errorcode = ERR97
									break failed
								}
								cb.bracount += 1
								push(META_CAPTURE | cb.bracount, P, &parsed_pattern)
							} else {
								push(META_NOCAPTURE, P, &parsed_pattern)
							}
						} else if ptrend - ptr <= 1 || pat[ptr + 1] == CHAR_RIGHT_PARENTHESIS {
							if ptrend - ptr > 1 do c = u32(pat[ptr + 1])
							break
						} else if c = u32(pat[ptr + 1]); cb.ctypes[c] & ctype_lcletter != 0 {
							// alpha assertions such as (*pla:...)
							meta: u32
							vn := 0
							if !read_name(pat, &ptr, ptrend, utf, 0, &offset, &name, &namelen, &errorcode, cb) do break failed
							if ptr >= ptrend || pat[ptr] != CHAR_COLON {
								errorcode = ERR95 // Malformed
								break failed
							}
							ai := 0
							for ai = 0; ai < len(alasmeta); ai += 1 {
								if namelen == alasmeta[ai].len && strncmp_c8(pat, name, alasnames[vn:], int(namelen)) == 0 do break
								vn += int(alasmeta[ai].len) + 1
							}
							if ai >= len(alasmeta) {
								errorcode = ERR95 // Alpha assertion not recognized
								break failed
							}
							meta = alasmeta[ai].meta
							if prev_expect_cond_assert > 0 && (meta < META_LOOKAHEAD || meta > META_LOOKBEHINDNOT) {
								errorcode = (meta == META_LOOKAHEAD_NA || meta == META_LOOKBEHIND_NA) ? ERR98 : ERR28
								break failed
							}
							switch meta {
							case META_ATOMIC:
								jump = .Atomic_Group
							case META_LOOKAHEAD:
								jump = .Positive_Look_Ahead
							case META_LOOKAHEAD_NA:
								jump = .Positive_Nonatomic_Look_Ahead
							case META_LOOKAHEADNOT:
								jump = .Negative_Look_Ahead
							case META_LOOKBEHIND, META_LOOKBEHINDNOT, META_LOOKBEHIND_NA:
								push(meta, P, &parsed_pattern)
								ptr -= 1
								jump = .Post_Lookbehind
							case META_SCRIPT_RUN, META_ATOMIC_SCRIPT_RUN:
								push(META_SCRIPT_RUN, P, &parsed_pattern)
								nest_depth += 1
								ptr += 1
								if meta == META_ATOMIC_SCRIPT_RUN {
									push(META_ATOMIC, P, &parsed_pattern)
									if top_nest < 0 {
										top_nest = 0
									} else {
										top_nest += 1
										if top_nest >= end_nests {
											errorcode = ERR84
											break failed
										}
									}
									cb.nests[top_nest].nest_depth = nest_depth
									cb.nests[top_nest].flags = NSF_ATOMICSR
									cb.nests[top_nest].options = options & PARSE_TRACKED_OPTIONS
									cb.nests[top_nest].xoptions = xoptions & PARSE_TRACKED_EXTRA_OPTIONS
								}
							case:
								errorcode = ERR89
								break failed
							}
						} else {
							// (*VERB) and (*VERB:NAME)
							vn := 0
							if !read_name(pat, &ptr, ptrend, utf, 0, &offset, &name, &namelen, &errorcode, cb) do break failed
							if ptr >= ptrend || (pat[ptr] != CHAR_COLON && pat[ptr] != CHAR_RIGHT_PARENTHESIS) {
								errorcode = ERR60 // Malformed
								break failed
							}
							vi := 0
							for vi = 0; vi < len(verbs); vi += 1 {
								if namelen == verbs[vi].len && strncmp_c8(pat, name, verbnames[vn:], int(namelen)) == 0 do break
								vn += int(verbs[vi].len) + 1
							}
							if vi >= len(verbs) {
								errorcode = ERR60 // Verb not recognized
								break failed
							}
							// an empty argument is no argument
							if pat[ptr] == CHAR_COLON && ptr + 1 < ptrend && pat[ptr + 1] == CHAR_RIGHT_PARENTHESIS do ptr += 1
							if verbs[vi].has_arg > 0 && pat[ptr] != CHAR_COLON {
								errorcode = ERR66
								break failed
							}
							verbstartptr = parsed_pattern
							okquantifier = verbs[vi].meta == META_ACCEPT

							b := pat[ptr]
							ptr += 1
							if b == CHAR_COLON {
								if verbs[vi].has_arg < 0 {
									add_after_mark = verbs[vi].meta
									push(META_MARK, P, &parsed_pattern)
								} else {
									push(verbs[vi].meta + (verbs[vi].meta != META_MARK ? 0x00010000 : 0), P, &parsed_pattern)
								}
								verblengthptr = parsed_pattern
								parsed_pattern += 1
								verbnamestart = ptr
								inverbname = true
							} else {
								push(verbs[vi].meta, P, &parsed_pattern)
							}
						}
					} else {
						// ---- Items starting (? ----
						ptr += 1
						if ptr >= ptrend {
							errorcode = ERR14
							break failed
						}

						switch pat[ptr] {
						case:
							if pat[ptr] == CHAR_MINUS && ptrend - ptr > 1 && IS_DIGIT(u32(pat[ptr + 1])) {
								jump = .Recursion_Bynumber
								break
							}
							// (?| or an option setting, perhaps with a non-capturing group
							nest_depth += 1
							if top_nest < 0 {
								top_nest = 0
							} else {
								top_nest += 1
								if top_nest >= end_nests {
									errorcode = ERR84
									break failed
								}
							}
							tn := &cb.nests[top_nest]
							tn.nest_depth = nest_depth
							tn.flags = 0
							tn.options = options & PARSE_TRACKED_OPTIONS
							tn.xoptions = xoptions & PARSE_TRACKED_EXTRA_OPTIONS

							if pat[ptr] == CHAR_VERTICAL_LINE {
								tn.reset_group = u16(cb.bracount)
								tn.max_group = u16(cb.bracount)
								tn.flags |= NSF_RESET
								cb.external_flags |= PCRE2_DUPCAPUSED
								push(META_NOCAPTURE, P, &parsed_pattern)
								ptr += 1
							} else {
								hyphenok := true
								oldoptions := options
								oldxoptions := xoptions

								tn.reset_group = 0
								tn.max_group = 0
								set = 0
								unset = 0
								optset = &set
								xset = 0
								xunset = 0
								xoptset = &xset

								// ^ at the start unsets irmnsx and disables the use of -
								if ptr < ptrend && pat[ptr] == CHAR_CIRCUMFLEX_ACCENT {
									options &~= PCRE2_CASELESS | PCRE2_MULTILINE | PCRE2_NO_AUTO_CAPTURE | PCRE2_DOTALL | PCRE2_EXTENDED | PCRE2_EXTENDED_MORE
									xoptions &~= PCRE2_EXTRA_CASELESS_RESTRICT
									hyphenok = false
									ptr += 1
								}

								for ptr < ptrend && pat[ptr] != CHAR_RIGHT_PARENTHESIS && pat[ptr] != CHAR_COLON {
									oc := pat[ptr]
									ptr += 1
									switch oc {
									case CHAR_MINUS:
										if !hyphenok {
											errorcode = ERR94
											ptr -= 1
											break failed
										}
										optset = &unset
										xoptset = &xunset
										hyphenok = false
									case CHAR_a:
										if ptr < ptrend {
											if pat[ptr] == CHAR_D {
												xoptset^ |= PCRE2_EXTRA_ASCII_BSD
												ptr += 1
												break
											}
											if pat[ptr] == CHAR_P {
												xoptset^ |= PCRE2_EXTRA_ASCII_POSIX | PCRE2_EXTRA_ASCII_DIGIT
												ptr += 1
												break
											}
											if pat[ptr] == CHAR_S {
												xoptset^ |= PCRE2_EXTRA_ASCII_BSS
												ptr += 1
												break
											}
											if pat[ptr] == CHAR_T {
												xoptset^ |= PCRE2_EXTRA_ASCII_DIGIT
												ptr += 1
												break
											}
											if pat[ptr] == CHAR_W {
												xoptset^ |= PCRE2_EXTRA_ASCII_BSW
												ptr += 1
												break
											}
										}
										xoptset^ |= PCRE2_EXTRA_ASCII_BSD | PCRE2_EXTRA_ASCII_BSS | PCRE2_EXTRA_ASCII_BSW | PCRE2_EXTRA_ASCII_DIGIT | PCRE2_EXTRA_ASCII_POSIX
									case CHAR_J:
										optset^ |= PCRE2_DUPNAMES
										cb.external_flags |= PCRE2_JCHANGED
									case CHAR_i:
										optset^ |= PCRE2_CASELESS
									case CHAR_m:
										optset^ |= PCRE2_MULTILINE
									case CHAR_n:
										optset^ |= PCRE2_NO_AUTO_CAPTURE
									case CHAR_r:
										xoptset^ |= PCRE2_EXTRA_CASELESS_RESTRICT
									case CHAR_s:
										optset^ |= PCRE2_DOTALL
									case CHAR_U:
										optset^ |= PCRE2_UNGREEDY
									case CHAR_x:
										optset^ |= PCRE2_EXTENDED
										if ptr < ptrend && pat[ptr] == CHAR_x {
											optset^ |= PCRE2_EXTENDED_MORE
											ptr += 1
										}
									case:
										errorcode = ERR11
										ptr -= 1
										break failed
									}
								}

								if set & (PCRE2_EXTENDED | PCRE2_EXTENDED_MORE) == PCRE2_EXTENDED || unset & PCRE2_EXTENDED != 0 {
									unset |= PCRE2_EXTENDED_MORE
								}
								options = (options | set) & ~unset
								xoptions = (xoptions | xset) & ~xunset

								if ptr >= ptrend {
									errorcode = ERR14
									break failed
								}
								b := pat[ptr]
								ptr += 1
								if b == CHAR_RIGHT_PARENTHESIS {
									nest_depth -= 1 // not a nested group after all
									if top_nest > 0 && cb.nests[top_nest - 1].nest_depth == nest_depth {
										top_nest -= 1
									} else {
										cb.nests[top_nest].nest_depth = nest_depth
									}
								} else {
									push(META_NOCAPTURE, P, &parsed_pattern)
								}

								if options != oldoptions || xoptions != oldxoptions {
									push(META_OPTIONS, P, &parsed_pattern)
									push(options, P, &parsed_pattern)
									push(xoptions, P, &parsed_pattern)
								}
							}

						// ---- Python syntax support ----
						case CHAR_P:
							ptr += 1
							if ptr >= ptrend {
								errorcode = ERR14
								break failed
							}
							if pat[ptr] == CHAR_LESS_THAN_SIGN {
								terminator = CHAR_GREATER_THAN_SIGN
								jump = .Define_Name
								break
							}
							if pat[ptr] == CHAR_GREATER_THAN_SIGN {
								jump = .Recurse_By_Name
								break
							}
							if pat[ptr] != CHAR_EQUALS_SIGN {
								errorcode = ERR41
								break failed
							}
							if !read_name(pat, &ptr, ptrend, utf, CHAR_RIGHT_PARENTHESIS, &offset, &name, &namelen, &errorcode, cb) do break failed
							push(META_BACKREF_BYNAME, P, &parsed_pattern)
							push(namelen, P, &parsed_pattern)
							PUTOFFSET(offset, P, &parsed_pattern)
							okquantifier = true

						// ---- Recursion/subroutine calls by number ----
						case CHAR_R:
							i = 0 // (?R) == (?R0)
							ptr += 1
							if ptr >= ptrend || pat[ptr] != CHAR_RIGHT_PARENTHESIS {
								errorcode = ERR58
								break failed
							}
							jump = .Set_Recursion

						case CHAR_PLUS:
							if ptrend - ptr < 2 || !IS_DIGIT(u32(pat[ptr + 1])) {
								errorcode = ERR29 // Missing number
								break failed
							}
							jump = .Recursion_Bynumber

						case CHAR_0 ..= CHAR_9:
							jump = .Recursion_Bynumber

						// ---- Recursion/subroutine calls by name ----
						case CHAR_AMPERSAND:
							jump = .Recurse_By_Name

						// ---- Callout with numerical or string argument ----
						case CHAR_C:
							ptr += 1
							if ptr >= ptrend {
								errorcode = ERR14
								break failed
							}
							expect_cond_assert = prev_expect_cond_assert - 1

							// abolish an automatic callout just before
							if previous_callout >= 0 && options & PCRE2_AUTO_CALLOUT != 0 && previous_callout == parsed_pattern - 4 && P[parsed_pattern - 1] == 255 {
								parsed_pattern = previous_callout
							}
							previous_callout = parsed_pattern
							after_manual_callout = 1

							if pat[ptr] != CHAR_RIGHT_PARENTHESIS && !IS_DIGIT(u32(pat[ptr])) {
								startptr := ptr
								delimiter = 0
								for di := 0; callout_start_delims[di] != 0; di += 1 {
									if u32(pat[ptr]) == callout_start_delims[di] {
										delimiter = callout_end_delims[di]
										break
									}
								}
								if delimiter == 0 {
									errorcode = ERR82
									break failed
								}
								P[parsed_pattern] = META_CALLOUT_STRING
								parsed_pattern += 3 // Skip pattern info
								for {
									ptr += 1
									if ptr >= ptrend {
										errorcode = ERR81
										ptr = startptr
										break failed
									}
									if u32(pat[ptr]) == delimiter {
										ptr += 1
										if ptr >= ptrend || u32(pat[ptr]) != delimiter do break
									}
								}
								calloutlength := uint(ptr - startptr)
								if calloutlength > 0xffffffff {
									errorcode = ERR72
									break failed
								}
								push(u32(calloutlength), P, &parsed_pattern)
								offset = uint(startptr)
								PUTOFFSET(offset, P, &parsed_pattern)
							} else {
								n := 0
								P[parsed_pattern] = META_CALLOUT_NUMBER
								parsed_pattern += 3
								for ptr < ptrend && IS_DIGIT(u32(pat[ptr])) {
									n = n * 10 + int(pat[ptr]) - CHAR_0
									ptr += 1
									if n > 255 {
										errorcode = ERR38
										break failed
									}
								}
								push(u32(n), P, &parsed_pattern)
							}

							if ptr >= ptrend || pat[ptr] != CHAR_RIGHT_PARENTHESIS {
								errorcode = ERR39
								break failed
							}
							ptr += 1
							P[previous_callout + 1] = u32(ptr)
							P[previous_callout + 2] = 0

						// ---- Conditional group ----
						case CHAR_LEFT_PARENTHESIS:
							ptr += 1
							if ptr >= ptrend {
								errorcode = ERR14
								break failed
							}
							nest_depth += 1

							if pat[ptr] == CHAR_QUESTION_MARK || pat[ptr] == CHAR_ASTERISK {
								push(META_COND_ASSERT, P, &parsed_pattern)
								ptr -= 1 // back to the opening parenthesis
								expect_cond_assert = 2
								break
							}

							if read_number(pat, &ptr, ptrend, i32(cb.bracount), MAX_GROUP_NUMBER, ERR61, &i, &errorcode) {
								if i <= 0 {
									errorcode = ERR15
									break failed
								}
								push(META_COND_NUMBER, P, &parsed_pattern)
								offset = uint(ptr - 2)
								PUTOFFSET(offset, P, &parsed_pattern)
								push(u32(i), P, &parsed_pattern)
							} else if errorcode != 0 {
								break failed // Number too big
							} else if ptrend - ptr >= 10 && strncmp_c8(pat, ptr, "VERSION", 7) == 0 && pat[ptr + 7] != CHAR_RIGHT_PARENTHESIS {
								// (?(VERSION[>]=n.m)
								ge: u32 = 0
								major: i32 = 0
								minor := 0
								bad_version: {
									ptr += 7
									if pat[ptr] == CHAR_GREATER_THAN_SIGN {
										ge = 1
										ptr += 1
									}
									if pat[ptr] != CHAR_EQUALS_SIGN do break bad_version
									ptr += 1
									if !IS_DIGIT(u32(pat[ptr])) do break bad_version
									if !read_number(pat, &ptr, ptrend, -1, 1000, ERR79, &major, &errorcode) do break failed
									if ptr >= ptrend do break bad_version
									if pat[ptr] == CHAR_DOT {
										ptr += 1
										if ptr >= ptrend || !IS_DIGIT(u32(pat[ptr])) do break bad_version
										minor = (int(pat[ptr]) - CHAR_0) * 10
										ptr += 1
										if ptr >= ptrend do break bad_version
										if IS_DIGIT(u32(pat[ptr])) {
											minor += int(pat[ptr]) - CHAR_0
											ptr += 1
										}
										if ptr >= ptrend || pat[ptr] != CHAR_RIGHT_PARENTHESIS do break bad_version
									}
									push(META_COND_VERSION, P, &parsed_pattern)
									push(ge, P, &parsed_pattern)
									push(u32(major), P, &parsed_pattern)
									push(u32(minor), P, &parsed_pattern)

									if ptr >= ptrend || pat[ptr] != CHAR_RIGHT_PARENTHESIS {
										errorcode = ERR24
										break failed
									}
									ptr += 1
									break
								}
								errorcode = ERR79
								break failed
							} else {
								was_r_ampersand := false
								if pat[ptr] == CHAR_R && ptrend - ptr > 1 && pat[ptr + 1] == CHAR_AMPERSAND {
									terminator = CHAR_RIGHT_PARENTHESIS
									was_r_ampersand = true
									ptr += 1
								} else if pat[ptr] == CHAR_LESS_THAN_SIGN {
									terminator = CHAR_GREATER_THAN_SIGN
								} else if pat[ptr] == CHAR_APOSTROPHE {
									terminator = CHAR_APOSTROPHE
								} else {
									terminator = CHAR_RIGHT_PARENTHESIS
									ptr -= 1 // Point to char before name
								}
								if !read_name(pat, &ptr, ptrend, utf, terminator, &offset, &name, &namelen, &errorcode, cb) do break failed

								if was_r_ampersand {
									P[parsed_pattern] = META_COND_RNAME
									ptr -= 1 // Back to closing parens
								} else if terminator == CHAR_RIGHT_PARENTHESIS {
									if namelen == 6 && strncmp_c8(pat, name, "DEFINE", 6) == 0 {
										P[parsed_pattern] = META_COND_DEFINE
									} else {
										k := 1
										for k = 1; k < int(namelen); k += 1 {
											if !IS_DIGIT(u32(pat[name + k])) do break
										}
										P[parsed_pattern] = (pat[name] == CHAR_R && k >= int(namelen)) ? META_COND_RNUMBER : META_COND_NAME
									}
									ptr -= 1 // Back to closing parens
								} else {
									P[parsed_pattern] = META_COND_NAME
								}

								was := P[parsed_pattern]
								parsed_pattern += 1
								if was != META_COND_DEFINE do push(namelen, P, &parsed_pattern)
								PUTOFFSET(offset, P, &parsed_pattern)
							}

							if ptr >= ptrend || pat[ptr] != CHAR_RIGHT_PARENTHESIS {
								errorcode = ERR24
								break failed
							}
							ptr += 1

						// ---- Atomic group ----
						case CHAR_GREATER_THAN_SIGN:
							jump = .Atomic_Group

						// ---- Lookahead assertions ----
						case CHAR_EQUALS_SIGN:
							jump = .Positive_Look_Ahead
						case CHAR_ASTERISK:
							jump = .Positive_Nonatomic_Look_Ahead
						case CHAR_EXCLAMATION_MARK:
							jump = .Negative_Look_Ahead

						// ---- Lookbehind assertions ----
						case CHAR_LESS_THAN_SIGN:
							if ptrend - ptr <= 1 || (pat[ptr + 1] != CHAR_EQUALS_SIGN && pat[ptr + 1] != CHAR_EXCLAMATION_MARK && pat[ptr + 1] != CHAR_ASTERISK) {
								terminator = CHAR_GREATER_THAN_SIGN
								jump = .Define_Name
								break
							}
							push(pat[ptr + 1] == CHAR_EQUALS_SIGN ? META_LOOKBEHIND : pat[ptr + 1] == CHAR_EXCLAMATION_MARK ? META_LOOKBEHINDNOT : META_LOOKBEHIND_NA, P, &parsed_pattern)
							jump = .Post_Lookbehind

						// ---- Define a named group ----
						case CHAR_APOSTROPHE:
							terminator = CHAR_APOSTROPHE
							jump = .Define_Name
						}
					}

					// the shared tails the C reaches by goto
					paren: for jump != .None {
						j := jump
						jump = .None
						switch j {
						case .None:
						case .Recursion_Bynumber:
							if !read_number(pat, &ptr, ptrend, IS_DIGIT(u32(pat[ptr])) ? -1 : i32(cb.bracount), MAX_GROUP_NUMBER, ERR61, &i, &errorcode) do break failed
							if i < 0 { // NB (?0) is permitted
								errorcode = ERR15 // Unknown group
								fail_back = true
								break failed
							}
							if ptr >= ptrend || pat[ptr] != CHAR_RIGHT_PARENTHESIS {
								errorcode = ERR14
								break failed
							}
							jump = .Set_Recursion
						case .Set_Recursion:
							push(META_RECURSE | u32(i), P, &parsed_pattern)
							offset = uint(ptr)
							ptr += 1
							PUTOFFSET(offset, P, &parsed_pattern)
							okquantifier = true
						case .Recurse_By_Name:
							if !read_name(pat, &ptr, ptrend, utf, CHAR_RIGHT_PARENTHESIS, &offset, &name, &namelen, &errorcode, cb) do break failed
							push(META_RECURSE_BYNAME, P, &parsed_pattern)
							push(namelen, P, &parsed_pattern)
							PUTOFFSET(offset, P, &parsed_pattern)
							okquantifier = true
						case .Atomic_Group:
							push(META_ATOMIC, P, &parsed_pattern)
							nest_depth += 1
							ptr += 1
						case .Positive_Look_Ahead:
							push(META_LOOKAHEAD, P, &parsed_pattern)
							ptr += 1
							jump = .Post_Assertion
						case .Positive_Nonatomic_Look_Ahead:
							push(META_LOOKAHEAD_NA, P, &parsed_pattern)
							ptr += 1
							jump = .Post_Assertion
						case .Negative_Look_Ahead:
							push(META_LOOKAHEADNOT, P, &parsed_pattern)
							ptr += 1
							jump = .Post_Assertion
						case .Post_Lookbehind:
							has_lookbehind^ = true
							offset = uint(ptr - 2)
							PUTOFFSET(offset, P, &parsed_pattern)
							ptr += 2
							jump = .Post_Assertion
						case .Post_Assertion:
							nest_depth += 1
							if prev_expect_cond_assert > 0 {
								if top_nest < 0 {
									top_nest = 0
								} else {
									top_nest += 1
									if top_nest >= end_nests {
										errorcode = ERR84
										break failed
									}
								}
								cb.nests[top_nest].nest_depth = nest_depth
								cb.nests[top_nest].flags = NSF_CONDASSERT
								cb.nests[top_nest].options = options & PARSE_TRACKED_OPTIONS
								cb.nests[top_nest].xoptions = xoptions & PARSE_TRACKED_EXTRA_OPTIONS
							}
						case .Define_Name:
							if !read_name(pat, &ptr, ptrend, utf, terminator, &offset, &name, &namelen, &errorcode, cb) do break failed
							if cb.bracount >= MAX_GROUP_NUMBER {
								errorcode = ERR97
								break failed
							}
							cb.bracount += 1
							push(META_CAPTURE | cb.bracount, P, &parsed_pattern)
							nest_depth += 1

							if int(cb.names_found) >= MAX_NAME_COUNT {
								errorcode = ERR49
								break failed
							}
							if namelen + IMM2_SIZE + 1 > u32(cb.name_entry_size) do cb.name_entry_size = u16(namelen + IMM2_SIZE + 1)

							isdupname = false
							k := 0
							for k = 0; k < int(cb.names_found); k += 1 {
								ng := &cb.named_groups[k]
								if namelen == u32(ng.length) && strncmp(pat, name, pat, ng.name, int(namelen)) == 0 {
									if ng.number == cb.bracount do break
									if options & PCRE2_DUPNAMES == 0 {
										errorcode = ERR43
										break failed
									}
									ng.isdup = 1
									isdupname = true // Mark as a duplicate
									cb.dupnames = true
								} else if ng.number == cb.bracount {
									errorcode = ERR65
									break failed
								}
							}
							if k < int(cb.names_found) do break paren // Ignore duplicate with same number

							append(&cb.named_groups, Named_Group{name = name, length = u16(namelen), number = cb.bracount, isdup = u16(isdupname)})
							cb.names_found += 1
						}
					}

				// ---- Branch terminators ----
				case CHAR_VERTICAL_LINE:
					if top_nest >= 0 && cb.nests[top_nest].nest_depth == nest_depth && cb.nests[top_nest].flags & NSF_RESET != 0 {
						tn := &cb.nests[top_nest]
						if cb.bracount > u32(tn.max_group) do tn.max_group = u16(cb.bracount)
						cb.bracount = u32(tn.reset_group)
					}
					push(META_ALT, P, &parsed_pattern)

				case CHAR_RIGHT_PARENTHESIS:
					okquantifier = true
					if top_nest >= 0 && cb.nests[top_nest].nest_depth == nest_depth {
						tn := &cb.nests[top_nest]
						options = (options & ~u32(PARSE_TRACKED_OPTIONS)) | tn.options
						xoptions = (xoptions & ~u32(PARSE_TRACKED_EXTRA_OPTIONS)) | tn.xoptions
						if tn.flags & NSF_RESET != 0 && u32(tn.max_group) > cb.bracount do cb.bracount = u32(tn.max_group)
						if tn.flags & NSF_CONDASSERT != 0 do okquantifier = false
						if tn.flags & NSF_ATOMICSR != 0 do push(META_KET, P, &parsed_pattern)
						if top_nest == 0 do top_nest = -1
						else do top_nest -= 1
					}
					if nest_depth == 0 { // Unmatched closing parenthesis
						errorcode = ERR22
						fail_back = true
						break failed
					}
					nest_depth -= 1
					push(META_KET, P, &parsed_pattern)
				}
			}

			// missing ) at the end of a verb name
			if inverbname && ptr >= ptrend {
				errorcode = ERR60
				break failed
			}
		}

		// PARSED_END: the callout for the final item
		parsed_pattern = manage_callouts(ptr, &previous_callout, auto_callout, parsed_pattern, cb)

		if xoptions & PCRE2_EXTRA_MATCH_LINE != 0 {
			push(META_KET, P, &parsed_pattern)
			push(META_DOLLAR, P, &parsed_pattern)
		} else if xoptions & PCRE2_EXTRA_MATCH_WORD != 0 {
			push(META_KET, P, &parsed_pattern)
			push(META_ESCAPE + ESC_b, P, &parsed_pattern)
		}

		if parsed_pattern >= parsed_pattern_end {
			errorcode = ERR63
			break failed
		}
		P[parsed_pattern] = META_END
		if nest_depth == 0 do return 0
		errorcode = ERR14 // UNCLOSED_PARENTHESIS
	}

	if fail_back do ptr -= 1
	cb.erroroffset = uint(ptr)
	return errorcode
}

// IS_NEWLINE with NLBLOCK = cb and PSEND = cb.end_pattern
is_newline_cb :: proc(cb: ^Compile_Block, p: int, utf: bool) -> bool {
	s := cb.pattern
	if cb.nltype != NLTYPE_FIXED {
		return p < cb.end_pattern && is_newline(s, p, cb.nltype, cb.end_pattern, &cb.nllen, utf)
	}
	return p <= cb.end_pattern - int(cb.nllen) && s[p] == cb.nl[0] && (cb.nllen == 1 || s[p + 1] == cb.nl[1])
}

// pcre2_string_utils.c's strncmp over two code unit strings
strncmp :: proc "contextless" (a: []u8, ai: int, b: []u8, bi: int, n: int) -> int {
	for k in 0 ..< n {
		c1 := u32(a[ai + k])
		c2 := u32(b[bi + k])
		if c1 != c2 do return c1 > c2 ? 1 : -1
	}
	return 0
}
