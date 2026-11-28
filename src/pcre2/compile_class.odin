// pcre2_compile.c (PCRE2 10.43), part 3: first_significant_code, the "add to class" group
// and find_dupname_details. BSD-3-Clause, src/pcre2/LICENCE.
package pcre2

// first_significant_code: skips what does not influence a fixed first character or an
// anchor, from code[at]
first_significant_code :: proc(code: []u8, at: int, skipassert: bool) -> int {
	c := at
	for {
		switch u32(code[c]) {
		case OP_ASSERT_NOT, OP_ASSERTBACK, OP_ASSERTBACK_NOT, OP_ASSERTBACK_NA:
			if !skipassert do return c
			for {
				c += int(GET(code, c + 1))
				if code[c] != OP_ALT do break
			}
			c += int(OP_lengths[code[c]])
		case OP_WORD_BOUNDARY, OP_NOT_WORD_BOUNDARY, OP_UCP_WORD_BOUNDARY, OP_NOT_UCP_WORD_BOUNDARY:
			if !skipassert do return c
			c += int(OP_lengths[code[c]])
		case OP_CALLOUT, OP_CREF, OP_DNCREF, OP_RREF, OP_DNRREF, OP_FALSE, OP_TRUE:
			c += int(OP_lengths[code[c]])
		case OP_CALLOUT_STR:
			c += int(GET(code, c + 1 + 2 * LINK_SIZE))
		case OP_SKIPZERO:
			c += 2 + int(GET(code, c + 2)) + LINK_SIZE
		case OP_COND, OP_SCOND:
			if code[c + 1 + LINK_SIZE] != OP_FALSE || code[c + int(GET(code, c + 1))] != OP_KET do return c
			c += int(GET(code, c + 1)) + 1 + LINK_SIZE
		case OP_MARK, OP_COMMIT_ARG, OP_PRUNE_ARG, OP_SKIP_ARG, OP_THEN_ARG:
			c += int(code[c + 1]) + int(OP_lengths[code[c]])
		case:
			return c
		}
	}
}

// get_othercase_range: the next range of other-case characters in [cptr^, d]. -1 when no
// more, 0 for a range (ocptr..odptr), >0 the CASESET offset of a character with several
// other cases (ocptr is that character)
get_othercase_range :: proc(cptr: ^u32, d: u32, ocptr, odptr: ^u32, restricted: bool) -> int {
	c, othercase, next: u32
	co: u32

	for c = cptr^; c <= d; c += 1 {
		co = ucd_caseset(c)
		if co != 0 && (!restricted || ucd_caseless_sets[co] > 127) {
			ocptr^ = c // Character that has the set
			c += 1
			cptr^ = c // Rest of input range
			return int(co)
		}
		othercase = ucd_othercase(c)
		if othercase != c do break
	}
	if c > d do return -1 // Reached end of range

	ocptr^ = othercase
	next = othercase + 1
	for c += 1; c <= d; c += 1 {
		co = ucd_caseset(c)
		if co != 0 || ucd_othercase(c) != next do break
		next += 1
	}
	odptr^ = next - 1 // End of othercase range
	cptr^ = c // Rest of input range
	return 0
}

// add_to_class_internal: a character or range into classbits (< 256) or the XCLASS data at
// cb.buf[uchardptr^]. Returns the number of < 256 characters added
add_to_class_internal :: proc(classbits: []u8, uchardptr: ^int, options_in, xoptions: u32, cb: ^Compile_Block, start_in, end_in: u32) -> u32 {
	options := options_in
	start := start_in
	end := end_in
	c: u32
	classbits_end := end <= 0xff ? end : 0xff
	n8: u32 = 0

	if options & PCRE2_CASELESS != 0 {
		if options & (PCRE2_UTF | PCRE2_UCP) != 0 {
			rc: int
			oc, od: u32
			options &~= PCRE2_CASELESS // Remove for recursive calls
			c = start
			for {
				rc = get_othercase_range(&c, end, &oc, &od, xoptions & PCRE2_EXTRA_CASELESS_RESTRICT != 0)
				if rc < 0 do break
				if rc > 0 {
					n8 += add_list_to_class_internal(classbits, uchardptr, options, xoptions, cb, ucd_caseless_sets[rc:], oc)
				} else if oc >= cb.class_range_start && od <= cb.class_range_end {
					continue
				} else if oc < start && od >= start - 1 {
					start = oc // Extend downwards
				} else if od > end && oc <= end + 1 {
					end = od // Extend upwards
					if end > classbits_end do classbits_end = end <= 0xff ? end : 0xff
				} else {
					n8 += add_to_class_internal(classbits, uchardptr, options, xoptions, cb, oc, od)
				}
			}
		} else {
			for c = start; c <= classbits_end; c += 1 {
				SETBIT(classbits, u32(cb.fcc[c]))
				n8 += 1
			}
		}
	}

	if options & PCRE2_UTF == 0 && end > MAX_NON_UTF_CHAR do end = MAX_NON_UTF_CHAR
	if start > cb.class_range_start && end < cb.class_range_end do return n8

	for c = start; c <= classbits_end; c += 1 {
		SETBIT(classbits, c)
		n8 += 1
	}

	if start <= 0xff do start = 0xff + 1
	if end >= start {
		u := uchardptr^
		b := cb.buf
		if options & PCRE2_UTF != 0 {
			if start < end {
				b[u] = XCL_RANGE
				u += 1
				u += ord2utf(start, b, u)
				u += ord2utf(end, b, u)
			} else if start == end {
				b[u] = XCL_SINGLE
				u += 1
				u += ord2utf(start, b, u)
			}
		}
		uchardptr^ = u
	}
	return n8
}

// add_list_to_class_internal: a NOTACHAR-terminated list of case-equivalent characters,
// omitting except
add_list_to_class_internal :: proc(classbits: []u8, uchardptr: ^int, options, xoptions: u32, cb: ^Compile_Block, p: []u32, except: u32) -> u32 {
	n8: u32 = 0
	i := 0
	for p[i] < NOTACHAR {
		n := 0
		if p[i] != except {
			for p[i + n + 1] == p[i] + u32(n) + 1 do n += 1
			n8 += add_to_class_internal(classbits, uchardptr, options, xoptions, cb, p[i], p[i + n])
		}
		i += n + 1
	}
	return n8
}

add_to_class :: proc(classbits: []u8, uchardptr: ^int, options, xoptions: u32, cb: ^Compile_Block, start, end: u32) -> u32 {
	cb.class_range_start = start
	cb.class_range_end = end
	return add_to_class_internal(classbits, uchardptr, options, xoptions, cb, start, end)
}

// add_list_to_class: a list of horizontal or vertical white space, in order
add_list_to_class :: proc(classbits: []u8, uchardptr: ^int, options, xoptions: u32, cb: ^Compile_Block, p: []u32, except: u32) -> u32 {
	n8: u32 = 0
	i := 0
	for p[i] < NOTACHAR {
		n := 0
		if p[i] != except {
			for p[i + n + 1] == p[i] + u32(n) + 1 do n += 1
			cb.class_range_start = p[i]
			cb.class_range_end = p[i + n]
			n8 += add_to_class_internal(classbits, uchardptr, options, xoptions, cb, p[i], p[i + n])
		}
		i += n + 1
	}
	return n8
}

// add_not_list_to_class: the complement of such a list
add_not_list_to_class :: proc(classbits: []u8, uchardptr: ^int, options, xoptions: u32, cb: ^Compile_Block, p: []u32) -> u32 {
	utf := options & PCRE2_UTF != 0
	n8: u32 = 0
	i := 0
	if p[0] > 0 do n8 += add_to_class(classbits, uchardptr, options, xoptions, cb, 0, p[0] - 1)
	for p[i] < NOTACHAR {
		for p[i + 1] == p[i] + 1 do i += 1
		n8 += add_to_class(classbits, uchardptr, options, xoptions, cb, p[i] + 1, p[i + 1] == NOTACHAR ? (utf ? 0x10ffff : 0xffffffff) : p[i + 1] - 1)
		i += 1
	}
	return n8
}

// find_dupname_details: the index of a duplicated name in the name table (in cb.buf at
// cb.name_table) and the number of its entries
find_dupname_details :: proc(name: int, length: u32, indexptr, countptr: ^int, errorcodeptr: ^int, cb: ^Compile_Block) -> bool {
	i: u32
	groupnumber: u32
	count: int
	t := cb.buf
	pat := cb.pattern
	slot := cb.name_table

	for i = 0; i < u32(cb.names_found); i += 1 {
		if strncmp(pat, name, t, slot + IMM2_SIZE, int(length)) == 0 && t[slot + IMM2_SIZE + int(length)] == 0 do break
		slot += int(cb.name_entry_size)
	}

	if i >= u32(cb.names_found) {
		errorcodeptr^ = ERR53
		cb.erroroffset = uint(name)
		return false
	}

	indexptr^ = int(i)
	count = 0
	for {
		count += 1
		groupnumber = GET2(t, slot)
		cb.backref_map |= groupnumber < 32 ? (1 << groupnumber) : 1
		if groupnumber > cb.top_backref do cb.top_backref = groupnumber
		i += 1
		if i >= u32(cb.names_found) do break
		slot += int(cb.name_entry_size)
		if strncmp(pat, name, t, slot + IMM2_SIZE, int(length)) != 0 || t[slot + IMM2_SIZE + int(length)] != 0 do break
	}
	countptr^ = count
	return true
}
