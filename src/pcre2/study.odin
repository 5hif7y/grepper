// pcre2_study.c (PCRE2 10.43): the minimum subject length and the bitmap of starting code
// units of a compiled pattern. BSD-3-Clause, src/pcre2/LICENCE.
package pcre2

MAX_CACHE_BACKREF :: 128

SSB_FAIL :: 0
SSB_DONE :: 1
SSB_CONTINUE :: 2
SSB_UNKNOWN :: 3
SSB_TOODEEP :: 4

UINT16_MAX :: 65535

SET_BIT :: #force_inline proc "contextless" (re: ^Code, c: u32) { re.start_bitmap[c / 8] |= u8(1 << (c & 7)) }

Recurse_Check :: struct {
	prev:  ^Recurse_Check,
	group: int,
}

// find_minlength: the minimum subject length for the group at code[c] (in characters in
// UTF mode); -1 for \C in UTF-8 mode, (*ACCEPT) or too complicated, -2 for a missing
// capturing bracket, -3 for an opcode not listed
find_minlength :: proc(re: ^Code, c_in: int, startcode: int, utf: bool, recurses: ^Recurse_Check, countptr: ^int, backref_cache: []int) -> int {
	code := re.code
	cstart := c_in
	length := -1
	branchlength := 0
	prev_cap_recno := -1
	prev_cap_d := 0
	prev_recurse_recno := -1
	prev_recurse_d := 0
	once_fudge := 0
	had_recurse := false
	dupcapused := re.flags & PCRE2_DUPCAPUSED != 0
	nextbranch := cstart + int(GET(code, cstart + 1))
	cc := cstart + 1 + LINK_SIZE
	this_recurse: Recurse_Check

	if u32(code[cstart]) >= OP_SBRA && u32(code[cstart]) <= OP_SCOND do return 0
	if code[cstart] == OP_CBRA || code[cstart] == OP_CBRAPOS do cc += IMM2_SIZE

	cnt := countptr^
	countptr^ += 1
	if cnt > 1000 do return -1

	// the min/back-reference length shared by OP_REF and OP_DNREF (REPEAT_BACK_REFERENCE)
	repeat_back_reference :: proc(code: []u8, cc: ^int, d: int, branchlength: ^int) {
		min: int
		switch u32(code[cc^]) {
		case OP_CRSTAR, OP_CRMINSTAR, OP_CRQUERY, OP_CRMINQUERY, OP_CRPOSSTAR, OP_CRPOSQUERY:
			min = 0
			cc^ += 1
		case OP_CRPLUS, OP_CRMINPLUS, OP_CRPOSPLUS:
			min = 1
			cc^ += 1
		case OP_CRRANGE, OP_CRMINRANGE, OP_CRPOSRANGE:
			min = int(GET2(code, cc^ + 1))
			cc^ += 1 + 2 * IMM2_SIZE
		case:
			min = 1
		}
		if (d > 0 && INT_MAX / d < min) || UINT16_MAX - branchlength^ < min * d {
			branchlength^ = UINT16_MAX
		} else {
			branchlength^ += min * d
		}
	}

	// the length of a referenced group at code[cs], with recursion checks
	ref_length :: proc(re: ^Code, cc: int, cs: int, startcode: int, utf: bool, recurses: ^Recurse_Check, this_recurse: ^Recurse_Check,
		countptr: ^int, backref_cache: []int, had_recurse: ^bool) -> int {
		code := re.code
		ce := cs
		for {
			ce += int(GET(code, ce + 1))
			if code[ce] != OP_ALT do break
		}
		if cc > cs && cc < ce { // Simple recursion
			had_recurse^ = true
			return 0
		}
		for r := recurses; r != nil; r = r.prev {
			if r.group == cs { // Mutual recursion
				had_recurse^ = true
				return 0
			}
		}
		this_recurse.prev = recurses
		this_recurse.group = cs
		return find_minlength(re, cs, startcode, utf, this_recurse, countptr, backref_cache)
	}

	for {
		d, recno: int
		cs, ce: int

		if branchlength >= UINT16_MAX {
			branchlength = UINT16_MAX
			cc = nextbranch
		}

		op := u32(code[cc])
		switch op {
		case OP_COND, OP_SCOND:
			cs = cc + int(GET(code, cc + 1))
			if code[cs] != OP_ALT {
				cc = cs + 1 + LINK_SIZE
				break
			}
			// PROCESS_NON_CAPTURE
			d = find_minlength(re, cc, startcode, utf, recurses, countptr, backref_cache)
			if d < 0 do return d
			branchlength += d
			for {
				cc += int(GET(code, cc + 1))
				if code[cc] != OP_ALT do break
			}
			cc += 1 + LINK_SIZE

		case OP_BRA, OP_ONCE, OP_SCRIPT_RUN, OP_SBRA, OP_BRAPOS, OP_SBRAPOS:
			if op == OP_BRA && code[cc + 1 + LINK_SIZE] == OP_RECURSE && code[cc + 2 * (1 + LINK_SIZE)] == OP_KET {
				once_fudge = 1 + LINK_SIZE
				cc += 1 + LINK_SIZE
				break
			}
			d = find_minlength(re, cc, startcode, utf, recurses, countptr, backref_cache)
			if d < 0 do return d
			branchlength += d
			for {
				cc += int(GET(code, cc + 1))
				if code[cc] != OP_ALT do break
			}
			cc += 1 + LINK_SIZE

		case OP_CBRA, OP_SCBRA, OP_CBRAPOS, OP_SCBRAPOS:
			recno = int(GET2(code, cc + 1 + LINK_SIZE))
			if dupcapused || recno != prev_cap_recno {
				prev_cap_recno = recno
				prev_cap_d = find_minlength(re, cc, startcode, utf, recurses, countptr, backref_cache)
				if prev_cap_d < 0 do return prev_cap_d
			}
			branchlength += prev_cap_d
			for {
				cc += int(GET(code, cc + 1))
				if code[cc] != OP_ALT do break
			}
			cc += 1 + LINK_SIZE

		case OP_ACCEPT, OP_ASSERT_ACCEPT:
			return -1

		case OP_ALT, OP_KET, OP_KETRMAX, OP_KETRMIN, OP_KETRPOS, OP_END:
			if length < 0 || (!had_recurse && branchlength < length) do length = branchlength
			if op != OP_ALT || length == 0 do return length
			nextbranch = cc + int(GET(code, cc + 1))
			cc += 1 + LINK_SIZE
			branchlength = 0
			had_recurse = false

		case OP_ASSERT, OP_ASSERT_NOT, OP_ASSERTBACK, OP_ASSERTBACK_NOT, OP_ASSERT_NA, OP_ASSERTBACK_NA:
			for {
				cc += int(GET(code, cc + 1))
				if code[cc] != OP_ALT do break
			}
			cc += int(OP_lengths[code[cc]])

		case OP_REVERSE, OP_VREVERSE, OP_CREF, OP_DNCREF, OP_RREF, OP_DNRREF, OP_FALSE, OP_TRUE, OP_CALLOUT,
		     OP_SOD, OP_SOM, OP_EOD, OP_EODN, OP_CIRC, OP_CIRCM, OP_DOLL, OP_DOLLM, OP_NOT_WORD_BOUNDARY,
		     OP_WORD_BOUNDARY, OP_NOT_UCP_WORD_BOUNDARY, OP_UCP_WORD_BOUNDARY:
			cc += int(OP_lengths[code[cc]])

		case OP_CALLOUT_STR:
			cc += int(GET(code, cc + 1 + 2 * LINK_SIZE))

		case OP_BRAZERO, OP_BRAMINZERO, OP_BRAPOSZERO, OP_SKIPZERO:
			cc += int(OP_lengths[code[cc]])
			for {
				cc += int(GET(code, cc + 1))
				if code[cc] != OP_ALT do break
			}
			cc += 1 + LINK_SIZE

		case OP_CHAR, OP_CHARI, OP_NOT, OP_NOTI, OP_PLUS, OP_PLUSI, OP_MINPLUS, OP_MINPLUSI, OP_POSPLUS, OP_POSPLUSI,
		     OP_NOTPLUS, OP_NOTPLUSI, OP_NOTMINPLUS, OP_NOTMINPLUSI, OP_NOTPOSPLUS, OP_NOTPOSPLUSI:
			branchlength += 1
			cc += 2
			if utf && HAS_EXTRALEN(u32(code[cc - 1])) do cc += int(GET_EXTRALEN(u32(code[cc - 1])))

		case OP_TYPEPLUS, OP_TYPEMINPLUS, OP_TYPEPOSPLUS:
			branchlength += 1
			cc += (code[cc + 1] == OP_PROP || code[cc + 1] == OP_NOTPROP) ? 4 : 2

		case OP_EXACT, OP_EXACTI, OP_NOTEXACT, OP_NOTEXACTI:
			branchlength += int(GET2(code, cc + 1))
			cc += 2 + IMM2_SIZE
			if utf && HAS_EXTRALEN(u32(code[cc - 1])) do cc += int(GET_EXTRALEN(u32(code[cc - 1])))

		case OP_TYPEEXACT:
			branchlength += int(GET2(code, cc + 1))
			cc += 2 + IMM2_SIZE + ((code[cc + 1 + IMM2_SIZE] == OP_PROP || code[cc + 1 + IMM2_SIZE] == OP_NOTPROP) ? 2 : 0)

		case OP_PROP, OP_NOTPROP, OP_NOT_DIGIT, OP_DIGIT, OP_NOT_WHITESPACE, OP_WHITESPACE, OP_NOT_WORDCHAR,
		     OP_WORDCHAR, OP_ANY, OP_ALLANY, OP_EXTUNI, OP_HSPACE, OP_NOT_HSPACE, OP_VSPACE, OP_NOT_VSPACE:
			if op == OP_PROP || op == OP_NOTPROP do cc += 2
			branchlength += 1
			cc += 1

		case OP_ANYNL:
			branchlength += 1
			cc += 1

		case OP_ANYBYTE:
			if utf do return -1
			branchlength += 1
			cc += 1

		case OP_TYPESTAR, OP_TYPEMINSTAR, OP_TYPEQUERY, OP_TYPEMINQUERY, OP_TYPEPOSSTAR, OP_TYPEPOSQUERY:
			if code[cc + 1] == OP_PROP || code[cc + 1] == OP_NOTPROP do cc += 2
			cc += int(OP_lengths[op])

		case OP_TYPEUPTO, OP_TYPEMINUPTO, OP_TYPEPOSUPTO:
			if code[cc + 1 + IMM2_SIZE] == OP_PROP || code[cc + 1 + IMM2_SIZE] == OP_NOTPROP do cc += 2
			cc += int(OP_lengths[op])

		case OP_CLASS, OP_NCLASS, OP_XCLASS:
			if op == OP_XCLASS {
				cc += int(GET(code, cc + 1))
			} else {
				cc += int(OP_lengths[OP_CLASS])
			}
			switch u32(code[cc]) {
			case OP_CRPLUS, OP_CRMINPLUS, OP_CRPOSPLUS:
				branchlength += 1
				cc += 1
			case OP_CRSTAR, OP_CRMINSTAR, OP_CRQUERY, OP_CRMINQUERY, OP_CRPOSSTAR, OP_CRPOSQUERY:
				cc += 1
			case OP_CRRANGE, OP_CRMINRANGE, OP_CRPOSRANGE:
				branchlength += int(GET2(code, cc + 1))
				cc += 1 + 2 * IMM2_SIZE
			case:
				branchlength += 1
			}

		case OP_DNREF, OP_DNREFI:
			if !dupcapused && re.overall_options & PCRE2_MATCH_UNSET_BACKREF == 0 {
				count := int(GET2(code, cc + 1 + IMM2_SIZE))
				slot := int(GET2(code, cc + 1)) * int(re.name_entry_size)
				d = INT_MAX
				for count > 0 {
					count -= 1
					dd: int
					recno = int(GET2(re.block, slot))
					if recno <= backref_cache[0] && backref_cache[recno] >= 0 {
						dd = backref_cache[recno]
					} else {
						cs = find_bracket(code, startcode, utf, recno)
						if cs < 0 do return -2
						ce = cs
						for {
							ce += int(GET(code, ce + 1))
							if code[ce] != OP_ALT do break
						}
						dd = 0
						if !dupcapused || find_bracket(code, ce, utf, recno) < 0 {
							dd = ref_length(re, cc, cs, startcode, utf, recurses, &this_recurse, countptr, backref_cache, &had_recurse)
							if dd < 0 do return dd
						}
						backref_cache[recno] = dd
						for i := backref_cache[0] + 1; i < recno; i += 1 do backref_cache[i] = -1
						backref_cache[0] = recno
					}
					if dd < d do d = dd
					if d <= 0 do break // No point looking at any more
					slot += int(re.name_entry_size)
				}
			} else {
				d = 0
			}
			cc += 1 + 2 * IMM2_SIZE
			repeat_back_reference(code, &cc, d, &branchlength)

		case OP_REF, OP_REFI:
			recno = int(GET2(code, cc + 1))
			if recno <= backref_cache[0] && backref_cache[recno] >= 0 {
				d = backref_cache[recno]
			} else {
				d = 0
				if re.overall_options & PCRE2_MATCH_UNSET_BACKREF == 0 {
					cs = find_bracket(code, startcode, utf, recno)
					if cs < 0 do return -2
					ce = cs
					for {
						ce += int(GET(code, ce + 1))
						if code[ce] != OP_ALT do break
					}
					if !dupcapused || find_bracket(code, ce, utf, recno) < 0 {
						d = ref_length(re, cc, cs, startcode, utf, recurses, &this_recurse, countptr, backref_cache, &had_recurse)
						if d < 0 do return d
					}
				}
				backref_cache[recno] = d
				for i := backref_cache[0] + 1; i < recno; i += 1 do backref_cache[i] = -1
				backref_cache[0] = recno
			}
			cc += 1 + IMM2_SIZE
			repeat_back_reference(code, &cc, d, &branchlength)

		case OP_RECURSE:
			cs = startcode + int(GET(code, cc + 1))
			ce = cs
			recno = int(GET2(code, cs + 1 + LINK_SIZE))
			if recno == prev_recurse_recno {
				branchlength += prev_recurse_d
			} else {
				for {
					ce += int(GET(code, ce + 1))
					if code[ce] != OP_ALT do break
				}
				if cc > cs && cc < ce { // Simple recursion
					had_recurse = true
				} else {
					mutual := false
					for r := recurses; r != nil; r = r.prev {
						if r.group == cs {
							mutual = true
							break
						}
					}
					if mutual {
						had_recurse = true
					} else {
						this_recurse.prev = recurses
						this_recurse.group = cs
						prev_recurse_d = find_minlength(re, cs, startcode, utf, &this_recurse, countptr, backref_cache)
						if prev_recurse_d < 0 do return prev_recurse_d
						prev_recurse_recno = recno
						branchlength += prev_recurse_d
					}
				}
			}
			cc += 1 + LINK_SIZE + once_fudge
			once_fudge = 0

		case OP_UPTO, OP_UPTOI, OP_NOTUPTO, OP_NOTUPTOI, OP_MINUPTO, OP_MINUPTOI, OP_NOTMINUPTO, OP_NOTMINUPTOI,
		     OP_POSUPTO, OP_POSUPTOI, OP_NOTPOSUPTO, OP_NOTPOSUPTOI, OP_STAR, OP_STARI, OP_NOTSTAR, OP_NOTSTARI,
		     OP_MINSTAR, OP_MINSTARI, OP_NOTMINSTAR, OP_NOTMINSTARI, OP_POSSTAR, OP_POSSTARI, OP_NOTPOSSTAR,
		     OP_NOTPOSSTARI, OP_QUERY, OP_QUERYI, OP_NOTQUERY, OP_NOTQUERYI, OP_MINQUERY, OP_MINQUERYI,
		     OP_NOTMINQUERY, OP_NOTMINQUERYI, OP_POSQUERY, OP_POSQUERYI, OP_NOTPOSQUERY, OP_NOTPOSQUERYI:
			cc += int(OP_lengths[op])
			if utf && HAS_EXTRALEN(u32(code[cc - 1])) do cc += int(GET_EXTRALEN(u32(code[cc - 1])))

		case OP_MARK, OP_COMMIT_ARG, OP_PRUNE_ARG, OP_SKIP_ARG, OP_THEN_ARG:
			cc += int(OP_lengths[op]) + int(code[cc + 1])

		case OP_CLOSE, OP_COMMIT, OP_FAIL, OP_PRUNE, OP_SET_SOM, OP_SKIP, OP_THEN:
			cc += int(OP_lengths[op])

		case:
			return -3
		}
	}
}

// set_table_bit: the bit for the first code unit of the character at code[p] (and of its
// other case when caseless); the index after the character
set_table_bit :: proc(re: ^Code, code: []u8, p_in: int, caseless, utf, ucp: bool) -> int {
	p := p_in
	c := u32(code[p])
	SET_BIT(re, c)
	if utf && c >= 0xc0 {
		c = GETUTF8(c, code, p)
		p += utf8_extra(u32(code[p]))
	}
	p += 1
	if caseless {
		if utf || ucp {
			c = ucd_othercase(c)
			if utf {
				buff: [6]u8
				ord2utf(c, buff[:], 0)
				SET_BIT(re, u32(buff[0]))
			} else if c < 256 {
				SET_BIT(re, c)
			}
		} else {
			SET_BIT(re, u32(re.tables[fcc_offset + c]))
		}
	}
	return p
}

set_type_bits :: proc(re: ^Code, cbit_type: int, table_limit: int) {
	for c in 0 ..< table_limit do re.start_bitmap[c] |= re.tables[c + cbits_offset + cbit_type]
	if table_limit == 32 do return
	for c: u32 = 128; c < 256; c += 1 {
		// the C tests cbits_offset + c/8 here, without the type's offset
		if re.tables[cbits_offset + int(c / 8)] & (1 << (c & 7)) != 0 {
			buff: [6]u8
			ord2utf(c, buff[:], 0)
			SET_BIT(re, u32(buff[0]))
		}
	}
}

set_nottype_bits :: proc(re: ^Code, cbit_type: int, table_limit: int) {
	for c in 0 ..< table_limit do re.start_bitmap[c] |= ~re.tables[c + cbits_offset + cbit_type]
	if table_limit != 32 {
		for c in 24 ..< 32 do re.start_bitmap[c] = 0xff
	}
}

@(private)
set_hspace_bits :: proc(re: ^Code, utf: bool) {
	SET_BIT(re, CHAR_HT)
	SET_BIT(re, CHAR_SPACE)
	if utf {
		SET_BIT(re, 0xC2) // For U+00A0
		SET_BIT(re, 0xE1) // For U+1680, U+180E
		SET_BIT(re, 0xE2) // For U+2000 - U+200A, U+202F, U+205F
		SET_BIT(re, 0xE3) // For U+3000
	} else {
		SET_BIT(re, 0xA0)
	}
}

@(private)
set_vspace_bits :: proc(re: ^Code, utf: bool) {
	SET_BIT(re, CHAR_LF)
	SET_BIT(re, CHAR_VT)
	SET_BIT(re, CHAR_FF)
	SET_BIT(re, CHAR_CR)
	if utf {
		SET_BIT(re, 0xC2) // For U+0085 (NEL)
		SET_BIT(re, 0xE2) // For U+2028, U+2029
	} else {
		SET_BIT(re, CHAR_NEL)
	}
}

// set_start_bits: the bitmap of possible starting code units of the expression at code[c]
set_start_bits :: proc(re: ^Code, c_in: int, utf, ucp: bool, depthptr: ^int) -> int {
	code := re.code
	cp := c_in
	c: u32
	yield := SSB_DONE
	table_limit := utf ? 16 : 32

	depthptr^ += 1
	if depthptr^ > 1000 do return SSB_TOODEEP

	for {
		try_next := true
		tcode := cp + 1 + LINK_SIZE
		if code[cp] == OP_CBRA || code[cp] == OP_SCBRA || code[cp] == OP_CBRAPOS || code[cp] == OP_SCBRAPOS do tcode += IMM2_SIZE

		items: for try_next {
			rc: int
			ncode: int
			classmap := -1

			op := u32(code[tcode])
			switch op {
			case:
				return SSB_UNKNOWN

			case OP_ACCEPT, OP_ASSERT_ACCEPT, OP_ALLANY, OP_ANY, OP_ANYBYTE, OP_CIRCM, OP_CLOSE, OP_COMMIT,
			     OP_COMMIT_ARG, OP_COND, OP_CREF, OP_FALSE, OP_TRUE, OP_DNCREF, OP_DNREF, OP_DNREFI, OP_DNRREF,
			     OP_DOLL, OP_DOLLM, OP_END, OP_EOD, OP_EODN, OP_EXTUNI, OP_FAIL, OP_MARK, OP_NOT, OP_NOTEXACT,
			     OP_NOTEXACTI, OP_NOTI, OP_NOTMINPLUS, OP_NOTMINPLUSI, OP_NOTMINQUERY, OP_NOTMINQUERYI,
			     OP_NOTMINSTAR, OP_NOTMINSTARI, OP_NOTMINUPTO, OP_NOTMINUPTOI, OP_NOTPLUS, OP_NOTPLUSI,
			     OP_NOTPOSPLUS, OP_NOTPOSPLUSI, OP_NOTPOSQUERY, OP_NOTPOSQUERYI, OP_NOTPOSSTAR, OP_NOTPOSSTARI,
			     OP_NOTPOSUPTO, OP_NOTPOSUPTOI, OP_NOTPROP, OP_NOTQUERY, OP_NOTQUERYI, OP_NOTSTAR, OP_NOTSTARI,
			     OP_NOTUPTO, OP_NOTUPTOI, OP_NOT_HSPACE, OP_NOT_VSPACE, OP_PRUNE, OP_PRUNE_ARG, OP_RECURSE,
			     OP_REF, OP_REFI, OP_REVERSE, OP_VREVERSE, OP_RREF, OP_SCOND, OP_SET_SOM, OP_SKIP, OP_SKIP_ARG,
			     OP_SOD, OP_SOM, OP_THEN, OP_THEN_ARG:
				return SSB_FAIL

			case OP_CIRC:
				tcode += int(OP_lengths[OP_CIRC])

			case OP_PROP:
				if code[tcode + 1] != PT_CLIST do return SSB_FAIL
				p := int(code[tcode + 2])
				for {
					c = ucd_caseless_sets[p]
					p += 1
					if c >= NOTACHAR do break
					if utf {
						buff: [6]u8
						ord2utf(c, buff[:], 0)
						c = u32(buff[0])
					}
					if c > 0xff do SET_BIT(re, 0xff)
					else do SET_BIT(re, c)
				}
				try_next = false

			case OP_WORD_BOUNDARY, OP_NOT_WORD_BOUNDARY, OP_UCP_WORD_BOUNDARY, OP_NOT_UCP_WORD_BOUNDARY:
				tcode += 1

			case OP_ASSERT, OP_ASSERT_NA, OP_BRA, OP_SBRA, OP_CBRA, OP_SCBRA, OP_BRAPOS, OP_SBRAPOS, OP_CBRAPOS,
			     OP_SCBRAPOS, OP_ONCE, OP_SCRIPT_RUN:
				if op == OP_ASSERT || op == OP_ASSERT_NA {
					ncode = tcode + int(GET(code, tcode + 1))
					for code[ncode] == OP_ALT do ncode += int(GET(code, ncode + 1))
					ncode += 1 + LINK_SIZE

					// skip irrelevant items
					done := false
					for !done {
						switch u32(code[ncode]) {
						case OP_ASSERT, OP_ASSERT_NOT, OP_ASSERTBACK, OP_ASSERTBACK_NOT, OP_ASSERT_NA, OP_ASSERTBACK_NA:
							ncode += int(GET(code, ncode + 1))
							for code[ncode] == OP_ALT do ncode += int(GET(code, ncode + 1))
							ncode += 1 + LINK_SIZE
						case OP_WORD_BOUNDARY, OP_NOT_WORD_BOUNDARY, OP_UCP_WORD_BOUNDARY, OP_NOT_UCP_WORD_BOUNDARY:
							ncode += 1
						case OP_CALLOUT:
							ncode += int(OP_lengths[OP_CALLOUT])
						case OP_CALLOUT_STR:
							ncode += int(GET(code, ncode + 1 + 2 * LINK_SIZE))
						case:
							done = true
						}
					}

					// the next significant item
					nop := u32(code[ncode])
					skip := false
					switch nop {
					case OP_PROP:
						skip = code[ncode + 1] == PT_CLIST
					case OP_ANYNL, OP_CHAR, OP_CHARI, OP_EXACT, OP_EXACTI, OP_HSPACE, OP_MINPLUS, OP_MINPLUSI, OP_PLUS,
					     OP_PLUSI, OP_POSPLUS, OP_POSPLUSI, OP_VSPACE, OP_DIGIT, OP_NOT_DIGIT, OP_WORDCHAR,
					     OP_NOT_WORDCHAR, OP_WHITESPACE, OP_NOT_WHITESPACE:
						skip = true
					}
					if skip {
						tcode = ncode
						continue items // With the following significant opcode
					}
				}
				rc = set_start_bits(re, tcode, utf, ucp, depthptr)
				if rc == SSB_DONE {
					try_next = false
				} else if rc == SSB_CONTINUE {
					for {
						tcode += int(GET(code, tcode + 1))
						if code[tcode] != OP_ALT do break
					}
					tcode += 1 + LINK_SIZE
				} else {
					return rc // FAIL, UNKNOWN, or TOODEEP
				}

			case OP_ALT:
				yield = SSB_CONTINUE
				try_next = false

			case OP_KET, OP_KETRMAX, OP_KETRMIN, OP_KETRPOS:
				return SSB_CONTINUE

			case OP_CALLOUT:
				tcode += int(OP_lengths[OP_CALLOUT])

			case OP_CALLOUT_STR:
				tcode += int(GET(code, tcode + 1 + 2 * LINK_SIZE))

			case OP_ASSERT_NOT, OP_ASSERTBACK, OP_ASSERTBACK_NOT, OP_ASSERTBACK_NA:
				for {
					tcode += int(GET(code, tcode + 1))
					if code[tcode] != OP_ALT do break
				}
				tcode += 1 + LINK_SIZE

			case OP_BRAZERO, OP_BRAMINZERO, OP_BRAPOSZERO:
				tcode += 1
				rc = set_start_bits(re, tcode, utf, ucp, depthptr)
				if rc == SSB_FAIL || rc == SSB_UNKNOWN || rc == SSB_TOODEEP do return rc
				for {
					tcode += int(GET(code, tcode + 1))
					if code[tcode] != OP_ALT do break
				}
				tcode += 1 + LINK_SIZE

			case OP_SKIPZERO:
				tcode += 1
				for {
					tcode += int(GET(code, tcode + 1))
					if code[tcode] != OP_ALT do break
				}
				tcode += 1 + LINK_SIZE

			case OP_STAR, OP_MINSTAR, OP_POSSTAR, OP_QUERY, OP_MINQUERY, OP_POSQUERY:
				tcode = set_table_bit(re, code, tcode + 1, false, utf, ucp)

			case OP_STARI, OP_MINSTARI, OP_POSSTARI, OP_QUERYI, OP_MINQUERYI, OP_POSQUERYI:
				tcode = set_table_bit(re, code, tcode + 1, true, utf, ucp)

			case OP_UPTO, OP_MINUPTO, OP_POSUPTO:
				tcode = set_table_bit(re, code, tcode + 1 + IMM2_SIZE, false, utf, ucp)

			case OP_UPTOI, OP_MINUPTOI, OP_POSUPTOI:
				tcode = set_table_bit(re, code, tcode + 1 + IMM2_SIZE, true, utf, ucp)

			case OP_EXACT, OP_CHAR, OP_PLUS, OP_MINPLUS, OP_POSPLUS:
				if op == OP_EXACT do tcode += IMM2_SIZE
				set_table_bit(re, code, tcode + 1, false, utf, ucp)
				try_next = false

			case OP_EXACTI, OP_CHARI, OP_PLUSI, OP_MINPLUSI, OP_POSPLUSI:
				if op == OP_EXACTI do tcode += IMM2_SIZE
				set_table_bit(re, code, tcode + 1, true, utf, ucp)
				try_next = false

			case OP_HSPACE:
				set_hspace_bits(re, utf)
				try_next = false

			case OP_ANYNL, OP_VSPACE:
				set_vspace_bits(re, utf)
				try_next = false

			case OP_NOT_DIGIT:
				set_nottype_bits(re, cbit_digit, table_limit)
				try_next = false
			case OP_DIGIT:
				set_type_bits(re, cbit_digit, table_limit)
				try_next = false
			case OP_NOT_WHITESPACE:
				set_nottype_bits(re, cbit_space, table_limit)
				try_next = false
			case OP_WHITESPACE:
				set_type_bits(re, cbit_space, table_limit)
				try_next = false
			case OP_NOT_WORDCHAR:
				set_nottype_bits(re, cbit_word, table_limit)
				try_next = false
			case OP_WORDCHAR:
				set_type_bits(re, cbit_word, table_limit)
				try_next = false

			case OP_TYPEPLUS, OP_TYPEMINPLUS, OP_TYPEPOSPLUS:
				tcode += 1

			case OP_TYPEEXACT:
				tcode += 1 + IMM2_SIZE

			case OP_TYPEUPTO, OP_TYPEMINUPTO, OP_TYPEPOSUPTO, OP_TYPESTAR, OP_TYPEMINSTAR, OP_TYPEPOSSTAR,
			     OP_TYPEQUERY, OP_TYPEMINQUERY, OP_TYPEPOSQUERY:
				if op == OP_TYPEUPTO || op == OP_TYPEMINUPTO || op == OP_TYPEPOSUPTO do tcode += IMM2_SIZE
				switch u32(code[tcode + 1]) {
				case OP_HSPACE:
					set_hspace_bits(re, utf)
				case OP_ANYNL, OP_VSPACE:
					set_vspace_bits(re, utf)
				case OP_NOT_DIGIT:
					set_nottype_bits(re, cbit_digit, table_limit)
				case OP_DIGIT:
					set_type_bits(re, cbit_digit, table_limit)
				case OP_NOT_WHITESPACE:
					set_nottype_bits(re, cbit_space, table_limit)
				case OP_WHITESPACE:
					set_type_bits(re, cbit_space, table_limit)
				case OP_NOT_WORDCHAR:
					set_nottype_bits(re, cbit_word, table_limit)
				case OP_WORDCHAR:
					set_type_bits(re, cbit_word, table_limit)
				case: // OP_ANY, OP_ALLANY and the rest
					return SSB_FAIL
				}
				tcode += 2

			case OP_XCLASS, OP_NCLASS, OP_CLASS:
				handle_classmap := false
				if op == OP_XCLASS {
					xclassflags := code[tcode + 1 + LINK_SIZE]
					if xclassflags & XCL_HASPROP != 0 || xclassflags & (XCL_MAP | XCL_NOT) == XCL_NOT do return SSB_FAIL
					classmap = xclassflags & XCL_MAP == 0 ? -1 : tcode + 1 + LINK_SIZE + 1

					if utf && xclassflags & XCL_NOT == 0 {
						b, e: u32
						p := tcode + 1 + LINK_SIZE + 1 + (classmap < 0 ? 0 : 32)
						tcode += int(GET(code, tcode + 1))
						xlist: for {
							t := u32(code[p])
							p += 1
							switch t {
							case XCL_SINGLE:
								b = u32(code[p])
								p += 1
								for code[p] & 0xc0 == 0x80 do p += 1
								re.start_bitmap[b / 8] |= u8(1 << (b & 7))
							case XCL_RANGE:
								b = u32(code[p])
								p += 1
								for code[p] & 0xc0 == 0x80 do p += 1
								e = u32(code[p])
								p += 1
								for code[p] & 0xc0 == 0x80 do p += 1
								for ; b <= e; b += 1 do re.start_bitmap[b / 8] |= u8(1 << (b & 7))
							case XCL_END:
								handle_classmap = true
								break xlist
							case:
								return SSB_UNKNOWN // Internal error, should not occur
							}
						}
					}
				}

				if !handle_classmap {
					if op == OP_XCLASS || op == OP_NCLASS {
						if utf {
							re.start_bitmap[24] |= 0xf0 // Bits for 0xc4 - 0xc8
							for k in 25 ..< 32 do re.start_bitmap[k] = 0xff // Bits for 0xc9 - 0xff
						}
					}
					if code[tcode] == OP_XCLASS {
						tcode += int(GET(code, tcode + 1))
					} else {
						tcode += 1
						classmap = tcode
						tcode += 32
					}
				}

				// HANDLE_CLASSMAP
				if classmap >= 0 {
					if utf {
						for k in 0 ..< 16 do re.start_bitmap[k] |= code[classmap + k]
						for c = 128; c < 256; c += 1 {
							if code[classmap + int(c / 8)] & (1 << (c & 7)) != 0 {
								d := (c >> 6) | 0xc0 // Set bit for this starter
								re.start_bitmap[d / 8] |= u8(1 << (d & 7)) // and then skip on to the
								c = (c & 0xc0) + 0x40 - 1 // next relevant character.
							}
						}
					} else {
						for k in 0 ..< 32 do re.start_bitmap[k] |= code[classmap + k]
					}
				}

				switch u32(code[tcode]) {
				case OP_CRSTAR, OP_CRMINSTAR, OP_CRQUERY, OP_CRMINQUERY, OP_CRPOSSTAR, OP_CRPOSQUERY:
					tcode += 1
				case OP_CRRANGE, OP_CRMINRANGE, OP_CRPOSRANGE:
					if GET2(code, tcode + 1) == 0 do tcode += 1 + 2 * IMM2_SIZE
					else do try_next = false
				case:
					try_next = false
				}
			}
		}

		cp += int(GET(code, cp + 1)) // Advance to next branch
		if code[cp] != OP_ALT do break
	}
	return yield
}

// study: the start bitmap (or a first code unit found from it) and the minimum length.
// 0 normally; 1 unknown opcode in set_start_bits, 2 missing capturing bracket, 3 unknown
// opcode in find_minlength
study :: proc(re: ^Code) -> int {
	count := 0
	utf := re.overall_options & PCRE2_UTF != 0
	ucp := re.overall_options & PCRE2_UCP != 0

	if re.flags & (PCRE2_FIRSTSET | PCRE2_STARTLINE) == 0 {
		depth := 0
		rc := set_start_bits(re, 0, utf, ucp, &depth)
		if rc == SSB_UNKNOWN do return 1

		if rc == SSB_DONE {
			a := -1
			b := -1
			flags: u32 = PCRE2_FIRSTMAPSET
			done: {
				for i := 0; i < 256; i += 8 {
					x := re.start_bitmap[i / 8]
					if x != 0 {
						y := x & (~x + 1) // Least significant bit
						if y != x do break done // More than one bit set
						c := i
						switch x {
						case 1:
						case 2: c += 1
						case 4: c += 2
						case 8: c += 3
						case 16: c += 4
						case 32: c += 5
						case 64: c += 6
						case 128: c += 7
						}
						if utf && c > 127 do break done
						if a < 0 {
							a = c
						} else if b < 0 {
							d := int(re.tables[fcc_offset + c])
							if utf || ucp {
								if ucd_caseset(u32(c)) != 0 do break done // Multiple case set
								if c > 127 do d = int(ucd_othercase(u32(c)))
							}
							if d != a do break done // Not the other case of a
							b = c
						} else {
							break done // More than two characters found
						}
					}
				}
				if a >= 0 && (re.flags & PCRE2_LASTSET == 0 || (re.last_codeunit != u32(a) && (b < 0 || re.last_codeunit != u32(b)))) {
					re.first_codeunit = u32(a)
					flags = PCRE2_FIRSTSET
					if b >= 0 do flags |= PCRE2_FIRSTCASELESS
				}
			}
			re.flags |= flags
		}
	}

	if re.flags & (PCRE2_MATCH_EMPTY | PCRE2_HASACCEPT) == 0 && re.top_backref <= MAX_CACHE_BACKREF {
		backref_cache: [MAX_CACHE_BACKREF + 1]int
		backref_cache[0] = 0 // Highest one that is set
		min := find_minlength(re, 0, 0, utf, nil, &count, backref_cache[:])
		switch min {
		case -1: // \C in UTF mode or over-complex regex
		case -2:
			return 2 // missing capturing bracket
		case -3:
			return 3 // unrecognized opcode
		case:
			re.minlength = min > UINT16_MAX ? UINT16_MAX : u16(min)
		}
	}
	return 0
}
