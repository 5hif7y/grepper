// pcre2_compile.c (PCRE2 10.43), part 4: compile_branch, which compiles one branch of the
// parsed pattern into cb.buf, in both passes (lengthptr non-nil in the lengths pass).
// The C's branch_chain is threaded through but never read in 10.43, so it is left out.
// BSD-3-Clause, src/pcre2/LICENCE.
package pcre2

Open_Capitem :: struct {
	next:         ^Open_Capitem,
	number:       u16, // Capture number
	assert_depth: u16, // Assertion depth when opened
}

// ckd_smul without HAVE_BUILTIN_MUL_OVERFLOW on a 64-bit target: an int64 product, which
// never exceeds PCRE2_SIZE_MAX, so it never reports overflow
ckd_smul :: #force_inline proc "contextless" (r: ^uint, a, b: int) -> bool {
	r^ = uint(i64(a) * i64(b))
	return false
}

// The labels compile_branch reaches by goto
@(private)
Branch_Target :: enum {
	Dispatch,
	Normal_Char,
	Normal_Char_Set,
	Class_Caseless_Char,
	Group_Process_Note_Empty,
	Group_Process,
	Handle_Single_Reference,
	Handle_Numerical_Recursion,
	Verb_Arg,
	Repeat,
}

// compile_branch: returns 0 on error (errorcodeptr set), +1 when the branch must match at
// least one character, -1 when it may match an empty string
compile_branch :: proc(optionsptr, xoptionsptr: ^u32, codeptr: ^int, pptrptr: ^int, errorcodeptr: ^int,
	firstcuptr, firstcuflagsptr, reqcuptr, reqcuflagsptr: ^u32, open_caps: ^Open_Capitem,
	cb: ^Compile_Block, lengthptr: ^uint) -> int {
	B := cb.buf
	P := cb.parsed_pattern
	bravalue: u32 = 0
	okreturn := -1
	group_return := 0
	repeat_min, repeat_max: u32
	greedy_default, greedy_non_default: u32
	repeat_type, op_type: u32
	options := optionsptr^
	xoptions := xoptionsptr^
	firstcu, reqcu: u32
	zeroreqcu, zerofirstcu: u32
	escape: u32
	pptr := pptrptr^
	meta, meta_arg: u32
	firstcuflags, reqcuflags: u32
	zeroreqcuflags, zerofirstcuflags: u32
	req_caseopt, reqvary, tempreqvary: u32
	offset: uint = 0
	length_prevgroup: uint = 0
	code := codeptr^
	last_code := code
	orig_code := code
	tempcode: int
	previous := -1
	op_previous: u32
	groupsetfirstcu := false
	had_accept := false
	matched_char := false
	previous_matched_char := false
	reset_caseful := false
	cbits := cb.cbits
	classbits: [32]u8

	utf := options & PCRE2_UTF != 0
	ucp := options & PCRE2_UCP != 0

	class_uchardata: int
	xclass: bool
	class_uchardata_base: int

	greedy_default = options & PCRE2_UNGREEDY != 0 ? 1 : 0
	greedy_non_default = greedy_default ~ 1

	firstcu = 0
	reqcu = 0
	zerofirstcu = 0
	zeroreqcu = 0
	firstcuflags = REQ_UNSET
	reqcuflags = REQ_UNSET
	zerofirstcuflags = REQ_UNSET
	zeroreqcuflags = REQ_UNSET

	req_caseopt = options & PCRE2_CASELESS != 0 ? REQ_CASELESS : 0

	emit :: #force_inline proc(B: []u8, code: ^int, v: u32) {
		B[code^] = u8(v)
		code^ += 1
	}

	for ;; pptr += 1 {
		xclass_has_prop: bool
		negate_class: bool
		should_flip_negation: bool
		match_all_or_no_wide_chars: bool
		possessive_quantifier: bool
		note_group_empty: bool
		class_has_8bitchar: int
		mclength: u32
		skipunits: u32
		subreqcu, subfirstcu: u32
		groupnumber: u32
		verbarglen, verbculen: u32
		subreqcuflags, subfirstcuflags: u32
		mcbuffer: [8]u8

		meta = META_CODE(P[pptr])
		meta_arg = META_DATA(P[pptr])

		// in the pre-compile phase, accumulate the length of the previous item
		if lengthptr != nil {
			if code > cb.workspace_size - WORK_SIZE_SAFETY_MARGIN {
				errorcodeptr^ = code >= cb.workspace_size ? ERR52 : ERR86
				return 0
			}
			if code < last_code do code = last_code
			if meta < META_ASTERISK || meta > META_MINMAX_QUERY {
				if uint(OFLOW_MAX) - lengthptr^ < uint(code - orig_code) {
					errorcodeptr^ = ERR20 // Integer overflow
					return 0
				}
				lengthptr^ += uint(code - orig_code)
				if lengthptr^ > MAX_PATTERN_SIZE {
					errorcodeptr^ = ERR20 // Pattern is too large
					return 0
				}
				code = orig_code
			}
			last_code = code
		}

		if meta < META_ASTERISK || meta > META_MINMAX_QUERY {
			previous = code
			if matched_char && !had_accept do okreturn = 1
		}

		previous_matched_char = matched_char
		matched_char = false
		note_group_empty = false
		skipunits = 0

		target := Branch_Target.Dispatch
		step: for {
			switch target {
			case .Dispatch:
				switch meta {
				// ---- The branch terminates at pattern end or | or ) ----
				case META_END, META_ALT, META_KET:
					firstcuptr^ = firstcu
					firstcuflagsptr^ = firstcuflags
					reqcuptr^ = reqcu
					reqcuflagsptr^ = reqcuflags
					codeptr^ = code
					pptrptr^ = pptr
					return okreturn

				// ---- Single-character metacharacters ----
				case META_CIRCUMFLEX:
					if options & PCRE2_MULTILINE != 0 {
						if firstcuflags == REQ_UNSET {
							firstcuflags = REQ_NONE
							zerofirstcuflags = REQ_NONE
						}
						emit(B, &code, OP_CIRCM)
					} else {
						emit(B, &code, OP_CIRC)
					}

				case META_DOLLAR:
					emit(B, &code, options & PCRE2_MULTILINE != 0 ? OP_DOLLM : OP_DOLL)

				case META_DOT:
					matched_char = true
					if firstcuflags == REQ_UNSET do firstcuflags = REQ_NONE
					zerofirstcu = firstcu
					zerofirstcuflags = firstcuflags
					zeroreqcu = reqcu
					zeroreqcuflags = reqcuflags
					emit(B, &code, options & PCRE2_DOTALL != 0 ? OP_ALLANY : OP_ANY)

				// ---- Empty character classes ----
				case META_CLASS_EMPTY, META_CLASS_EMPTY_NOT:
					matched_char = true
					emit(B, &code, meta == META_CLASS_EMPTY_NOT ? OP_ALLANY : OP_FAIL)
					if firstcuflags == REQ_UNSET do firstcuflags = REQ_NONE
					zerofirstcu = firstcu
					zerofirstcuflags = firstcuflags

				// ---- Non-empty character class ----
				case META_CLASS_NOT, META_CLASS:
					matched_char = true
					negate_class = meta == META_CLASS_NOT

					// a single character in a class
					if P[pptr + 1] < META_END && P[pptr + 2] == META_CLASS_END {
						d: u32
						c := P[pptr + 1]
						pptr += 2
						if meta == META_CLASS {
							meta = c
							target = .Normal_Char_Set
							continue step
						}
						zeroreqcu = reqcu
						zeroreqcuflags = reqcuflags
						if firstcuflags == REQ_UNSET do firstcuflags = REQ_NONE
						zerofirstcu = firstcu
						zerofirstcuflags = firstcuflags

						if (utf || ucp) && options & PCRE2_CASELESS != 0 {
							d = ucd_caseset(c)
							if d != 0 && (xoptions & PCRE2_EXTRA_CASELESS_RESTRICT == 0 || ucd_caseless_sets[d] > 127) {
								emit(B, &code, OP_NOTPROP)
								emit(B, &code, PT_CLIST)
								emit(B, &code, d)
								break step
							}
						}
						emit(B, &code, options & PCRE2_CASELESS != 0 ? OP_NOTI : OP_NOT)
						code += PUTCHAR(c, B, code, utf)
						break step
					}

					// two characters that are case partners
					if meta == META_CLASS && P[pptr + 1] < META_END && P[pptr + 2] < META_END && P[pptr + 3] == META_CLASS_END {
						c := P[pptr + 1]
						if ucd_caseset(c) == 0 || (xoptions & PCRE2_EXTRA_CASELESS_RESTRICT != 0 && c < 128 && P[pptr + 2] < 128) {
							d: u32
							if (utf || ucp) && c > 127 do d = ucd_othercase(c)
							else do d = u32(cb.fcc[c])
							if c != d && P[pptr + 2] == d {
								pptr += 3
								meta = c
								if options & PCRE2_CASELESS == 0 {
									reset_caseful = true
									options |= PCRE2_CASELESS
									req_caseopt = REQ_CASELESS
								}
								target = .Class_Caseless_Char
								continue step
							}
						}
					}

					should_flip_negation = false
					match_all_or_no_wide_chars = false

					xclass = false
					class_uchardata = code + LINK_SIZE + 2 // For XCLASS items
					class_uchardata_base = class_uchardata
					class_has_8bitchar = 0
					xclass_has_prop = false

					classbits = {}

					for {
						pptr += 1
						meta = P[pptr]
						if meta == META_CLASS_END do break

						continue_class: {
							if meta == META_POSIX || meta == META_POSIX_NEG {
								local_negate := meta == META_POSIX_NEG
								pptr += 1
								posix_class := int(P[pptr])
								pbits: [32]u8

								should_flip_negation = local_negate

								if options & PCRE2_CASELESS != 0 && posix_class <= 2 do posix_class = 0

								if options & PCRE2_UCP != 0 && xoptions & PCRE2_EXTRA_ASCII_POSIX == 0 {
									switch posix_class {
									case PC_GRAPH, PC_PRINT, PC_PUNCT:
										emit(B, &class_uchardata, local_negate ? XCL_NOTPROP : XCL_PROP)
										emit(B, &class_uchardata, posix_class == PC_GRAPH ? PT_PXGRAPH : posix_class == PC_PRINT ? PT_PXPRINT : PT_PXPUNCT)
										emit(B, &class_uchardata, 0)
										xclass_has_prop = true
										break continue_class
									case:
										if utf do match_all_or_no_wide_chars |= local_negate
									}
								}

								posix_class *= 3
								copy(pbits[:], cbits[posix_class_maps[posix_class]:][:32])
								taboffset := int(posix_class_maps[posix_class + 1])
								tabopt := int(posix_class_maps[posix_class + 2])
								if taboffset >= 0 {
									if tabopt >= 0 {
										for i in 0 ..< 32 do pbits[i] |= cbits[i + taboffset]
									} else {
										for i in 0 ..< 32 do pbits[i] &= ~cbits[i + taboffset]
									}
								}
								if tabopt < 0 do tabopt = -tabopt
								if tabopt == 1 {
									pbits[1] &= ~u8(0x3c)
								} else if tabopt == 2 {
									pbits[11] &= 0x7f
								}
								if local_negate {
									for i in 0 ..< 32 do classbits[i] |= ~pbits[i]
								} else {
									for i in 0 ..< 32 do classbits[i] |= pbits[i]
								}
								class_has_8bitchar = 1
								break continue_class
							}

							class_literal := false
							if meta == META_BIGVALUE {
								pptr += 1
								meta = P[pptr]
								class_literal = true
							}

							if !class_literal && meta >= META_END {
								if META_CODE(meta) != META_ESCAPE {
									errorcodeptr^ = ERR89 // Internal error - unrecognized
									return 0
								}
								escape = META_DATA(meta)
								class_has_8bitchar += 1

								switch escape {
								case ESC_d:
									for i in 0 ..< 32 do classbits[i] |= cbits[i + cbit_digit]
								case ESC_D:
									should_flip_negation = true
									for i in 0 ..< 32 do classbits[i] |= ~cbits[i + cbit_digit]
								case ESC_w:
									for i in 0 ..< 32 do classbits[i] |= cbits[i + cbit_word]
								case ESC_W:
									should_flip_negation = true
									for i in 0 ..< 32 do classbits[i] |= ~cbits[i + cbit_word]
								case ESC_s:
									for i in 0 ..< 32 do classbits[i] |= cbits[i + cbit_space]
								case ESC_S:
									should_flip_negation = true
									for i in 0 ..< 32 do classbits[i] |= ~cbits[i + cbit_space]
								case ESC_h:
									add_list_to_class(classbits[:], &class_uchardata, options & ~u32(PCRE2_CASELESS), xoptions, cb, hspace_list[:], NOTACHAR)
								case ESC_H:
									add_not_list_to_class(classbits[:], &class_uchardata, options & ~u32(PCRE2_CASELESS), xoptions, cb, hspace_list[:])
								case ESC_v:
									add_list_to_class(classbits[:], &class_uchardata, options & ~u32(PCRE2_CASELESS), xoptions, cb, vspace_list[:], NOTACHAR)
								case ESC_V:
									add_not_list_to_class(classbits[:], &class_uchardata, options & ~u32(PCRE2_CASELESS), xoptions, cb, vspace_list[:])
								case ESC_p, ESC_P:
									pptr += 1
									ptype := P[pptr] >> 16
									pdata := P[pptr] & 0xffff
									emit(B, &class_uchardata, escape == ESC_p ? XCL_PROP : XCL_NOTPROP)
									emit(B, &class_uchardata, ptype)
									emit(B, &class_uchardata, pdata)
									xclass_has_prop = true
									class_has_8bitchar -= 1 // Undo!
								}
								break continue_class
							}

							// CLASS_LITERAL: a literal character, maybe the start of a range
							c := meta
							d := meta
							if c == CHAR_CR || c == CHAR_NL do cb.external_flags |= PCRE2_HASCRORLF

							if P[pptr + 1] == META_RANGE_LITERAL || P[pptr + 1] == META_RANGE_ESCAPED {
								pptr += 2
								d = P[pptr]
								if d == META_BIGVALUE {
									pptr += 1
									d = P[pptr]
								}
								if d == CHAR_CR || d == CHAR_NL do cb.external_flags |= PCRE2_HASCRORLF
								class_has_8bitchar += int(add_to_class(classbits[:], &class_uchardata, options, xoptions, cb, c, d))
								break continue_class
							}
							class_has_8bitchar += int(add_to_class(classbits[:], &class_uchardata, options, xoptions, cb, meta, meta))
						}

						// CONTINUE_CLASS
						if class_uchardata > class_uchardata_base {
							xclass = true
							if lengthptr != nil {
								lengthptr^ += uint(class_uchardata - class_uchardata_base)
								class_uchardata = class_uchardata_base
							}
						}
					}

					if firstcuflags == REQ_UNSET do firstcuflags = REQ_NONE
					zerofirstcu = firstcu
					zerofirstcuflags = firstcuflags
					zeroreqcu = reqcu
					zeroreqcuflags = reqcuflags

					if xclass && (options & PCRE2_UCP != 0 || xclass_has_prop || !should_flip_negation) {
						if match_all_or_no_wide_chars || (utf && should_flip_negation && !negate_class && options & PCRE2_UCP == 0) {
							emit(B, &class_uchardata, XCL_RANGE)
							if utf {
								class_uchardata += ord2utf(0x100, B, class_uchardata)
								class_uchardata += ord2utf(MAX_UTF_CODE_POINT, B, class_uchardata)
							}
						}
						emit(B, &class_uchardata, XCL_END)
						emit(B, &code, OP_XCLASS)
						code += LINK_SIZE
						B[code] = negate_class ? XCL_NOT : 0
						if xclass_has_prop do B[code] |= XCL_HASPROP

						if class_has_8bitchar > 0 {
							B[code] |= XCL_MAP
							code += 1
							copy(B[code + 32:], B[code:class_uchardata])
							if negate_class && !xclass_has_prop {
								for i in 0 ..< 32 do classbits[i] = 255 ~ classbits[i]
							}
							copy(B[code:], classbits[:])
							code = class_uchardata + 32
						} else {
							code = class_uchardata
						}
						PUT(B, previous + 1, u32(code - previous))
						break step
					}

					emit(B, &code, negate_class == should_flip_negation ? OP_CLASS : OP_NCLASS)
					if lengthptr == nil {
						if negate_class {
							for i in 0 ..< 32 do classbits[i] = 255 ~ classbits[i]
						}
						copy(B[code:], classbits[:])
					}
					code += 32

				// ---- (*VERB)s ----
				case META_ACCEPT:
					cb.had_accept = true
					had_accept = true
					for oc := open_caps; oc != nil && oc.assert_depth >= cb.assert_depth; oc = oc.next {
						if lengthptr != nil {
							lengthptr^ += 1 + IMM2_SIZE
						} else {
							emit(B, &code, OP_CLOSE)
							PUT2INC(B, &code, 0, u32(oc.number))
						}
					}
					emit(B, &code, cb.assert_depth > 0 ? OP_ASSERT_ACCEPT : OP_ACCEPT)
					if firstcuflags == REQ_UNSET do firstcuflags = REQ_NONE

				case META_PRUNE, META_SKIP, META_COMMIT, META_FAIL:
					if meta == META_PRUNE || meta == META_SKIP do cb.had_pruneorskip = true
					emit(B, &code, verbops[(meta - META_MARK) >> 16])

				case META_THEN:
					cb.external_flags |= PCRE2_HASTHEN
					emit(B, &code, OP_THEN)

				case META_THEN_ARG:
					cb.external_flags |= PCRE2_HASTHEN
					target = .Verb_Arg
					continue step

				case META_PRUNE_ARG, META_SKIP_ARG, META_MARK, META_COMMIT_ARG:
					if meta == META_PRUNE_ARG || meta == META_SKIP_ARG do cb.had_pruneorskip = true
					target = .Verb_Arg
					continue step

				// ---- Options change ----
				case META_OPTIONS:
					pptr += 1
					options = P[pptr]
					optionsptr^ = options
					pptr += 1
					xoptions = P[pptr]
					xoptionsptr^ = xoptions
					greedy_default = options & PCRE2_UNGREEDY != 0 ? 1 : 0
					greedy_non_default = greedy_default ~ 1
					req_caseopt = options & PCRE2_CASELESS != 0 ? REQ_CASELESS : 0

				// ---- Conditional subpatterns ----
				case META_COND_RNUMBER, META_COND_NAME, META_COND_RNAME:
					bravalue = OP_COND
					{
						count, index: int
						i: u32
						pptr += 1
						length := P[pptr]
						offset = GETPLUSOFFSET(P, &pptr)
						name := int(offset)
						pat := cb.pattern

						found := false
						for i = 0; i < u32(cb.names_found); i += 1 {
							ng := &cb.named_groups[i]
							if length == u32(ng.length) && strncmp(pat, name, pat, ng.name, int(length)) == 0 {
								if ng.isdup == 0 {
									B[code + 1 + LINK_SIZE] = meta == META_COND_RNAME ? OP_RREF : OP_CREF
									PUT2(B, code + 2 + LINK_SIZE, ng.number)
									if ng.number > cb.top_backref do cb.top_backref = ng.number
									skipunits = 1 + IMM2_SIZE
									target = .Group_Process_Note_Empty
									continue step
								}
								found = true
								break // Found a duplicated name
							}
						}

						if !found {
							groupnumber = 0
							if meta == META_COND_RNUMBER {
								for i = 1; i < length; i += 1 {
									groupnumber = groupnumber * 10 + u32(pat[name + int(i)]) - CHAR_0
									if groupnumber > MAX_GROUP_NUMBER {
										errorcodeptr^ = ERR61
										cb.erroroffset = offset + uint(i)
										return 0
									}
								}
							}
							if meta != META_COND_RNUMBER || groupnumber > cb.bracount {
								errorcodeptr^ = ERR15
								cb.erroroffset = offset
								return 0
							}
							if groupnumber == 0 do groupnumber = RREF_ANY
							B[code + 1 + LINK_SIZE] = OP_RREF
							PUT2(B, code + 2 + LINK_SIZE, groupnumber)
							skipunits = 1 + IMM2_SIZE
							target = .Group_Process_Note_Empty
							continue step
						}

						B[code + 1 + LINK_SIZE] = meta == META_COND_RNAME ? OP_RREF : OP_CREF
						count = 0
						index = 0
						if lengthptr == nil && !find_dupname_details(name, length, &index, &count, errorcodeptr, cb) do return 0
						B[code + 1 + LINK_SIZE] += 1
						skipunits = 1 + 2 * IMM2_SIZE
						PUT2(B, code + 2 + LINK_SIZE, u32(index))
						PUT2(B, code + 2 + LINK_SIZE + IMM2_SIZE, u32(count))
					}
					target = .Group_Process_Note_Empty
					continue step

				case META_COND_DEFINE:
					bravalue = OP_COND
					offset = GETPLUSOFFSET(P, &pptr)
					B[code + 1 + LINK_SIZE] = OP_DEFINE
					skipunits = 1
					target = .Group_Process
					continue step

				case META_COND_NUMBER:
					bravalue = OP_COND
					offset = GETPLUSOFFSET(P, &pptr)
					pptr += 1
					groupnumber = P[pptr]
					if groupnumber > cb.bracount {
						errorcodeptr^ = ERR15
						cb.erroroffset = offset
						return 0
					}
					if groupnumber > cb.top_backref do cb.top_backref = groupnumber
					offset -= 2 // Point at initial ( for too many branches error
					B[code + 1 + LINK_SIZE] = OP_CREF
					skipunits = 1 + IMM2_SIZE
					PUT2(B, code + 2 + LINK_SIZE, groupnumber)
					target = .Group_Process_Note_Empty
					continue step

				case META_COND_VERSION:
					bravalue = OP_COND
					if P[pptr + 1] > 0 {
						B[code + 1 + LINK_SIZE] = (PCRE2_MAJOR > P[pptr + 2] || (PCRE2_MAJOR == P[pptr + 2] && PCRE2_MINOR >= P[pptr + 3])) ? OP_TRUE : OP_FALSE
					} else {
						B[code + 1 + LINK_SIZE] = (PCRE2_MAJOR == P[pptr + 2] && PCRE2_MINOR == P[pptr + 3]) ? OP_TRUE : OP_FALSE
					}
					skipunits = 1
					pptr += 3
					target = .Group_Process_Note_Empty
					continue step

				case META_COND_ASSERT:
					bravalue = OP_COND
					target = .Group_Process_Note_Empty
					continue step

				// ---- Nested bracketed groups ----
				case META_LOOKAHEAD:
					bravalue = OP_ASSERT
					cb.assert_depth += 1
					target = .Group_Process
					continue step

				case META_LOOKAHEAD_NA:
					bravalue = OP_ASSERT_NA
					cb.assert_depth += 1
					target = .Group_Process
					continue step

				case META_LOOKAHEADNOT:
					if P[pptr + 1] == META_KET && (P[pptr + 2] < META_ASTERISK || P[pptr + 2] > META_MINMAX_QUERY) {
						emit(B, &code, OP_FAIL)
						pptr += 1
					} else {
						bravalue = OP_ASSERT_NOT
						cb.assert_depth += 1
						target = .Group_Process
						continue step
					}

				case META_LOOKBEHIND:
					bravalue = OP_ASSERTBACK
					cb.assert_depth += 1
					target = .Group_Process
					continue step

				case META_LOOKBEHINDNOT:
					bravalue = OP_ASSERTBACK_NOT
					cb.assert_depth += 1
					target = .Group_Process
					continue step

				case META_LOOKBEHIND_NA:
					bravalue = OP_ASSERTBACK_NA
					cb.assert_depth += 1
					target = .Group_Process
					continue step

				case META_ATOMIC:
					bravalue = OP_ONCE
					target = .Group_Process_Note_Empty
					continue step

				case META_SCRIPT_RUN:
					bravalue = OP_SCRIPT_RUN
					target = .Group_Process_Note_Empty
					continue step

				case META_NOCAPTURE:
					bravalue = OP_BRA
					target = .Group_Process_Note_Empty
					continue step

				// ---- Named backreferences and recursions ----
				case META_BACKREF_BYNAME, META_RECURSE_BYNAME:
					{
						count, index: int
						is_dupname := false
						pptr += 1
						length := P[pptr]
						offset = GETPLUSOFFSET(P, &pptr)
						name := int(offset)
						pat := cb.pattern

						groupnumber = 0
						for i in 0 ..< int(cb.names_found) {
							ng := &cb.named_groups[i]
							if length == u32(ng.length) && strncmp(pat, name, pat, ng.name, int(length)) == 0 {
								is_dupname = ng.isdup != 0
								groupnumber = ng.number
								if meta == META_RECURSE_BYNAME {
									meta_arg = groupnumber
									target = .Handle_Numerical_Recursion
									continue step
								}
								cb.backref_map |= groupnumber < 32 ? (1 << groupnumber) : 1
								if groupnumber > cb.top_backref do cb.top_backref = groupnumber
							}
						}

						if groupnumber == 0 {
							errorcodeptr^ = ERR15
							cb.erroroffset = offset
							return 0
						}

						if !is_dupname {
							meta_arg = groupnumber
							target = .Handle_Single_Reference
							continue step
						}

						count = 0
						index = 0
						if lengthptr == nil && !find_dupname_details(name, length, &index, &count, errorcodeptr, cb) do return 0
						if firstcuflags == REQ_UNSET do firstcuflags = REQ_NONE
						emit(B, &code, options & PCRE2_CASELESS != 0 ? OP_DNREFI : OP_DNREF)
						PUT2INC(B, &code, 0, u32(index))
						PUT2INC(B, &code, 0, u32(count))
					}

				// ---- Callouts ----
				case META_CALLOUT_NUMBER:
					B[code] = OP_CALLOUT
					PUT(B, code + 1, P[pptr + 1]) // Offset to next pattern item
					PUT(B, code + 1 + LINK_SIZE, P[pptr + 2]) // Length of next pattern item
					B[code + 1 + 2 * LINK_SIZE] = u8(P[pptr + 3])
					pptr += 3
					code += int(OP_lengths[OP_CALLOUT])

				case META_CALLOUT_STRING:
					if lengthptr != nil {
						lengthptr^ += uint(P[pptr + 3]) + (1 + 4 * LINK_SIZE)
						pptr += 3
						pptr += SIZEOFFSET // SKIPOFFSET
					} else {
						pat := cb.pattern
						length := P[pptr + 3]
						callout_string := code + (1 + 4 * LINK_SIZE)

						B[code] = OP_CALLOUT_STR
						PUT(B, code + 1, P[pptr + 1])
						PUT(B, code + 1 + LINK_SIZE, P[pptr + 2])

						pptr += 3
						offset = GETPLUSOFFSET(P, &pptr) // Offset to string in pattern
						pp := int(offset)
						delimiter := u32(pat[pp])
						B[callout_string] = pat[pp]
						callout_string += 1
						pp += 1
						if delimiter == CHAR_LEFT_CURLY_BRACKET do delimiter = CHAR_RIGHT_CURLY_BRACKET
						PUT(B, code + 1 + 3 * LINK_SIZE, u32(offset + 1)) // One after delimiter

						for {
							length -= 1
							if length <= 1 do break
							if u32(pat[pp]) == delimiter && u32(pat[pp + 1]) == delimiter {
								B[callout_string] = u8(delimiter)
								callout_string += 1
								pp += 2
								length -= 1
							} else {
								B[callout_string] = pat[pp]
								callout_string += 1
								pp += 1
							}
						}
						B[callout_string] = CHAR_NUL
						callout_string += 1

						PUT(B, code + 1 + 2 * LINK_SIZE, u32(callout_string - code))
						code = callout_string
					}

				// ---- Repetition ----
				case META_MINMAX_PLUS, META_MINMAX_QUERY, META_MINMAX:
					pptr += 1
					repeat_min = P[pptr]
					pptr += 1
					repeat_max = P[pptr]
					target = .Repeat
					continue step

				case META_ASTERISK, META_ASTERISK_PLUS, META_ASTERISK_QUERY:
					repeat_min = 0
					repeat_max = REPEAT_UNLIMITED
					target = .Repeat
					continue step

				case META_PLUS, META_PLUS_PLUS, META_PLUS_QUERY:
					repeat_min = 1
					repeat_max = REPEAT_UNLIMITED
					target = .Repeat
					continue step

				case META_QUERY, META_QUERY_PLUS, META_QUERY_QUERY:
					repeat_min = 0
					repeat_max = 1
					target = .Repeat
					continue step

				// ---- A 32-bit data character above META_END ----
				case META_BIGVALUE:
					pptr += 1
					target = .Normal_Char
					continue step

				// ---- Back reference by number ----
				case META_BACKREF:
					if meta_arg < 10 do offset = cb.small_ref_offset[meta_arg]
					else do offset = GETPLUSOFFSET(P, &pptr)
					if meta_arg > cb.bracount {
						cb.erroroffset = offset
						errorcodeptr^ = ERR15 // Non-existent subpattern
						return 0
					}
					target = .Handle_Single_Reference
					continue step

				// ---- Recursion by number ----
				case META_RECURSE:
					offset = GETPLUSOFFSET(P, &pptr)
					if meta_arg > cb.bracount {
						cb.erroroffset = offset
						errorcodeptr^ = ERR15 // Non-existent subpattern
						return 0
					}
					target = .Handle_Numerical_Recursion
					continue step

				// ---- Capturing parentheses ----
				case META_CAPTURE:
					bravalue = OP_CBRA
					skipunits = IMM2_SIZE
					PUT2(B, code + 1 + LINK_SIZE, meta_arg)
					cb.lastcapture = meta_arg
					target = .Group_Process_Note_Empty
					continue step

				// ---- Escape sequence items ----
				case META_ESCAPE:
					if meta_arg > ESC_b && meta_arg < ESC_Z {
						matched_char = true
						if firstcuflags == REQ_UNSET do firstcuflags = REQ_NONE
					}
					zerofirstcu = firstcu
					zerofirstcuflags = firstcuflags
					zeroreqcu = reqcu
					zeroreqcuflags = reqcuflags

					if meta_arg == ESC_P || meta_arg == ESC_p {
						pptr += 1
						ptype := P[pptr] >> 16
						pdata := P[pptr] & 0xffff
						if meta_arg == ESC_p && ptype == PT_ANY {
							emit(B, &code, OP_ALLANY)
						} else {
							emit(B, &code, meta_arg == ESC_p ? OP_PROP : OP_NOTPROP)
							emit(B, &code, ptype)
							emit(B, &code, pdata)
						}
						break step
					}

					if cb.assert_depth > 0 && meta_arg == ESC_K && xoptions & PCRE2_EXTRA_ALLOW_LOOKAROUND_BSK == 0 {
						errorcodeptr^ = ERR99
						return 0
					}

					switch meta_arg {
					case ESC_C:
						cb.external_flags |= PCRE2_HASBKC
						if !utf do meta_arg = OP_ALLANY
					case ESC_B, ESC_b:
						if options & PCRE2_UCP != 0 && xoptions & PCRE2_EXTRA_ASCII_BSW == 0 {
							meta_arg = meta_arg == ESC_B ? OP_NOT_UCP_WORD_BOUNDARY : OP_UCP_WORD_BOUNDARY
						}
						if cb.max_lookbehind == 0 do cb.max_lookbehind = 1
					case ESC_A:
						if cb.max_lookbehind == 0 do cb.max_lookbehind = 1
					}
					emit(B, &code, meta_arg)

				// ---- A literal, or an unrecognized meta value ----
				case:
					if meta >= META_END {
						errorcodeptr^ = ERR89 // Internal error - unrecognized
						return 0
					}
					target = .Normal_Char
					continue step
				}
				break step

			case .Normal_Char:
				meta = P[pptr] // Get the full 32 bits
				fallthrough

			case .Normal_Char_Set:
				matched_char = true
				if (utf || ucp) && options & PCRE2_CASELESS != 0 {
					caseset := ucd_caseset(meta)
					if caseset != 0 && (xoptions & PCRE2_EXTRA_CASELESS_RESTRICT == 0 || ucd_caseless_sets[caseset] > 127) {
						emit(B, &code, OP_PROP)
						emit(B, &code, PT_CLIST)
						emit(B, &code, caseset)
						if firstcuflags == REQ_UNSET {
							firstcuflags = REQ_NONE
							zerofirstcuflags = REQ_NONE
						}
						break step
					}
				}
				fallthrough

			case .Class_Caseless_Char:
				if utf {
					mclength = u32(ord2utf(meta, mcbuffer[:], 0))
				} else {
					mclength = 1
					mcbuffer[0] = u8(meta)
				}
				emit(B, &code, options & PCRE2_CASELESS != 0 ? OP_CHARI : OP_CHAR)
				copy(B[code:], mcbuffer[:mclength])
				code += int(mclength)

				if mcbuffer[0] == CHAR_CR || mcbuffer[0] == CHAR_NL do cb.external_flags |= PCRE2_HASCRORLF

				if firstcuflags == REQ_UNSET {
					zerofirstcuflags = REQ_NONE
					zeroreqcu = reqcu
					zeroreqcuflags = reqcuflags
					if mclength == 1 || req_caseopt == 0 {
						firstcu = u32(mcbuffer[0])
						firstcuflags = req_caseopt
						if mclength != 1 {
							reqcu = u32(B[code - 1])
							reqcuflags = cb.req_varyopt
						}
					} else {
						firstcuflags = REQ_NONE
						reqcuflags = REQ_NONE
					}
				} else {
					zerofirstcu = firstcu
					zerofirstcuflags = firstcuflags
					zeroreqcu = reqcu
					zeroreqcuflags = reqcuflags
					if mclength == 1 || req_caseopt == 0 {
						reqcu = u32(B[code - 1])
						reqcuflags = req_caseopt | cb.req_varyopt
					}
				}

				if reset_caseful {
					options &~= PCRE2_CASELESS
					req_caseopt = 0
					reset_caseful = false
				}
				break step

			case .Verb_Arg:
				emit(B, &code, verbops[(meta - META_MARK) >> 16])
				pptr += 1
				verbarglen = P[pptr] // The length is in characters
				verbculen = 0
				tempcode = code
				code += 1
				for _ in 0 ..< int(verbarglen) {
					pptr += 1
					meta = P[pptr]
					if utf {
						mclength = u32(ord2utf(meta, mcbuffer[:], 0))
					} else {
						mclength = 1
						mcbuffer[0] = u8(meta)
					}
					if lengthptr != nil {
						lengthptr^ += uint(mclength)
					} else {
						copy(B[code:], mcbuffer[:mclength])
						code += int(mclength)
						verbculen += mclength
					}
				}
				B[tempcode] = u8(verbculen) // Fill in the code unit length
				emit(B, &code, 0) // Terminating zero
				break step

			case .Group_Process_Note_Empty:
				note_group_empty = true
				fallthrough

			case .Group_Process:
				cb.parens_depth += 1
				B[code] = u8(bravalue)
				pptr += 1
				tempcode = code
				tempreqvary = cb.req_varyopt // Save value before group
				length_prevgroup = 0

				group_return = compile_regex(options, xoptions, &tempcode, &pptr, errorcodeptr, skipunits,
					&subfirstcu, &subfirstcuflags, &subreqcu, &subreqcuflags, open_caps, cb,
					lengthptr == nil ? nil : &length_prevgroup)
				if group_return == 0 do return 0 // Error

				cb.parens_depth -= 1

				if note_group_empty && bravalue != OP_COND && group_return > 0 do matched_char = true

				if bravalue >= OP_ASSERT && bravalue <= OP_ASSERTBACK_NA do cb.assert_depth -= 1

				// a conditional group has at most two branches (one for DEFINE)
				if bravalue == OP_COND && lengthptr == nil {
					tc := code
					condcount := 0
					for {
						condcount += 1
						tc += int(GET(B, tc + 1))
						if B[tc] == OP_KET do break
					}
					if B[code + LINK_SIZE + 1] == OP_DEFINE {
						if condcount > 1 {
							cb.erroroffset = offset
							errorcodeptr^ = ERR54
							return 0
						}
						B[code + LINK_SIZE + 1] = OP_FALSE
						bravalue = OP_DEFINE // A flag to suppress char handling below
					} else {
						if condcount > 2 {
							cb.erroroffset = offset
							errorcodeptr^ = ERR27
							return 0
						}
						if condcount == 1 {
							subfirstcuflags = REQ_NONE
							subreqcuflags = REQ_NONE
						} else if group_return > 0 {
							matched_char = true
						}
					}
				}

				// in the pre-compile phase, keep just a pair of brackets
				if lengthptr != nil {
					if uint(OFLOW_MAX) - lengthptr^ < length_prevgroup - 2 - 2 * LINK_SIZE {
						errorcodeptr^ = ERR20
						return 0
					}
					lengthptr^ += length_prevgroup - 2 - 2 * LINK_SIZE
					code += 1 // This already contains bravalue
					PUTINC(B, &code, 0, 1 + LINK_SIZE)
					emit(B, &code, OP_KET)
					PUTINC(B, &code, 0, 1 + LINK_SIZE)
					break step
				}

				code = tempcode

				if bravalue == OP_DEFINE do break step

				zeroreqcu = reqcu
				zeroreqcuflags = reqcuflags
				zerofirstcu = firstcu
				zerofirstcuflags = firstcuflags
				groupsetfirstcu = false

				if bravalue >= OP_ONCE { // Not an assertion
					if firstcuflags == REQ_UNSET && subfirstcuflags != REQ_UNSET {
						if subfirstcuflags < REQ_NONE {
							firstcu = subfirstcu
							firstcuflags = subfirstcuflags
							groupsetfirstcu = true
						} else {
							firstcuflags = REQ_NONE
						}
						zerofirstcuflags = REQ_NONE
					} else if subfirstcuflags < REQ_NONE && subreqcuflags >= REQ_NONE {
						subreqcu = subfirstcu
						subreqcuflags = subfirstcuflags | tempreqvary
					}
					if subreqcuflags < REQ_NONE {
						reqcu = subreqcu
						reqcuflags = subreqcuflags
					}
				} else if (bravalue == OP_ASSERT || bravalue == OP_ASSERT_NA) && subreqcuflags < REQ_NONE && subfirstcuflags < REQ_NONE {
					reqcu = subreqcu
					reqcuflags = subreqcuflags
				}
				break step

			case .Handle_Single_Reference:
				if firstcuflags == REQ_UNSET {
					firstcuflags = REQ_NONE
					zerofirstcuflags = REQ_NONE
				}
				emit(B, &code, options & PCRE2_CASELESS != 0 ? OP_REFI : OP_REF)
				PUT2INC(B, &code, 0, meta_arg)
				cb.backref_map |= meta_arg < 32 ? (1 << meta_arg) : 1
				if meta_arg > cb.top_backref do cb.top_backref = meta_arg
				break step

			case .Handle_Numerical_Recursion:
				B[code] = OP_RECURSE
				PUT(B, code + 1, meta_arg)
				code += 1 + LINK_SIZE
				groupsetfirstcu = false
				cb.had_recurse = true
				if firstcuflags == REQ_UNSET do firstcuflags = REQ_NONE
				zerofirstcu = firstcu
				zerofirstcuflags = firstcuflags
				break step

			case .Repeat:
				if previous_matched_char && repeat_min > 0 do matched_char = true

				reqvary = repeat_min == repeat_max ? 0 : REQ_VARY
				op_type = 0

				if repeat_min == 0 {
					firstcu = zerofirstcu
					firstcuflags = zerofirstcuflags
					reqcu = zeroreqcu
					reqcuflags = zeroreqcuflags
				}

				switch meta {
				case META_MINMAX_PLUS, META_ASTERISK_PLUS, META_PLUS_PLUS, META_QUERY_PLUS:
					repeat_type = 0 // Force greedy
					possessive_quantifier = true
				case META_MINMAX_QUERY, META_ASTERISK_QUERY, META_PLUS_QUERY, META_QUERY_QUERY:
					repeat_type = greedy_non_default
					possessive_quantifier = false
				case:
					repeat_type = greedy_default
					possessive_quantifier = false
				}

				tempcode = previous
				op_previous = u32(B[previous])

				end_repeat: {
					single_repeat := false // OUTPUT_SINGLE_REPEAT
					prop_type, prop_value: int

					switch op_previous {
					case OP_CHAR, OP_CHARI, OP_NOT, OP_NOTI:
						if repeat_max == 1 && repeat_min == 1 do break end_repeat
						op_type = chartypeoffset[op_previous - OP_CHAR]
						if utf && NOT_FIRSTCU(u32(B[code - 1])) {
							lastchar := code - 1
							for B[lastchar] & 0xc0 == 0x80 do lastchar -= 1 // BACKCHAR
							mclength = u32(code - lastchar)
							copy(mcbuffer[:], B[lastchar:code])
						} else {
							mcbuffer[0] = B[code - 1]
							mclength = 1
							if op_previous <= OP_CHARI && repeat_min > 1 {
								reqcu = u32(mcbuffer[0])
								reqcuflags = cb.req_varyopt
								if op_previous == OP_CHARI do reqcuflags |= REQ_CASELESS
							}
						}
						single_repeat = true

					case OP_XCLASS, OP_CLASS, OP_NCLASS, OP_REF, OP_REFI, OP_DNREF, OP_DNREFI:
						if repeat_max == 0 {
							code = previous
							break end_repeat
						}
						if repeat_max == 1 && repeat_min == 1 do break end_repeat
						if repeat_min == 0 && repeat_max == REPEAT_UNLIMITED {
							emit(B, &code, OP_CRSTAR + repeat_type)
						} else if repeat_min == 1 && repeat_max == REPEAT_UNLIMITED {
							emit(B, &code, OP_CRPLUS + repeat_type)
						} else if repeat_min == 0 && repeat_max == 1 {
							emit(B, &code, OP_CRQUERY + repeat_type)
						} else {
							emit(B, &code, OP_CRRANGE + repeat_type)
							PUT2INC(B, &code, 0, repeat_min)
							if repeat_max == REPEAT_UNLIMITED do repeat_max = 0 // 2-byte encoding for max
							PUT2INC(B, &code, 0, repeat_max)
						}

					case OP_FAIL:
						break end_repeat

					case OP_RECURSE:
						if repeat_max == 1 && repeat_min == 1 && !possessive_quantifier do break end_repeat
						if repeat_min > 0 && (repeat_min != 1 || repeat_max != REPEAT_UNLIMITED) {
							replicate := int(repeat_min)
							if repeat_min == repeat_max do replicate -= 1
							if lengthptr != nil {
								delta: uint
								if ckd_smul(&delta, replicate, 1 + LINK_SIZE) || uint(OFLOW_MAX) - lengthptr^ < delta {
									errorcodeptr^ = ERR20
									return 0
								}
								lengthptr^ += delta
							} else {
								for _ in 0 ..< replicate {
									copy(B[code:], B[previous:previous + 1 + LINK_SIZE])
									previous = code
									code += 1 + LINK_SIZE
								}
							}
							if repeat_min == repeat_max do break
							if repeat_max != REPEAT_UNLIMITED do repeat_max -= repeat_min
							repeat_min = 0
						}
						// wrap the recursion call in OP_BRA brackets
						copy(B[previous + 1 + LINK_SIZE:], B[previous:previous + 1 + LINK_SIZE])
						B[previous] = OP_BRA
						op_previous = OP_BRA
						PUT(B, previous + 1, 2 + 2 * LINK_SIZE)
						B[previous + 2 + 2 * LINK_SIZE] = OP_KET
						PUT(B, previous + 3 + 2 * LINK_SIZE, 2 + 2 * LINK_SIZE)
						code += 2 + 2 * LINK_SIZE
						length_prevgroup = 3 + 3 * LINK_SIZE
						group_return = -1 // Set "may match empty string"
						fallthrough

					case OP_ASSERT, OP_ASSERT_NOT, OP_ASSERT_NA, OP_ASSERTBACK, OP_ASSERTBACK_NOT, OP_ASSERTBACK_NA,
					     OP_ONCE, OP_SCRIPT_RUN, OP_BRA, OP_CBRA, OP_COND:
						len := code - previous
						bralink := -1
						brazeroptr := -1

						if repeat_max == 1 && repeat_min == 1 && !possessive_quantifier do break end_repeat

						// a repeated DEFINE-like group is ignored
						if op_previous == OP_COND && B[previous + LINK_SIZE + 1] == OP_FALSE && B[previous + int(GET(B, previous + 1))] != OP_ALT do break end_repeat

						if op_previous < OP_ONCE { // Assertion
							if repeat_max == REPEAT_UNLIMITED do repeat_max = repeat_min + 1
						}

						if repeat_min == 0 {
							if repeat_max <= 1 || repeat_max == REPEAT_UNLIMITED {
								copy(B[previous + 1:], B[previous:previous + len])
								code += 1
								if repeat_max == 0 {
									B[previous] = OP_SKIPZERO
									previous += 1
									break end_repeat
								}
								brazeroptr = previous // Save for possessive optimizing
								B[previous] = u8(OP_BRAZERO + repeat_type)
								previous += 1
							} else {
								linkoffset: int
								copy(B[previous + 2 + LINK_SIZE:], B[previous:previous + len])
								code += 2 + LINK_SIZE
								B[previous] = u8(OP_BRAZERO + repeat_type)
								previous += 1
								B[previous] = OP_BRA
								previous += 1
								linkoffset = bralink < 0 ? 0 : previous - bralink
								bralink = previous
								PUTINC(B, &previous, 0, u32(linkoffset))
							}
							if repeat_max != REPEAT_UNLIMITED do repeat_max -= 1
						} else {
							if repeat_min > 1 {
								if lengthptr != nil {
									delta: uint
									if ckd_smul(&delta, int(repeat_min) - 1, int(length_prevgroup)) || uint(OFLOW_MAX) - lengthptr^ < delta {
										errorcodeptr^ = ERR20
										return 0
									}
									lengthptr^ += delta
								} else {
									if groupsetfirstcu && reqcuflags >= REQ_NONE {
										reqcu = firstcu
										reqcuflags = firstcuflags
									}
									for _ in 1 ..< repeat_min {
										copy(B[code:], B[previous:previous + len])
										code += len
									}
								}
							}
							if repeat_max != REPEAT_UNLIMITED do repeat_max -= repeat_min
						}

						if repeat_max != REPEAT_UNLIMITED {
							if lengthptr != nil && repeat_max > 0 {
								delta: uint
								if ckd_smul(&delta, int(repeat_max), int(length_prevgroup) + 1 + 2 + 2 * LINK_SIZE) ||
								   uint(OFLOW_MAX) + (2 + 2 * LINK_SIZE) - lengthptr^ < delta {
									errorcodeptr^ = ERR20
									return 0
								}
								delta -= 2 + 2 * LINK_SIZE // Last one doesn't nest
								lengthptr^ += delta
							} else {
								for i := repeat_max; i >= 1; i -= 1 {
									emit(B, &code, OP_BRAZERO + repeat_type)
									if i != 1 {
										linkoffset: int
										emit(B, &code, OP_BRA)
										linkoffset = bralink < 0 ? 0 : code - bralink
										bralink = code
										PUTINC(B, &code, 0, u32(linkoffset))
									}
									copy(B[code:], B[previous:previous + len])
									code += len
								}
							}

							for bralink >= 0 {
								linkoffset := code - bralink + 1
								bra := code - linkoffset
								oldlinkoffset := int(GET(B, bra + 1))
								bralink = oldlinkoffset == 0 ? -1 : bralink - oldlinkoffset
								emit(B, &code, OP_KET)
								PUTINC(B, &code, 0, u32(linkoffset))
								PUT(B, bra + 1, u32(linkoffset))
							}
						} else {
							ketcode := code - 1 - LINK_SIZE
							bracode := ketcode - int(GET(B, ketcode + 1))

							if B[bracode] == OP_ONCE && possessive_quantifier do B[bracode] = OP_BRA

							if B[bracode] == OP_ONCE || B[bracode] == OP_SCRIPT_RUN {
								B[ketcode] = u8(OP_KETRMAX + repeat_type)
							} else {
								if lengthptr == nil {
									if group_return < 0 do B[bracode] += OP_SBRA - OP_BRA
									if B[bracode] == OP_COND && B[bracode + int(GET(B, bracode + 1))] != OP_ALT do B[bracode] = OP_SCOND
								}
								if possessive_quantifier {
									if B[bracode] == OP_COND || B[bracode] == OP_SCOND {
										nlen := code - bracode
										copy(B[bracode + 1 + LINK_SIZE:], B[bracode:bracode + nlen])
										code += 1 + LINK_SIZE
										nlen += 1 + LINK_SIZE
										B[bracode] = B[bracode] == OP_COND ? OP_BRAPOS : OP_SBRAPOS
										emit(B, &code, OP_KETRPOS)
										PUTINC(B, &code, 0, u32(nlen))
										PUT(B, bracode + 1, u32(nlen))
									} else {
										B[bracode] += 1 // Switch to xxxPOS opcodes
										B[ketcode] = OP_KETRPOS
									}
									if brazeroptr >= 0 do B[brazeroptr] = OP_BRAPOSZERO
									if repeat_min < 2 do possessive_quantifier = false
								} else {
									B[ketcode] = u8(OP_KETRMAX + repeat_type)
								}
							}
						}

					case:
						if op_previous >= OP_EODN { // Not a character type - internal error
							errorcodeptr^ = ERR10
							return 0
						}
						if repeat_max == 1 && repeat_min == 1 do break end_repeat
						op_type = OP_TYPESTAR - OP_STAR // Use type opcodes
						mclength = 0 // Not a character
						if op_previous == OP_PROP || op_previous == OP_NOTPROP {
							prop_type = int(B[previous + 1])
							prop_value = int(B[previous + 2])
						} else {
							prop_type = -1
							prop_value = -1
						}
						single_repeat = true
					}

					if single_repeat {
						if op_previous == OP_CHAR || op_previous == OP_CHARI || op_previous == OP_NOT || op_previous == OP_NOTI {
							prop_type = -1
							prop_value = -1
						}
						oldcode := code
						code = previous // Usually overwrite previous item

						if repeat_max == 0 do break end_repeat

						repeat_type += op_type

						if repeat_min == 0 {
							if repeat_max == REPEAT_UNLIMITED {
								emit(B, &code, OP_STAR + repeat_type)
							} else if repeat_max == 1 {
								emit(B, &code, OP_QUERY + repeat_type)
							} else {
								emit(B, &code, OP_UPTO + repeat_type)
								PUT2INC(B, &code, 0, repeat_max)
							}
						} else if repeat_min == 1 {
							if repeat_max == REPEAT_UNLIMITED {
								emit(B, &code, OP_PLUS + repeat_type)
							} else {
								code = oldcode // Leave previous item in place
								if repeat_max == 1 do break end_repeat
								emit(B, &code, OP_UPTO + repeat_type)
								PUT2INC(B, &code, 0, repeat_max - 1)
							}
						} else {
							emit(B, &code, OP_EXACT + op_type) // NB EXACT doesn't have repeat_type
							PUT2INC(B, &code, 0, repeat_min)
							if repeat_max != repeat_min {
								if mclength > 0 {
									copy(B[code:], mcbuffer[:mclength])
									code += int(mclength)
								} else {
									emit(B, &code, op_previous)
									if prop_type >= 0 {
										emit(B, &code, u32(prop_type))
										emit(B, &code, u32(prop_value))
									}
								}
								if repeat_max == REPEAT_UNLIMITED {
									emit(B, &code, OP_STAR + repeat_type)
								} else {
									repeat_max -= repeat_min
									if repeat_max == 1 {
										emit(B, &code, OP_QUERY + repeat_type)
									} else {
										emit(B, &code, OP_UPTO + repeat_type)
										PUT2INC(B, &code, 0, repeat_max)
									}
								}
							}
						}

						if mclength > 0 {
							copy(B[code:], mcbuffer[:mclength])
							code += int(mclength)
						} else {
							emit(B, &code, op_previous)
							if prop_type >= 0 {
								emit(B, &code, u32(prop_type))
								emit(B, &code, u32(prop_value))
							}
						}
					}

					// a possessive quantifier: a possessive opcode, or ONCE brackets
					if possessive_quantifier {
						switch u32(B[tempcode]) {
						case OP_TYPEEXACT:
							tempcode += int(OP_lengths[B[tempcode]]) + ((B[tempcode + 1 + IMM2_SIZE] == OP_PROP || B[tempcode + 1 + IMM2_SIZE] == OP_NOTPROP) ? 2 : 0)
						case OP_CHAR, OP_CHARI, OP_NOT, OP_NOTI, OP_EXACT, OP_EXACTI, OP_NOTEXACT, OP_NOTEXACTI:
							tempcode += int(OP_lengths[B[tempcode]])
							if utf && HAS_EXTRALEN(u32(B[tempcode - 1])) do tempcode += int(GET_EXTRALEN(u32(B[tempcode - 1])))
						case OP_CLASS, OP_NCLASS:
							tempcode += 1 + 32
						case OP_XCLASS:
							tempcode += int(GET(B, tempcode + 1))
						}

						len := code - tempcode
						if len > 0 {
							repcode := u32(B[tempcode])
							if repcode < OP_CALLOUT && opcode_possessify[repcode] > 0 {
								B[tempcode] = opcode_possessify[repcode]
							} else {
								copy(B[tempcode + 1 + LINK_SIZE:], B[tempcode:tempcode + len])
								code += 1 + LINK_SIZE
								len += 1 + LINK_SIZE
								B[tempcode] = OP_ONCE
								emit(B, &code, OP_KET)
								PUTINC(B, &code, 0, u32(len))
								PUT(B, tempcode + 1, u32(len))
							}
						}
					}
				}

				// END_REPEAT
				cb.req_varyopt |= reqvary
				break step
			}
			break step
		}
	}
}
