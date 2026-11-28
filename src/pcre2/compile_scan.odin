// pcre2_compile.c (PCRE2 10.43), part 6: scans of the compiled code (is_anchored,
// is_startline, find_recurse, find_firstassertedcu), the name table, and the lookbehind
// lengths over the parsed pattern. BSD-3-Clause, src/pcre2/LICENCE.
package pcre2

// is_anchored: whether every branch from code[c] starts with \A, \G, ^ (non-multiline) or
// a DOTALL .* that may be anchored
is_anchored :: proc(code: []u8, c_in: int, bracket_map: u32, cb: ^Compile_Block, atomcount: int, inassert: bool) -> bool {
	c := c_in
	for {
		scode := first_significant_code(code, c + int(OP_lengths[code[c]]), false)
		op := u32(code[scode])

		if op == OP_BRA || op == OP_BRAPOS || op == OP_SBRA || op == OP_SBRAPOS {
			if !is_anchored(code, scode, bracket_map, cb, atomcount, inassert) do return false
		} else if op == OP_CBRA || op == OP_CBRAPOS || op == OP_SCBRA || op == OP_SCBRAPOS {
			n := GET2(code, scode + 1 + LINK_SIZE)
			new_map := bracket_map | (n < 32 ? (1 << n) : 1)
			if !is_anchored(code, scode, new_map, cb, atomcount, inassert) do return false
		} else if op == OP_ASSERT || op == OP_ASSERT_NA {
			if !is_anchored(code, scode, bracket_map, cb, atomcount, true) do return false
		} else if op == OP_COND || op == OP_SCOND {
			if code[scode + int(GET(code, scode + 1))] != OP_ALT do return false
			if !is_anchored(code, scode, bracket_map, cb, atomcount, inassert) do return false
		} else if op == OP_ONCE {
			if !is_anchored(code, scode, bracket_map, cb, atomcount + 1, inassert) do return false
		} else if op == OP_TYPESTAR || op == OP_TYPEMINSTAR || op == OP_TYPEPOSSTAR {
			if code[scode + 1] != OP_ALLANY || bracket_map & cb.backref_map != 0 || atomcount > 0 ||
			   cb.had_pruneorskip || inassert || cb.external_options & PCRE2_NO_DOTSTAR_ANCHOR != 0 {
				return false
			}
		} else if op != OP_SOD && op != OP_SOM && op != OP_CIRC {
			return false
		}
		c += int(GET(code, c + 1))
		if code[c] != OP_ALT do break
	}
	return true
}

// is_startline: whether every branch starts with ^ or a .* (start of a line)
is_startline :: proc(code: []u8, c_in: int, bracket_map: u32, cb: ^Compile_Block, atomcount: int, inassert: bool) -> bool {
	c := c_in
	for {
		scode := first_significant_code(code, c + int(OP_lengths[code[c]]), false)
		op := u32(code[scode])

		if op == OP_COND {
			scode += 1 + LINK_SIZE
			if code[scode] == OP_CALLOUT {
				scode += int(OP_lengths[OP_CALLOUT])
			} else if code[scode] == OP_CALLOUT_STR {
				scode += int(GET(code, scode + 1 + 2 * LINK_SIZE))
			}
			switch u32(code[scode]) {
			case OP_CREF, OP_DNCREF, OP_RREF, OP_DNRREF, OP_FAIL, OP_FALSE, OP_TRUE:
				return false
			case: // Assertion
				if !is_startline(code, scode, bracket_map, cb, atomcount, true) do return false
				for {
					scode += int(GET(code, scode + 1))
					if code[scode] != OP_ALT do break
				}
				scode += 1 + LINK_SIZE
			}
			scode = first_significant_code(code, scode, false)
			op = u32(code[scode])
		}

		if op == OP_BRA || op == OP_BRAPOS || op == OP_SBRA || op == OP_SBRAPOS {
			if !is_startline(code, scode, bracket_map, cb, atomcount, inassert) do return false
		} else if op == OP_CBRA || op == OP_CBRAPOS || op == OP_SCBRA || op == OP_SCBRAPOS {
			n := GET2(code, scode + 1 + LINK_SIZE)
			new_map := bracket_map | (n < 32 ? (1 << n) : 1)
			if !is_startline(code, scode, new_map, cb, atomcount, inassert) do return false
		} else if op == OP_ASSERT || op == OP_ASSERT_NA {
			if !is_startline(code, scode, bracket_map, cb, atomcount, true) do return false
		} else if op == OP_ONCE {
			if !is_startline(code, scode, bracket_map, cb, atomcount + 1, inassert) do return false
		} else if op == OP_TYPESTAR || op == OP_TYPEMINSTAR || op == OP_TYPEPOSSTAR {
			if code[scode + 1] != OP_ANY || bracket_map & cb.backref_map != 0 || atomcount > 0 ||
			   cb.had_pruneorskip || inassert || cb.external_options & PCRE2_NO_DOTSTAR_ANCHOR != 0 {
				return false
			}
		} else if op != OP_CIRC && op != OP_CIRCM {
			return false
		}
		c += int(GET(code, c + 1))
		if code[c] != OP_ALT do break
	}
	return true
}

// find_recurse: the next OP_RECURSE from code[c], or -1
find_recurse :: proc(code: []u8, c_in: int, utf: bool) -> int {
	c := c_in
	for {
		op := u32(code[c])
		if op == OP_END do return -1
		if op == OP_RECURSE do return c

		if op == OP_XCLASS {
			c += int(GET(code, c + 1))
		} else if op == OP_CALLOUT_STR {
			c += int(GET(code, c + 1 + 2 * LINK_SIZE))
		} else {
			switch op {
			case OP_TYPESTAR, OP_TYPEMINSTAR, OP_TYPEPLUS, OP_TYPEMINPLUS, OP_TYPEQUERY, OP_TYPEMINQUERY,
			     OP_TYPEPOSSTAR, OP_TYPEPOSPLUS, OP_TYPEPOSQUERY:
				if code[c + 1] == OP_PROP || code[c + 1] == OP_NOTPROP do c += 2
			case OP_TYPEPOSUPTO, OP_TYPEUPTO, OP_TYPEMINUPTO, OP_TYPEEXACT:
				if code[c + 1 + IMM2_SIZE] == OP_PROP || code[c + 1 + IMM2_SIZE] == OP_NOTPROP do c += 2
			case OP_MARK, OP_COMMIT_ARG, OP_PRUNE_ARG, OP_SKIP_ARG, OP_THEN_ARG:
				c += int(code[c + 1])
			}
			c += int(OP_lengths[op])
			if utf && op_has_char(op) {
				if HAS_EXTRALEN(u32(code[c - 1])) do c += int(GET_EXTRALEN(u32(code[c - 1])))
			}
		}
	}
}

// The opcodes followed by a character that may take more than one code unit in UTF-8
op_has_char :: proc "contextless" (op: u32) -> bool {
	switch op {
	case OP_CHAR, OP_CHARI, OP_NOT, OP_NOTI, OP_EXACT, OP_EXACTI, OP_NOTEXACT, OP_NOTEXACTI,
	     OP_UPTO, OP_UPTOI, OP_NOTUPTO, OP_NOTUPTOI, OP_MINUPTO, OP_MINUPTOI, OP_NOTMINUPTO, OP_NOTMINUPTOI,
	     OP_POSUPTO, OP_POSUPTOI, OP_NOTPOSUPTO, OP_NOTPOSUPTOI, OP_STAR, OP_STARI, OP_NOTSTAR, OP_NOTSTARI,
	     OP_MINSTAR, OP_MINSTARI, OP_NOTMINSTAR, OP_NOTMINSTARI, OP_POSSTAR, OP_POSSTARI, OP_NOTPOSSTAR,
	     OP_NOTPOSSTARI, OP_PLUS, OP_PLUSI, OP_NOTPLUS, OP_NOTPLUSI, OP_MINPLUS, OP_MINPLUSI, OP_NOTMINPLUS,
	     OP_NOTMINPLUSI, OP_POSPLUS, OP_POSPLUSI, OP_NOTPOSPLUS, OP_NOTPOSPLUSI, OP_QUERY, OP_QUERYI,
	     OP_NOTQUERY, OP_NOTQUERYI, OP_MINQUERY, OP_MINQUERYI, OP_NOTMINQUERY, OP_NOTMINQUERYI, OP_POSQUERY,
	     OP_POSQUERYI, OP_NOTPOSQUERY, OP_NOTPOSQUERYI:
		return true
	}
	return false
}

// find_firstassertedcu: a first code unit common to all branches through forward
// assertions, with its flags (REQ_NONE when there is none)
find_firstassertedcu :: proc(code: []u8, c_in: int, flags: ^u32, inassert: u32) -> u32 {
	c := c_in
	cu: u32 = 0
	cflags: u32 = REQ_NONE
	flags^ = REQ_NONE
	for {
		d: u32
		dflags: u32
		cop := u32(code[c])
		xl := (cop == OP_CBRA || cop == OP_SCBRA || cop == OP_CBRAPOS || cop == OP_SCBRAPOS) ? IMM2_SIZE : 0
		scode := first_significant_code(code, c + 1 + LINK_SIZE + xl, true)
		op := u32(code[scode])

		switch op {
		case:
			return 0
		case OP_BRA, OP_BRAPOS, OP_CBRA, OP_SCBRA, OP_CBRAPOS, OP_SCBRAPOS, OP_ASSERT, OP_ASSERT_NA, OP_ONCE, OP_SCRIPT_RUN:
			d = find_firstassertedcu(code, scode, &dflags, inassert + ((op == OP_ASSERT || op == OP_ASSERT_NA) ? 1 : 0))
			if dflags >= REQ_NONE do return 0
			if cflags >= REQ_NONE {
				cu = d
				cflags = dflags
			} else if cu != d || cflags != dflags {
				return 0
			}
		case OP_EXACT, OP_CHAR, OP_PLUS, OP_MINPLUS, OP_POSPLUS:
			if op == OP_EXACT do scode += IMM2_SIZE
			if inassert == 0 do return 0
			if cflags >= REQ_NONE {
				cu = u32(code[scode + 1])
				cflags = 0
			} else if cu != u32(code[scode + 1]) {
				return 0
			}
		case OP_EXACTI, OP_CHARI, OP_PLUSI, OP_MINPLUSI, OP_POSPLUSI:
			if op == OP_EXACTI do scode += IMM2_SIZE
			if inassert == 0 do return 0
			if code[scode + 1] >= 0x80 do return 0
			if cflags >= REQ_NONE {
				cu = u32(code[scode + 1])
				cflags = REQ_CASELESS
			} else if cu != u32(code[scode + 1]) {
				return 0
			}
		}
		c += int(GET(code, c + 1))
		if code[c] != OP_ALT do break
	}
	flags^ = cflags
	return cu
}

// add_name_to_table: a name (in the pattern) into the sorted name table in cb.buf
add_name_to_table :: proc(cb: ^Compile_Block, name: int, length: int, groupno: u32, tablecount: u32) {
	t := cb.buf
	pat := cb.pattern
	slot := cb.name_table
	es := int(cb.name_entry_size)
	for i: u32 = 0; i < tablecount; i += 1 {
		crc := 0
		for k in 0 ..< length {
			a, b := pat[name + k], t[slot + IMM2_SIZE + k]
			if a != b {
				crc = a < b ? -1 : 1
				break
			}
		}
		if crc == 0 && t[slot + IMM2_SIZE + length] != 0 do crc = -1 // Current name is a substring
		if crc < 0 {
			n := int(tablecount - i) * es
			copy(t[slot + es:slot + es + n], t[slot:slot + n])
			break
		}
		slot += es
	}
	PUT2(t, slot, groupno)
	copy(t[slot + IMM2_SIZE:], pat[name:name + length])
	for k in slot + IMM2_SIZE + length ..< slot + es do t[k] = 0
}

// parsed_skip: skips parts of the parsed pattern; -1 where the C returns NULL
parsed_skip :: proc(P: []u32, pptr_in: int, skiptype: u32) -> int {
	pptr := pptr_in
	nestlevel: u32 = 0
	for ;; pptr += 1 {
		meta := META_CODE(P[pptr])
		switch meta {
		case:
			if meta < META_END do continue // Literal
		case META_END:
			return -1
		case META_BACKREF:
			if META_DATA(P[pptr]) >= 10 do pptr += SIZEOFFSET
		case META_ESCAPE:
			switch META_DATA(P[pptr]) {
			case ESC_P, ESC_p:
				pptr += 1
			case ESC_g, ESC_k:
				pptr += 1 + SIZEOFFSET
			}
		case META_MARK, META_COMMIT_ARG, META_PRUNE_ARG, META_SKIP_ARG, META_THEN_ARG:
			pptr += int(P[pptr + 1])
		case META_CLASS_END:
			if skiptype == PSKIP_CLASS do return pptr
		case META_ATOMIC, META_CAPTURE, META_COND_ASSERT, META_COND_DEFINE, META_COND_NAME, META_COND_NUMBER,
		     META_COND_RNAME, META_COND_RNUMBER, META_COND_VERSION, META_LOOKAHEAD, META_LOOKAHEADNOT,
		     META_LOOKAHEAD_NA, META_LOOKBEHIND, META_LOOKBEHINDNOT, META_LOOKBEHIND_NA, META_NOCAPTURE,
		     META_SCRIPT_RUN:
			nestlevel += 1
		case META_ALT:
			if nestlevel == 0 && skiptype == PSKIP_ALT do return pptr
		case META_KET:
			if nestlevel == 0 do return pptr
			nestlevel -= 1
		}
		m := (meta >> 16) & 0x7fff
		if int(m) >= len(meta_extra_lengths) do return -1
		pptr += int(meta_extra_lengths[m])
	}
}

// parsed_recurse_check: a chain of the groups being measured, to catch mutual recursion
Parsed_Recurse_Check :: struct {
	prev:     ^Parsed_Recurse_Check,
	groupptr: int,
}

// get_grouplength: the maximum length of a group (and its minimum in minptr), or negative
get_grouplength :: proc(pptrptr: ^int, minptr: ^int, isinline: bool, errcodeptr: ^int, lcptr: ^int, group: int,
	recurses: ^Parsed_Recurse_Check, cb: ^Compile_Block) -> int {
	gi := 2 * group
	branchlength, branchminlength: int
	grouplength := -1
	groupminlength := INT_MAX

	if group > 0 && cb.external_flags & PCRE2_DUPCAPUSED == 0 {
		groupinfo := cb.groupinfo[gi]
		if groupinfo & GI_NOT_FIXED_LENGTH != 0 do return -1
		if groupinfo & GI_SET_FIXED_LENGTH != 0 {
			if isinline do pptrptr^ = parsed_skip(cb.parsed_pattern, pptrptr^, PSKIP_KET)
			minptr^ = int(cb.groupinfo[gi + 1])
			return int(groupinfo & GI_FIXED_LENGTH_MASK)
		}
	}

	isnotfixed: {
		for {
			branchlength = get_branchlength(pptrptr, &branchminlength, errcodeptr, lcptr, recurses, cb)
			if branchlength < 0 do break isnotfixed
			if branchlength > grouplength do grouplength = branchlength
			if branchminlength < groupminlength do groupminlength = branchminlength
			if cb.parsed_pattern[pptrptr^] == META_KET do break
			pptrptr^ += 1 // Skip META_ALT
		}
		if group > 0 {
			cb.groupinfo[gi] |= u32(GI_SET_FIXED_LENGTH | u32(grouplength))
			cb.groupinfo[gi + 1] = u32(groupminlength)
		}
		minptr^ = groupminlength
		return grouplength
	}
	if group > 0 do cb.groupinfo[gi] |= GI_NOT_FIXED_LENGTH
	return -1
}

// get_branchlength: the maximum length of a lookbehind branch (minimum in minptr), or a
// negative value on error
get_branchlength :: proc(pptrptr: ^int, minptr: ^int, errcodeptr: ^int, lcptr: ^int, recurses: ^Parsed_Recurse_Check, cb: ^Compile_Block) -> int {
	P := cb.parsed_pattern
	branchlength := 0
	branchminlength := 0
	grouplength, groupminlength: int
	lastitemlength: u32 = 0
	lastitemminlength: u32 = 0
	pptr := pptrptr^
	offset: uint
	this_recurse: Parsed_Recurse_Check

	lc := lcptr^
	lcptr^ += 1
	if lc > 2000 {
		errcodeptr^ = ERR35 // Lookbehind is too complicated
		return -1
	}

	parsed_skip_failed: {
		scan: for ;; pptr += 1 {
			gptr, gptrend: int
			escape: u32
			group: u32 = 0
			itemlength: u32 = 0
			itemminlength: u32 = 0
			min, max: u32

			isnotfixed: {
				if P[pptr] < META_END {
					itemlength = 1
					itemminlength = 1
				} else {
					sw: switch META_CODE(P[pptr]) {
					case META_KET, META_ALT:
						break scan

					case META_ACCEPT, META_FAIL:
						pptr = parsed_skip(P, pptr, PSKIP_ALT)
						if pptr < 0 do break parsed_skip_failed
						break scan

					case META_MARK, META_COMMIT_ARG, META_PRUNE_ARG, META_SKIP_ARG, META_THEN_ARG:
						pptr += int(P[pptr + 1]) + 1

					case META_CIRCUMFLEX, META_COMMIT, META_DOLLAR, META_PRUNE, META_SKIP, META_THEN:

					case META_OPTIONS:
						pptr += 2

					case META_BIGVALUE:
						itemlength = 1
						itemminlength = 1
						pptr += 1

					case META_CLASS, META_CLASS_NOT:
						itemlength = 1
						itemminlength = 1
						pptr = parsed_skip(P, pptr, PSKIP_CLASS)
						if pptr < 0 do break parsed_skip_failed

					case META_CLASS_EMPTY_NOT, META_DOT:
						itemlength = 1
						itemminlength = 1

					case META_CALLOUT_NUMBER:
						pptr += 3

					case META_CALLOUT_STRING:
						pptr += 3 + SIZEOFFSET

					case META_ESCAPE:
						escape = META_DATA(P[pptr])
						if escape == ESC_X do return -1
						if escape == ESC_R {
							itemminlength = 1
							itemlength = 2
						} else if escape > ESC_b && escape < ESC_Z {
							if cb.external_options & PCRE2_UTF != 0 && escape == ESC_C {
								errcodeptr^ = ERR36
								return -1
							}
							itemlength = 1
							itemminlength = 1
							if escape == ESC_p || escape == ESC_P do pptr += 1 // Skip prop data
						}

					case META_LOOKAHEAD, META_LOOKAHEADNOT, META_LOOKAHEAD_NA:
						errcodeptr^ = check_lookbehinds(pptr + 1, &pptr, recurses, cb, lcptr)
						if errcodeptr^ != 0 do return -1
						switch P[pptr + 1] {
						case META_ASTERISK, META_ASTERISK_PLUS, META_ASTERISK_QUERY, META_PLUS, META_PLUS_PLUS,
						     META_PLUS_QUERY, META_QUERY, META_QUERY_PLUS, META_QUERY_QUERY:
							pptr += 1
						case META_MINMAX, META_MINMAX_PLUS, META_MINMAX_QUERY:
							pptr += 3
						}

					case META_LOOKBEHIND, META_LOOKBEHINDNOT, META_LOOKBEHIND_NA:
						if !set_lookbehind_lengths(&pptr, errcodeptr, lcptr, recurses, cb) do return -1

					case META_BACKREF_BYNAME, META_RECURSE_BYNAME:
						if META_CODE(P[pptr]) == META_BACKREF_BYNAME && cb.external_options & PCRE2_MATCH_UNSET_BACKREF != 0 do break isnotfixed
						{
							is_dupname := false
							meta_code := META_CODE(P[pptr])
							pptr += 1
							length := P[pptr]
							offset = GETPLUSOFFSET(P, &pptr)
							name := int(offset)
							pat := cb.pattern
							for i in 0 ..< int(cb.names_found) {
								ng := &cb.named_groups[i]
								if length == u32(ng.length) && strncmp(pat, name, pat, ng.name, int(length)) == 0 {
									group = ng.number
									is_dupname = ng.isdup != 0
									break
								}
							}
							if group == 0 {
								errcodeptr^ = ERR15 // Non-existent subpattern
								cb.erroroffset = offset
								return -1
							}
							if meta_code == META_RECURSE_BYNAME || (!is_dupname && cb.external_flags & PCRE2_DUPCAPUSED == 0) {
								if !recurse_or_backref_length(cb, pptr, group, offset, recurses, &this_recurse, errcodeptr, lcptr, &itemlength, &itemminlength) {
									if errcodeptr^ == 0 do break isnotfixed
									return -1
								}
								break sw
							}
						}
						break isnotfixed // Duplicate name or number

					case META_BACKREF:
						if cb.external_options & PCRE2_MATCH_UNSET_BACKREF != 0 || cb.external_flags & PCRE2_DUPCAPUSED != 0 do break isnotfixed
						group = META_DATA(P[pptr])
						if group < 10 {
							offset = cb.small_ref_offset[group]
							if !recurse_or_backref_length(cb, pptr, group, offset, recurses, &this_recurse, errcodeptr, lcptr, &itemlength, &itemminlength) {
								if errcodeptr^ == 0 do break isnotfixed
								return -1
							}
							break sw
						}
						fallthrough

					case META_RECURSE:
						group = META_DATA(P[pptr])
						offset = GETPLUSOFFSET(P, &pptr)
						if !recurse_or_backref_length(cb, pptr, group, offset, recurses, &this_recurse, errcodeptr, lcptr, &itemlength, &itemminlength) {
							if errcodeptr^ == 0 do break isnotfixed
							return -1
						}

					case META_COND_DEFINE:
						pptr = parsed_skip(P, pptr + 1, PSKIP_KET)

					case META_COND_NAME, META_COND_NUMBER, META_COND_RNAME, META_COND_RNUMBER, META_COND_ASSERT, META_COND_VERSION,
					     META_CAPTURE, META_ATOMIC, META_NOCAPTURE, META_SCRIPT_RUN:
						switch META_CODE(P[pptr]) {
						case META_COND_NAME, META_COND_NUMBER, META_COND_RNAME, META_COND_RNUMBER:
							pptr += 2 + SIZEOFFSET
						case META_COND_ASSERT:
							pptr += 1
						case META_COND_VERSION:
							pptr += 4
						case META_CAPTURE:
							group = META_DATA(P[pptr])
							pptr += 1
						case:
							pptr += 1
						}
						// CHECK_GROUP
						grouplength = get_grouplength(&pptr, &groupminlength, true, errcodeptr, lcptr, int(group), recurses, cb)
						if grouplength < 0 do return -1
						itemlength = u32(grouplength)
						itemminlength = u32(groupminlength)

					case META_QUERY, META_QUERY_PLUS, META_QUERY_QUERY, META_MINMAX, META_MINMAX_PLUS, META_MINMAX_QUERY:
						if META_CODE(P[pptr]) == META_QUERY || META_CODE(P[pptr]) == META_QUERY_PLUS || META_CODE(P[pptr]) == META_QUERY_QUERY {
							min = 0
							max = 1
						} else {
							min = P[pptr + 1]
							max = P[pptr + 2]
							pptr += 2
						}
						// REPETITION
						if max != REPEAT_UNLIMITED {
							if lastitemlength != 0 && max != 0 && u32(INT_MAX - branchlength) / lastitemlength < max - 1 {
								errcodeptr^ = ERR87 // Integer overflow; lookbehind too big
								return -1
							}
							if min == 0 {
								branchminlength -= int(lastitemminlength)
							} else {
								itemminlength = (min - 1) * lastitemminlength
							}
							if max == 0 {
								branchlength -= int(lastitemlength)
							} else {
								itemlength = (max - 1) * lastitemlength
							}
							break sw
						}
						break isnotfixed

					case:
						break isnotfixed
					}
				}

				// add the item length to the branch length
				if INT_MAX - branchlength < int(i32(itemlength)) {
					errcodeptr^ = ERR87
					return -1
				}
				branchlength += int(itemlength)
				if branchlength > LOOKBEHIND_MAX {
					errcodeptr^ = ERR87
					return -1
				}
				branchminlength += int(itemminlength)
				lastitemlength = itemlength
				lastitemminlength = itemminlength
				continue scan
			}
			// ISNOTFIXED
			errcodeptr^ = ERR25 // Not fixed length
			return -1
		}

		// EXIT
		pptrptr^ = pptr
		minptr^ = branchminlength
		return branchlength
	}
	errcodeptr^ = ERR90
	return -1
}

// RECURSE_OR_BACKREF_LENGTH of get_branchlength: false with errcodeptr 0 for "not fixed",
// false with an error code for an error
@(private)
recurse_or_backref_length :: proc(cb: ^Compile_Block, pptr: int, group: u32, offset: uint, recurses: ^Parsed_Recurse_Check,
	this_recurse: ^Parsed_Recurse_Check, errcodeptr: ^int, lcptr: ^int, itemlength, itemminlength: ^u32) -> bool {
	P := cb.parsed_pattern
	if group > cb.bracount {
		cb.erroroffset = offset
		errcodeptr^ = ERR15 // Non-existent subpattern
		return false
	}
	if group == 0 do return false // Local recursion

	gptr := 0
	for ; P[gptr] != META_END; gptr += 1 {
		if META_CODE(P[gptr]) == META_BIGVALUE {
			gptr += 1
		} else if P[gptr] == (META_CAPTURE | group) {
			break
		}
	}

	gptrend := parsed_skip(P, gptr + 1, PSKIP_KET)
	if gptrend < 0 {
		errcodeptr^ = ERR90
		return false
	}
	if pptr > gptr && pptr < gptrend do return false // Local recursion
	for r := recurses; r != nil; r = r.prev {
		if r.groupptr == gptr do return false // Mutual recursion
	}
	this_recurse.prev = recurses
	this_recurse.groupptr = gptr

	gptr += 1
	groupminlength: int
	grouplength := get_grouplength(&gptr, &groupminlength, false, errcodeptr, lcptr, int(group), this_recurse, cb)
	if grouplength < 0 do return false
	itemlength^ = u32(grouplength)
	itemminlength^ = u32(groupminlength)
	return true
}

// set_lookbehind_lengths: sets the lengths in each branch of a lookbehind; pptrptr^ is
// left on its final ket
set_lookbehind_lengths :: proc(pptrptr: ^int, errcodeptr: ^int, lcptr: ^int, recurses: ^Parsed_Recurse_Check, cb: ^Compile_Block) -> bool {
	P := cb.parsed_pattern
	bptr := pptrptr^
	gbptr := bptr
	maxlength := 0
	minlength := INT_MAX
	variable := false

	offset := READPLUSOFFSET(P, bptr) // Offset for error messages
	pptrptr^ += SIZEOFFSET

	for {
		branchlength, branchminlength: int
		pptrptr^ += 1
		branchlength = get_branchlength(pptrptr, &branchminlength, errcodeptr, lcptr, recurses, cb)
		if branchlength < 0 {
			if errcodeptr^ == 0 do errcodeptr^ = ERR25
			if cb.erroroffset == ~uint(0) do cb.erroroffset = offset
			return false
		}
		if branchlength != branchminlength do variable = true
		if branchminlength < minlength do minlength = branchminlength
		if branchlength > maxlength do maxlength = branchlength
		if branchlength > cb.max_lookbehind do cb.max_lookbehind = branchlength
		P[bptr] |= u32(branchlength) // never more than 65535
		bptr = pptrptr^
		if P[bptr] != META_ALT do break
	}

	if variable {
		P[gbptr + 1] = u32(minlength)
		if u32(maxlength) > cb.max_varlookbehind {
			errcodeptr^ = ERR100
			cb.erroroffset = offset
			return false
		}
	} else {
		P[gbptr + 1] = LOOKBEHIND_MAX
	}
	P[gbptr + 1] = variable ? u32(minlength) : LOOKBEHIND_MAX
	return true
}

// check_lookbehinds: sets the lengths of every lookbehind from pptr on; for a lookahead it
// stops at its closing ket (retptr)
check_lookbehinds :: proc(pptr_in: int, retptr: ^int, recurses: ^Parsed_Recurse_Check, cb: ^Compile_Block, lcptr: ^int) -> int {
	P := cb.parsed_pattern
	pptr := pptr_in
	errorcode := 0
	nestlevel := 0

	cb.erroroffset = ~uint(0) // PCRE2_UNSET

	for ; P[pptr] != META_END; pptr += 1 {
		if P[pptr] < META_END do continue // Literal

		switch META_CODE(P[pptr]) {
		case:
			return ERR70 // Unrecognized meta code
		case META_ESCAPE:
			if P[pptr] - META_ESCAPE == ESC_P || P[pptr] - META_ESCAPE == ESC_p do pptr += 1
		case META_KET:
			nestlevel -= 1
			if nestlevel < 0 {
				if retptr != nil do retptr^ = pptr
				return 0
			}
		case META_ATOMIC, META_CAPTURE, META_COND_ASSERT, META_LOOKAHEAD, META_LOOKAHEADNOT, META_LOOKAHEAD_NA,
		     META_NOCAPTURE, META_SCRIPT_RUN:
			nestlevel += 1
		case META_ACCEPT, META_ALT, META_ASTERISK, META_ASTERISK_PLUS, META_ASTERISK_QUERY, META_BACKREF,
		     META_CIRCUMFLEX, META_CLASS, META_CLASS_EMPTY, META_CLASS_EMPTY_NOT, META_CLASS_END, META_CLASS_NOT,
		     META_COMMIT, META_DOLLAR, META_DOT, META_FAIL, META_PLUS, META_PLUS_PLUS, META_PLUS_QUERY,
		     META_PRUNE, META_QUERY, META_QUERY_PLUS, META_QUERY_QUERY, META_RANGE_ESCAPED, META_RANGE_LITERAL,
		     META_SKIP, META_THEN:
		case META_RECURSE:
			pptr += SIZEOFFSET
		case META_BACKREF_BYNAME, META_RECURSE_BYNAME:
			pptr += 1 + SIZEOFFSET
		case META_COND_DEFINE:
			pptr += SIZEOFFSET
			nestlevel += 1
		case META_COND_NAME, META_COND_NUMBER, META_COND_RNAME, META_COND_RNUMBER:
			pptr += 1 + SIZEOFFSET
			nestlevel += 1
		case META_COND_VERSION:
			pptr += 3
			nestlevel += 1
		case META_CALLOUT_STRING:
			pptr += 3 + SIZEOFFSET
		case META_BIGVALUE, META_POSIX, META_POSIX_NEG:
			pptr += 1
		case META_MINMAX, META_MINMAX_QUERY, META_MINMAX_PLUS, META_OPTIONS:
			pptr += 2
		case META_CALLOUT_NUMBER:
			pptr += 3
		case META_MARK, META_COMMIT_ARG, META_PRUNE_ARG, META_SKIP_ARG, META_THEN_ARG:
			pptr += 1 + int(P[pptr + 1])
		case META_LOOKBEHIND, META_LOOKBEHINDNOT, META_LOOKBEHIND_NA:
			if !set_lookbehind_lengths(&pptr, &errorcode, lcptr, recurses, cb) do return errorcode
		}
	}
	return 0
}
