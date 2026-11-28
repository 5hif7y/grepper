// pcre2_compile.c (PCRE2 10.43), part 7: pcre2_compile itself. BSD-3-Clause,
// src/pcre2/LICENCE.
package pcre2

import "base:runtime"

// compile: the pattern compiled with the options and context, or nil with the error code
// and the offset of the error in the pattern (pcre2_compile)
compile :: proc(pattern: []u8, options_in: u32, ccontext_in: ^Compile_Context, allocator := context.allocator) -> (re: ^Code, errorcode: int, erroroffset: uint) {
	context.allocator = allocator
	options := options_in
	utf, ucp: bool
	has_lookbehind := false
	cb: Compile_Block
	tables: []u8
	code: int
	codestart: int
	ptr: int
	pptr: int
	length: uint = 1 // Allow for final END opcode
	usedlength: uint
	re_blocksize: uint
	big32count: uint = 0
	parsed_size_needed: uint
	firstcuflags, reqcuflags: u32
	firstcu, reqcu: u32
	setflags: u32 = 0
	skipatstart: int
	limit_heap: u32 = 0xffffffff
	limit_match: u32 = 0xffffffff
	limit_depth: u32 = 0xffffffff
	newline := 0
	bsr := 0
	regexrc: int
	patlen := uint(len(pattern))

	ccontext := ccontext_in
	default_ctx := default_compile_context()
	if ccontext == nil do ccontext = &default_ctx

	errorcode = ERR0
	erroroffset = 0

	// PCRE2_MATCH_INVALID_UTF implies UTF
	if options & PCRE2_MATCH_INVALID_UTF != 0 do options |= PCRE2_UTF

	if options & ~u32(PUBLIC_COMPILE_OPTIONS) != 0 || ccontext.extra_options & ~u32(PUBLIC_COMPILE_EXTRA_OPTIONS) != 0 {
		return nil, ERR17, 0
	}
	if options & PCRE2_LITERAL != 0 &&
	   (options & ~u32(PUBLIC_LITERAL_COMPILE_OPTIONS) != 0 || ccontext.extra_options & ~u32(PUBLIC_LITERAL_COMPILE_EXTRA_OPTIONS) != 0) {
		return nil, ERR92, 0
	}
	if patlen > ccontext.max_pattern_length do return nil, ERR88, 0

	// ------------ Initialize the "static" compile data --------------
	tables = ccontext.tables != nil ? ccontext.tables : default_tables[:]

	workspace := make([]u8, COMPILE_WORK_SIZE)
	defer delete(workspace)
	nests := make([]Nest_Save, COMPILE_WORK_SIZE / size_of(Nest_Save))
	defer delete(nests)
	defer delete(cb.named_groups)

	cb.lcc = tables[lcc_offset:]
	cb.fcc = tables[fcc_offset:]
	cb.cbits = tables[cbits_offset:]
	cb.ctypes = tables[ctypes_offset:]
	cb.assert_depth = 0
	cb.bracount = 0
	cb.cx = ccontext
	cb.dupnames = false
	cb.pattern = pattern
	cb.end_pattern = int(patlen)
	cb.erroroffset = 0
	cb.external_flags = 0
	cb.external_options = options
	cb.had_recurse = false
	cb.lastcapture = 0
	cb.max_lookbehind = 0
	cb.max_varlookbehind = ccontext.max_varlookbehind
	cb.name_entry_size = 0
	cb.name_table = -1
	cb.names_found = 0
	cb.parens_depth = 0
	cb.req_varyopt = 0
	cb.workspace = workspace
	cb.workspace_size = COMPILE_WORK_SIZE
	cb.buf = workspace
	cb.start_code = 0
	cb.nests = nests
	cb.top_backref = 0
	cb.backref_map = 0
	for i in 0 ..< 10 do cb.small_ref_offset[i] = ~uint(0) // PCRE2_UNSET

	// --------------- Start looking at the pattern ---------------
	early: {
		ptr = 0
		skipatstart = 0
		if options & PCRE2_LITERAL == 0 {
			for int(patlen) - skipatstart >= 2 && pattern[skipatstart] == CHAR_LEFT_PARENTHESIS && pattern[skipatstart + 1] == CHAR_ASTERISK {
				i := 0
				for i = 0; i < len(pso_list); i += 1 {
					c, pp: u32
					p := &pso_list[i]
					if int(patlen) - skipatstart - 2 >= int(p.length) && strncmp_c8(pattern, skipatstart + 2, p.name, int(p.length)) == 0 {
						skipatstart += int(p.length) + 2
						switch u32(p.type) {
						case PSO_OPT:
							cb.external_options |= p.value
						case PSO_FLG:
							setflags |= p.value
						case PSO_NL:
							newline = int(p.value)
							setflags |= PCRE2_NL_SET
						case PSO_BSR:
							bsr = int(p.value)
							setflags |= PCRE2_BSR_SET
						case PSO_LIMM, PSO_LIMD, PSO_LIMH:
							c = 0
							pp = u32(skipatstart)
							if !IS_DIGIT(at(pattern, int(pp))) {
								errorcode = ERR60
								ptr += int(pp)
								break early
							}
							for IS_DIGIT(at(pattern, int(pp))) {
								if c > 0xffffffff / 10 - 1 do break // Integer overflow
								c = c * 10 + (u32(pattern[pp]) - CHAR_0)
								pp += 1
							}
							b := at(pattern, int(pp))
							pp += 1
							if b != CHAR_RIGHT_PARENTHESIS {
								errorcode = ERR60
								ptr += int(pp)
								break early
							}
							if u32(p.type) == PSO_LIMH {
								limit_heap = c
							} else if u32(p.type) == PSO_LIMM {
								limit_match = c
							} else {
								limit_depth = c
							}
							skipatstart += int(pp) - skipatstart
						}
						break // Out of the table scan loop
					}
				}
				if i >= len(pso_list) do break // Out of pso loop
			}
		}

		ptr += skipatstart

		// Check UTF
		utf = cb.external_options & PCRE2_UTF != 0
		if utf {
			if options & PCRE2_NEVER_UTF != 0 {
				errorcode = ERR74
				break early
			}
			if options & PCRE2_NO_UTF_CHECK == 0 {
				off: uint
				errorcode = valid_utf(pattern, 0, patlen, &off)
				if errorcode != 0 do return nil, errorcode, off // HAD_ERROR: offset set by valid_utf
			}
		}

		// Check UCP lockout
		ucp = cb.external_options & PCRE2_UCP != 0
		if ucp && cb.external_options & PCRE2_NEVER_UCP != 0 {
			errorcode = ERR75
			break early
		}

		if bsr == 0 do bsr = int(ccontext.bsr_convention)
		if newline == 0 do newline = int(ccontext.newline_convention)
		cb.nltype = NLTYPE_FIXED
		switch newline {
		case PCRE2_NEWLINE_CR:
			cb.nllen = 1
			cb.nl[0] = CHAR_CR
		case PCRE2_NEWLINE_LF:
			cb.nllen = 1
			cb.nl[0] = CHAR_NL
		case PCRE2_NEWLINE_NUL:
			cb.nllen = 1
			cb.nl[0] = CHAR_NUL
		case PCRE2_NEWLINE_CRLF:
			cb.nllen = 2
			cb.nl[0] = CHAR_CR
			cb.nl[1] = CHAR_NL
		case PCRE2_NEWLINE_ANY:
			cb.nltype = NLTYPE_ANY
		case PCRE2_NEWLINE_ANYCRLF:
			cb.nltype = NLTYPE_ANYCRLF
		case:
			errorcode = ERR56
			break early
		}

		// the parsed pattern: the pattern's length plus one, plus four for MATCH_WORD or
		// MATCH_LINE, five per character with auto callouts
		parsed_size_needed = patlen - uint(skipatstart) + big32count
		if ccontext.extra_options & (PCRE2_EXTRA_MATCH_WORD | PCRE2_EXTRA_MATCH_LINE) != 0 do parsed_size_needed += 4
		if options & PCRE2_AUTO_CALLOUT != 0 do parsed_size_needed = (parsed_size_needed + 1) * 5
		parsed_len := parsed_size_needed + 1
		if parsed_size_needed < PARSED_PATTERN_DEFAULT_SIZE do parsed_len = PARSED_PATTERN_DEFAULT_SIZE
		cb.parsed_pattern = make([]u32, parsed_len)
		cb.parsed_pattern_end = int(parsed_size_needed + 1)
		defer delete(cb.parsed_pattern)

		cb_error: {
			// Do the parsing scan
			errorcode = parse_regex(ptr, cb.external_options, &has_lookbehind, &cb)
			if errorcode != 0 do break cb_error

			// the lengths of the lookbehinds
			if has_lookbehind {
				loopcount := 0
				gisize := 2 * (int(cb.bracount) + 1)
				if gisize < GROUPINFO_DEFAULT_SIZE do gisize = GROUPINFO_DEFAULT_SIZE
				cb.groupinfo = make([]u32, gisize)
				errorcode = check_lookbehinds(0, nil, nil, &cb, &loopcount)
				if errorcode != 0 do break cb_error
			}
			defer delete(cb.groupinfo)

			// the lengths pass
			cb.erroroffset = patlen // For any subsequent errors that do not set it
			pptr = 0
			code = 0
			cb.buf[code] = OP_BRA
			compile_regex(cb.external_options, ccontext.extra_options, &code, &pptr, &errorcode, 0, &firstcu, &firstcuflags,
				&reqcu, &reqcuflags, nil, &cb, &length)
			if errorcode != 0 do break cb_error

			if length > MAX_PATTERN_SIZE {
				errorcode = ERR20
				break cb_error
			}

			// the block: the name table, then the code
			names_size := uint(cb.names_found) * uint(cb.name_entry_size)
			re_blocksize = SIZEOF_REAL_CODE + length + names_size
			re = new(Code)
			re.block = make([]u8, length + names_size)
			re.tables = tables
			re.blocksize = re_blocksize
			re.compile_options = options
			re.overall_options = cb.external_options
			re.extra_options = ccontext.extra_options
			re.flags = PCRE2_MODE8 | cb.external_flags | setflags
			re.limit_heap = limit_heap
			re.limit_match = limit_match
			re.limit_depth = limit_depth
			re.first_codeunit = 0
			re.last_codeunit = 0
			re.bsr_convention = u16(bsr)
			re.newline_convention = u16(newline)
			re.max_lookbehind = 0
			re.minlength = 0
			re.top_bracket = 0
			re.top_backref = 0
			re.name_entry_size = cb.name_entry_size
			re.name_count = cb.names_found

			codestart = int(names_size)

			cb.buf = re.block
			cb.parens_depth = 0
			cb.assert_depth = 0
			cb.lastcapture = 0
			cb.name_table = 0
			cb.start_code = codestart
			cb.req_varyopt = 0
			cb.had_accept = false
			cb.had_pruneorskip = false

			for i in 0 ..< int(cb.names_found) {
				ng := &cb.named_groups[i]
				add_name_to_table(&cb, ng.name, int(ng.length), ng.number, u32(i))
			}

			// the real compile
			pptr = 0
			code = codestart
			cb.buf[code] = OP_BRA
			regexrc = compile_regex(re.overall_options, ccontext.extra_options, &code, &pptr, &errorcode, 0, &firstcu, &firstcuflags,
				&reqcu, &reqcuflags, nil, &cb, nil)
			// on an error the C's codeptr is not updated, so its OP_END and usedlength check
			// cannot change the error
			if errorcode != 0 do break cb_error
			if regexrc < 0 do re.flags |= PCRE2_MATCH_EMPTY
			re.top_bracket = u16(cb.bracount)
			re.top_backref = u16(cb.top_backref)
			re.max_lookbehind = u16(cb.max_lookbehind)

			if cb.had_accept {
				reqcu = 0 // Must disable after (*ACCEPT)
				reqcuflags = REQ_NONE
				re.flags |= PCRE2_HASACCEPT // Disables minimum length
			}

			cb.buf[code] = OP_END
			code += 1
			usedlength = uint(code - codestart)
			if usedlength > length {
				errorcode = ERR23
				break cb_error
			}
			re.blocksize -= length - usedlength
			re.code = re.block[codestart:codestart + int(usedlength)]
			C := re.code

			// recursion calls: group numbers into offsets, with a small cache
			if errorcode == 0 && cb.had_recurse {
				Recurse_Cache :: struct {
					group:       int,
					groupnumber: int,
				}
				ccount := 0
				start := RSCAN_CACHE_SIZE
				rc: [RSCAN_CACHE_SIZE]Recurse_Cache
				for rcode := find_recurse(C, 0, utf); rcode >= 0; rcode = find_recurse(C, rcode + 1 + LINK_SIZE, utf) {
					rgroup: int
					groupnumber := int(GET(C, rcode + 1))
					if groupnumber == 0 {
						rgroup = 0
					} else {
						search_from := 0
						rgroup = -1
						p := start
						for i := 0; i < ccount; i += 1 {
							if groupnumber == rc[p].groupnumber {
								rgroup = rc[p].group
								break
							}
							if groupnumber > rc[p].groupnumber do search_from = rc[p].group
							p = (p + 1) & 7
						}
						if rgroup < 0 {
							rgroup = find_bracket(C, search_from, utf, groupnumber)
							if rgroup < 0 {
								errorcode = ERR53
								break
							}
							start -= 1
							if start < 0 do start = RSCAN_CACHE_SIZE - 1
							rc[start].groupnumber = groupnumber
							rc[start].group = rgroup
							if ccount < RSCAN_CACHE_SIZE do ccount += 1
						}
					}
					PUT(C, rcode + 1, u32(rgroup))
				}
			}

			// auto-possessify single character iterators
			if errorcode == 0 && re.overall_options & PCRE2_NO_AUTO_POSSESS == 0 {
				if auto_possessify(C, 0, &cb) != 0 do errorcode = ERR80
			}

			if errorcode != 0 do break cb_error

			// anchoring
			if re.overall_options & PCRE2_ANCHORED == 0 && is_anchored(C, 0, 0, &cb, 0, false) do re.overall_options |= PCRE2_ANCHORED

			// the first and required code units, then the study
			if re.overall_options & PCRE2_NO_START_OPTIMIZE == 0 {
				minminlength := 0

				if firstcuflags >= REQ_NONE do firstcu = find_firstassertedcu(C, 0, &firstcuflags, 0)

				if firstcuflags < REQ_NONE {
					re.first_codeunit = firstcu
					re.flags |= PCRE2_FIRSTSET
					minminlength += 1
					if firstcuflags & REQ_CASELESS != 0 {
						if firstcu < 128 || (!utf && !ucp && firstcu < 255) {
							if u32(cb.fcc[firstcu]) != firstcu do re.flags |= PCRE2_FIRSTCASELESS
						} else if ucp && !utf && ucd_othercase(firstcu) != firstcu {
							re.flags |= PCRE2_FIRSTCASELESS
						}
					}
				} else if re.overall_options & PCRE2_ANCHORED == 0 && is_startline(C, 0, 0, &cb, 0, false) {
					re.flags |= PCRE2_STARTLINE
				}

				if reqcuflags < REQ_NONE {
					if re.overall_options & PCRE2_UTF == 0 || firstcuflags >= REQ_NONE || firstcu & 0x80 == 0 || reqcu & 0x80 == 0 {
						minminlength += 1
					}
					if re.overall_options & PCRE2_ANCHORED == 0 || reqcuflags & REQ_VARY != 0 {
						re.last_codeunit = reqcu
						re.flags |= PCRE2_LASTSET
						if reqcuflags & REQ_CASELESS != 0 {
							if reqcu < 128 || (!utf && !ucp && reqcu < 255) {
								if u32(cb.fcc[reqcu]) != reqcu do re.flags |= PCRE2_LASTCASELESS
							} else if ucp && !utf && ucd_othercase(reqcu) != reqcu {
								re.flags |= PCRE2_LASTCASELESS
							}
						}
					}
				}

				if study(re) != 0 {
					errorcode = ERR31
					break cb_error
				}
				if re.flags & PCRE2_FIRSTMAPSET != 0 && minminlength == 0 do minminlength = 1
				if int(re.minlength) < minminlength do re.minlength = u16(minminlength)
			}
			return re, 0, 0
		}
		// HAD_CB_ERROR
		ptr = int(cb.erroroffset)
	}
	// HAD_EARLY_ERROR
	code_free(re)
	return nil, errorcode, uint(ptr)
}

// the pattern code unit at i, or 0 past the end (the C reads a zero-terminated copy or the
// unit after the given length here)
@(private)
at :: #force_inline proc(p: []u8, i: int) -> u32 {
	return i < len(p) ? u32(p[i]) : 0
}

// get_error_message: the text for an error code (pcre2_error.c), positive for compile
// errors and negative for match errors, as pcre2_get_error_message gives it
get_error_message :: proc(enumber: int) -> string {
	if enumber >= COMPILE_ERROR_BASE {
		n := enumber - COMPILE_ERROR_BASE
		if n < len(compile_error_texts) do return compile_error_texts[n]
	} else if enumber < 0 {
		n := -enumber
		if n < len(match_error_texts) do return match_error_texts[n]
	}
	return "" // the C returns PCRE2_ERROR_BADDATA
}

@(private)
_unused_runtime :: runtime.Allocator_Error
