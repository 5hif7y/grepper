// pcre2_compile.c (PCRE2 10.43), part 5: compile_regex, a sequence of alternatives.
// BSD-3-Clause, src/pcre2/LICENCE.
package pcre2

// compile_regex: on entry the BRA opcode is at cb.buf[codeptr^] and pptrptr^ is past the
// bracket meta; on return pptrptr^ is at the closing META_KET or META_END. Returns 0 on
// error, +1 when the group must match at least one character, -1 when it may match empty.
// The C's stack_guard is never set by ripgrep, so ERR33 cannot occur
compile_regex :: proc(options_in, xoptions_in: u32, codeptr: ^int, pptrptr: ^int, errorcodeptr: ^int, skipunits: u32,
	firstcuptr, firstcuflagsptr, reqcuptr, reqcuflagsptr: ^u32, open_caps_in: ^Open_Capitem,
	cb: ^Compile_Block, lengthptr: ^uint) -> int {
	B := cb.buf
	P := cb.parsed_pattern
	options := options_in
	xoptions := xoptions_in
	code := codeptr^
	last_branch := code
	start_bracket := code
	lookbehind: bool
	capitem: Open_Capitem
	capnumber := 0
	okreturn := 1
	pptr := pptrptr^
	open_caps := open_caps_in
	firstcu, reqcu: u32
	lookbehindlength: u32
	lookbehindminlength: u32
	firstcuflags, reqcuflags: u32
	branchfirstcu, branchreqcu: u32
	branchfirstcuflags, branchreqcuflags: u32
	length: uint

	firstcu = 0
	reqcu = 0
	firstcuflags = REQ_UNSET
	reqcuflags = REQ_UNSET

	length = 2 + 2 * LINK_SIZE + uint(skipunits)

	lookbehind = B[code] == OP_ASSERTBACK || B[code] == OP_ASSERTBACK_NOT || B[code] == OP_ASSERTBACK_NA

	if lookbehind {
		lookbehindlength = META_DATA(P[pptr - 1])
		lookbehindminlength = P[pptr]
		pptr += SIZEOFFSET
	} else {
		lookbehindlength = 0
		lookbehindminlength = 0
	}

	if B[code] == OP_CBRA {
		capnumber = int(GET2(B, code + 1 + LINK_SIZE))
		capitem.number = u16(capnumber)
		capitem.next = open_caps
		capitem.assert_depth = cb.assert_depth
		open_caps = &capitem
	}

	// Offset is set zero to mark that this bracket is still open
	PUT(B, code + 1, 0)
	code += 1 + LINK_SIZE + int(skipunits)

	for {
		branch_return: int

		if lookbehind && lookbehindlength > 0 {
			if lookbehindminlength == LOOKBEHIND_MAX || lookbehindminlength == lookbehindlength {
				B[code] = OP_REVERSE
				code += 1
				PUT2INC(B, &code, 0, lookbehindlength)
				length += 1 + IMM2_SIZE
			} else {
				B[code] = OP_VREVERSE
				code += 1
				PUT2INC(B, &code, 0, lookbehindminlength)
				PUT2INC(B, &code, 0, lookbehindlength)
				length += 1 + 2 * IMM2_SIZE
			}
		}

		branch_return = compile_branch(&options, &xoptions, &code, &pptr, errorcodeptr, &branchfirstcu, &branchfirstcuflags,
			&branchreqcu, &branchreqcuflags, open_caps, cb, lengthptr == nil ? nil : &length)
		if branch_return == 0 do return 0

		if branch_return < 0 do okreturn = -1

		if lengthptr == nil {
			if B[last_branch] != OP_ALT {
				firstcu = branchfirstcu
				firstcuflags = branchfirstcuflags
				reqcu = branchreqcu
				reqcuflags = branchreqcuflags
			} else {
				if firstcuflags != branchfirstcuflags || firstcu != branchfirstcu {
					if firstcuflags < REQ_NONE {
						if reqcuflags >= REQ_NONE {
							reqcu = firstcu
							reqcuflags = firstcuflags
						}
					}
					firstcuflags = REQ_NONE
				}
				if firstcuflags >= REQ_NONE && branchfirstcuflags < REQ_NONE && branchreqcuflags >= REQ_NONE {
					branchreqcu = branchfirstcu
					branchreqcuflags = branchfirstcuflags
				}
				if (reqcuflags & ~u32(REQ_VARY)) != (branchreqcuflags & ~u32(REQ_VARY)) || reqcu != branchreqcu {
					reqcuflags = REQ_NONE
				} else {
					reqcu = branchreqcu
					reqcuflags |= branchreqcuflags // To "or" REQ_VARY if present
				}
			}
		}

		if META_CODE(P[pptr]) != META_ALT {
			if lengthptr == nil {
				branch_length := uint(code - last_branch)
				for {
					prev_length := uint(GET(B, last_branch + 1))
					PUT(B, last_branch + 1, u32(branch_length))
					branch_length = prev_length
					last_branch -= int(branch_length)
					if branch_length == 0 do break
				}
			}

			B[code] = OP_KET
			PUT(B, code + 1, u32(code - start_bracket))
			code += 1 + LINK_SIZE

			codeptr^ = code
			pptrptr^ = pptr
			firstcuptr^ = firstcu
			firstcuflagsptr^ = firstcuflags
			reqcuptr^ = reqcu
			reqcuflagsptr^ = reqcuflags
			if lengthptr != nil {
				if uint(OFLOW_MAX) - lengthptr^ < length {
					errorcodeptr^ = ERR20
					return 0
				}
				lengthptr^ += length
			}
			return okreturn
		}

		if lengthptr != nil {
			code = codeptr^ + 1 + LINK_SIZE + int(skipunits)
			length += 1 + LINK_SIZE
		} else {
			B[code] = OP_ALT
			PUT(B, code + 1, u32(code - last_branch))
			last_branch = code
			code += 1 + LINK_SIZE
		}

		lookbehindlength = META_DATA(P[pptr])
		pptr += 1
	}
}
