// pcre2_match.c (PCRE2 10.43), part 4: groups, assertions, conditions, recursion, back
// references, the ends of groups (KET), anchors, \b, the verbs, and the opcode dispatch.
// BSD-3-Clause, src/pcre2/LICENCE.
package pcre2

// the frame's short-term fields for these opcodes
@(private) Lframe_type :: 0 // temp_32[0]
@(private) Lmatched_once :: 1 // temp_32[1]
@(private) Lzero_allowed :: 2 // temp_32[2]
@(private) Lcaseless :: 2 // temp_32[2]
@(private) Lpositive :: 0 // temp_32[0]
@(private) Lstart_group :: 1 // temp_sptr[1]

// OP_CLOSE: closes a capture before (*ACCEPT)
op_close :: proc(s: ^Match_State) -> Action {
	f := s.f
	if f.current_recurse == RECURSE_UNSET {
		number := GET2(s.code, f.ecode + 1)
		offset := f.last_group_offset
		P: int
		for {
			if offset < 0 do return done(s, PCRE2_ERROR_INTERNAL)
			N := offset
			P = N - 1
			if s.frames[N].group_frame_type == (GF_CAPTURE | number) do break
			offset = s.frames[P].last_group_offset
		}
		o := int(number << 1) - 2
		f.capture_last = number
		s.ov[o] = uint(s.frames[P].eptr)
		s.ov[o + 1] = uint(f.eptr)
		if uint(o) >= f.offset_top do f.offset_top = uint(o) + 2
	}
	f.ecode += int(OP_lengths[s.code[f.ecode]])
	return .Next
}

// OP_ASSERT_ACCEPT
op_assert_accept :: proc(s: ^Match_State) -> Action {
	f := s.f
	if f.eptr > s.mb.last_used_ptr do s.mb.last_used_ptr = f.eptr
	s.assert_accept_frame = s.F
	return rreturn(s, MATCH_ACCEPT)
}

// OP_ACCEPT and OP_END
op_accept_end :: proc(s: ^Match_State) -> Action {
	f := s.f
	mb := s.mb
	md := s.md

	if f.op == OP_ACCEPT && f.current_recurse != RECURSE_UNSET {
		offset := f.last_group_offset
		P: int
		for {
			if offset < 0 do return done(s, PCRE2_ERROR_INTERNAL)
			N := offset
			P = N - 1
			if GF_IDMASK(s.frames[N].group_frame_type) == GF_RECURSE do break
			offset = s.frames[P].last_group_offset
		}
		p := &s.frames[P]
		p.eptr = f.eptr
		p.mark = f.mark
		p.start_match = f.start_match
		set_frame(s, P)
		s.f.ecode += 1 + LINK_SIZE
		return .Next
	}

	// an empty match fails under NOTEMPTY or NOTEMPTY_ATSTART
	if f.eptr == f.start_match &&
	   (mb.moptions & PCRE2_NOTEMPTY != 0 || (mb.moptions & PCRE2_NOTEMPTY_ATSTART != 0 && f.start_match == int(mb.start_offset))) {
		return rreturn(s, MATCH_NOMATCH)
	}

	if f.eptr < mb.end_subject && (mb.moptions | mb.poptions) & PCRE2_ENDANCHORED != 0 {
		if f.op == OP_END do return rreturn(s, MATCH_NOMATCH)
		return done(s, MATCH_NOMATCH) // (*ACCEPT)
	}

	mb.end_match_ptr = f.eptr
	mb.end_offset_top = f.offset_top
	mb.mark = f.mark
	if f.eptr > mb.last_used_ptr do mb.last_used_ptr = f.eptr

	md.ovector[0] = uint(f.start_match)
	md.ovector[1] = uint(f.eptr)

	i := 2 * (int(s.top_bracket) + 1 > int(md.oveccount) ? int(md.oveccount) : int(s.top_bracket) + 1)
	copy(md.ovector[2:i], s.ov[:i - 2])
	for i -= 1; i >= int(f.offset_top) + 2; i -= 1 do md.ovector[i] = UNSET
	return done(s, MATCH_MATCH)
}

// OP_ANY, OP_ALLANY, OP_ANYBYTE
op_any :: proc(s: ^Match_State) -> Action {
	f := s.f
	mb := s.mb
	S := s.subj
	if f.op == OP_ANY {
		if is_newline_mb(mb, f.eptr, s.utf) do return rreturn(s, MATCH_NOMATCH)
		if mb.partial != 0 && f.eptr == mb.end_subject - 1 && mb.nltype == NLTYPE_FIXED && mb.nllen == 2 && S[f.eptr] == mb.nl[0] {
			mb.hitend = true
			if mb.partial > 1 do return done(s, PCRE2_ERROR_PARTIAL)
		}
	}
	if f.eptr >= mb.end_subject {
		if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
		return rreturn(s, MATCH_NOMATCH)
	}
	f.eptr += 1
	if f.op != OP_ANYBYTE && s.utf {
		for f.eptr < mb.end_subject && S[f.eptr] & 0xc0 == 0x80 do f.eptr += 1 // ACROSSCHAR
	}
	f.ecode += 1
	return .Next
}

// match_ref: the back reference to the group at ovector offset in the current frame.
// 0 with the length matched, -1 for no match, 1 for a partial match
match_ref :: proc(s: ^Match_State, offset: uint, caseless: bool, lengthptr: ^uint) -> int {
	f := s.f
	mb := s.mb
	S := s.subj
	if offset >= f.offset_top || s.ov[offset] == UNSET {
		if mb.poptions & PCRE2_MATCH_UNSET_BACKREF != 0 {
			lengthptr^ = 0
			return 0
		}
		return -1
	}

	eptr := f.eptr
	eptr_start := eptr
	p := int(s.ov[offset])
	length := s.ov[offset + 1] - s.ov[offset]

	if caseless {
		utf := mb.poptions & PCRE2_UTF != 0
		if utf || mb.poptions & PCRE2_UCP != 0 {
			endptr := p + int(length)
			for p < endptr {
				c, d: u32
				if eptr >= mb.end_subject do return 1 // Partial match
				if utf {
					c = GETCHARINC(S, &eptr)
					d = GETCHARINC(S, &p)
				} else {
					c = u32(S[eptr])
					eptr += 1
					d = u32(S[p])
					p += 1
				}
				ur := get_ucd(d)
				if c != d && c != u32(i32(d) + ur.other_case) {
					pp := int(ur.caseset)
					for {
						if c < ucd_caseless_sets[pp] do return -1 // No match
						if c == ucd_caseless_sets[pp] do break
						pp += 1
					}
				}
			}
		} else {
			for ; length > 0; length -= 1 {
				if eptr >= mb.end_subject do return 1 // Partial match
				cc := S[eptr]
				cp := S[p]
				if mb.lcc[cp] != mb.lcc[cc] do return -1 // No match
				p += 1
				eptr += 1
			}
		}
	} else {
		if mb.partial != 0 {
			for ; length > 0; length -= 1 {
				if eptr >= mb.end_subject do return 1
				a := S[p]
				p += 1
				b := S[eptr]
				eptr += 1
				if a != b do return -1
			}
		} else {
			if uint(mb.end_subject - eptr) < length do return 1 // Partial
			for k in 0 ..< int(length) {
				if S[p + k] != S[eptr + k] do return -1
			}
			eptr += int(length)
		}
	}
	lengthptr^ = uint(eptr - eptr_start)
	return 0
}

// OP_REF, OP_REFI, OP_DNREF, OP_DNREFI and their repeats (REF_REPEAT)
op_ref :: proc(s: ^Match_State, resume: u8) -> Action {
	f := s.f
	mb := s.mb
	C := s.code
	loffset := &f.temp_size
	lstart := &f.temp_sptr[0]

	ref_fail :: #force_inline proc(s: ^Match_State, rrc: int) -> Action {
		if rrc > 0 do s.f.eptr = s.mb.end_subject
		if check_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
		return rreturn(s, MATCH_NOMATCH)
	}

	switch resume {
	case 0:
		reptype: u32 = REPTYPE_MAX
		if f.op == OP_DNREF || f.op == OP_DNREFI {
			f.temp_32[Lcaseless] = f.op == OP_DNREFI ? 1 : 0
			count := int(GET2(C, f.ecode + 1 + IMM2_SIZE))
			slot := int(GET2(C, f.ecode + 1)) * int(mb.name_entry_size)
			f.ecode += 1 + 2 * IMM2_SIZE
			for count > 0 {
				count -= 1
				loffset^ = uint(GET2(mb.name_table, slot) << 1) - 2
				if loffset^ < f.offset_top && s.ov[loffset^] != UNSET do break
				slot += int(mb.name_entry_size)
			}
		} else {
			f.temp_32[Lcaseless] = f.op == OP_REFI ? 1 : 0
			loffset^ = uint(GET2(C, f.ecode + 1) << 1) - 2
			f.ecode += 1 + IMM2_SIZE
		}
		caseless := f.temp_32[Lcaseless] != 0

		// REF_REPEAT
		switch u32(C[f.ecode]) {
		case OP_CRSTAR, OP_CRMINSTAR, OP_CRPLUS, OP_CRMINPLUS, OP_CRQUERY, OP_CRMINQUERY:
			fc := u32(C[f.ecode]) - OP_CRSTAR
			f.ecode += 1
			f.temp_32[Lmin] = rep_min[fc]
			f.temp_32[Lmax] = rep_max[fc]
			reptype = rep_typ[fc]
		case OP_CRRANGE, OP_CRMINRANGE:
			f.temp_32[Lmin] = GET2(C, f.ecode + 1)
			f.temp_32[Lmax] = GET2(C, f.ecode + 1 + IMM2_SIZE)
			reptype = rep_typ[u32(C[f.ecode]) - OP_CRSTAR]
			if f.temp_32[Lmax] == 0 do f.temp_32[Lmax] = UINT32_MAX
			f.ecode += 1 + 2 * IMM2_SIZE
		case:
			length: uint
			rrc := match_ref(s, loffset^, caseless, &length)
			if rrc != 0 do return ref_fail(s, rrc)
			f.eptr += int(length)
			return .Next
		}

		// a zero-length or unset group
		if loffset^ < f.offset_top && s.ov[loffset^] != UNSET {
			if s.ov[loffset^] == s.ov[loffset^ + 1] do return .Next
		} else {
			if f.temp_32[Lmin] == 0 || mb.poptions & PCRE2_MATCH_UNSET_BACKREF != 0 do return .Next
		}

		for i: u32 = 1; i <= f.temp_32[Lmin]; i += 1 {
			slength: uint
			rrc := match_ref(s, loffset^, caseless, &slength)
			if rrc != 0 do return ref_fail(s, rrc)
			f.eptr += int(slength)
		}

		if f.temp_32[Lmin] == f.temp_32[Lmax] do return .Next

		if reptype == REPTYPE_MIN do return rmatch(s, f.ecode, RM20)

		samelengths := true
		lstart^ = f.eptr
		f.length = s.ov[loffset^ + 1] - s.ov[loffset^]
		i: u32
		for i = f.temp_32[Lmin]; i < f.temp_32[Lmax]; i += 1 {
			slength: uint
			rrc := match_ref(s, loffset^, caseless, &slength)
			if rrc != 0 {
				if rrc > 0 && mb.partial != 0 && mb.end_subject > mb.start_used_ptr {
					mb.hitend = true
					if mb.partial > 1 do return done(s, PCRE2_ERROR_PARTIAL)
				}
				break
			}
			if slength != f.length do samelengths = false
			f.eptr += int(slength)
		}

		if samelengths {
			if f.eptr >= lstart^ do return rmatch(s, f.ecode, RM21)
			return rreturn(s, MATCH_NOMATCH)
		}
		f.temp_32[Lmax] = i
		return rmatch(s, f.ecode, RM22)

	case RM20:
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		m := f.temp_32[Lmin]
		f.temp_32[Lmin] += 1
		if m >= f.temp_32[Lmax] do return rreturn(s, MATCH_NOMATCH)
		slength: uint
		rrc := match_ref(s, loffset^, f.temp_32[Lcaseless] != 0, &slength)
		if rrc != 0 do return ref_fail(s, rrc)
		f.eptr += int(slength)
		return rmatch(s, f.ecode, RM20)

	case RM21:
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		f.eptr -= int(f.length)
		if f.eptr >= lstart^ do return rmatch(s, f.ecode, RM21)
		return rreturn(s, MATCH_NOMATCH)

	case RM22:
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		if f.eptr == lstart^ do return rreturn(s, MATCH_NOMATCH)
		f.eptr = lstart^
		f.temp_32[Lmax] -= 1
		for i := f.temp_32[Lmin]; i < f.temp_32[Lmax]; i += 1 {
			slength: uint
			match_ref(s, loffset^, f.temp_32[Lcaseless] != 0, &slength)
			f.eptr += int(slength)
		}
		return rmatch(s, f.ecode, RM22)
	}
	return done(s, PCRE2_ERROR_INTERNAL)
}

// OP_BRAZERO, OP_BRAMINZERO, OP_SKIPZERO
op_brazero :: proc(s: ^Match_State, resume: u8) -> Action {
	f := s.f
	C := s.code
	lnext := &f.temp_sptr[0]
	switch resume {
	case 0:
		switch u32(f.op) {
		case OP_BRAZERO:
			lnext^ = f.ecode + 1
			return rmatch(s, lnext^, RM9)
		case OP_BRAMINZERO:
			lnext^ = f.ecode + 1
			for {
				lnext^ += int(GET(C, lnext^ + 1))
				if C[lnext^] != OP_ALT do break
			}
			return rmatch(s, lnext^ + 1 + LINK_SIZE, RM10)
		case: // OP_SKIPZERO
			f.ecode += 1
			for {
				f.ecode += int(GET(C, f.ecode + 1))
				if C[f.ecode] != OP_ALT do break
			}
			f.ecode += 1 + LINK_SIZE
			return .Next
		}
	case RM9:
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		for {
			lnext^ += int(GET(C, lnext^ + 1))
			if C[lnext^] != OP_ALT do break
		}
		f.ecode = lnext^ + 1 + LINK_SIZE
		return .Next
	case RM10:
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		f.ecode += 1
		return .Next
	}
	return done(s, PCRE2_ERROR_INTERNAL)
}

// OP_BRAPOSZERO, OP_BRAPOS, OP_SBRAPOS, OP_CBRAPOS, OP_SCBRAPOS: possessive groups
op_brapos :: proc(s: ^Match_State, resume: u8) -> Action {
	f := s.f
	C := s.code
	group_head :: #force_inline proc(s: ^Match_State) -> Action {
		f := s.f
		f.temp_sptr[Lstart_eptr] = f.eptr
		s.group_frame_type = f.temp_32[Lframe_type]
		return rmatch(s, f.ecode + int(OP_lengths[s.code[f.ecode]]), RM8)
	}

	switch resume {
	case 0:
		capture: bool
		switch u32(f.op) {
		case OP_BRAPOSZERO:
			f.temp_32[Lzero_allowed] = 1
			f.ecode += 1
			capture = C[f.ecode] == OP_CBRAPOS || C[f.ecode] == OP_SCBRAPOS
		case OP_BRAPOS, OP_SBRAPOS:
			f.temp_32[Lzero_allowed] = 0
			capture = false
		case: // OP_CBRAPOS, OP_SCBRAPOS
			f.temp_32[Lzero_allowed] = 0
			capture = true
		}
		if capture {
			number := GET2(C, f.ecode + 1 + LINK_SIZE)
			f.temp_32[Lframe_type] = GF_CAPTURE | number
		} else {
			f.temp_32[Lframe_type] = GF_NOCAPTURE
		}
		// POSSESSIVE_GROUP
		f.temp_32[Lmatched_once] = 0
		f.temp_sptr[Lstart_group] = f.ecode
		return group_head(s)

	case RM8:
		rrc := s.rrc
		for {
			if rrc == MATCH_KETRPOS {
				f.temp_32[Lmatched_once] = 1
				if f.eptr == f.temp_sptr[Lstart_eptr] {
					for {
						f.ecode += int(GET(C, f.ecode + 1))
						if C[f.ecode] != OP_ALT do break
					}
					break
				}
				f.ecode = f.temp_sptr[Lstart_group]
				return group_head(s)
			}
			if rrc == MATCH_THEN {
				next_ecode := f.ecode + int(GET(C, f.ecode + 1))
				if s.mb.verb_ecode_ptr < next_ecode && (C[f.ecode] == OP_ALT || C[next_ecode] == OP_ALT) do rrc = MATCH_NOMATCH
			}
			if rrc != MATCH_NOMATCH do return rreturn(s, rrc)
			f.ecode += int(GET(C, f.ecode + 1))
			if C[f.ecode] != OP_ALT do break
			return group_head(s)
		}
		if f.temp_32[Lmatched_once] != 0 || f.temp_32[Lzero_allowed] != 0 {
			f.ecode += 1 + LINK_SIZE
			return .Next
		}
		return rreturn(s, MATCH_NOMATCH)
	}
	return done(s, PCRE2_ERROR_INTERNAL)
}

// OP_BRA, OP_CBRA, OP_SCBRA, OP_ONCE, OP_SCRIPT_RUN, OP_SBRA (with GROUPLOOP)
op_group :: proc(s: ^Match_State, resume: u8) -> Action {
	f := s.f
	C := s.code
	lnext_branch := &f.temp_sptr[0]

	grouploop :: #force_inline proc(s: ^Match_State) -> Action {
		f := s.f
		s.group_frame_type = f.temp_32[Lframe_type]
		return rmatch(s, f.ecode + int(OP_lengths[s.code[f.ecode]]), RM2)
	}
	// the OP_BRA loop without THEN: all branches but the last through RMATCH
	bra_loop :: #force_inline proc(s: ^Match_State) -> Action {
		f := s.f
		C := s.code
		f.temp_sptr[0] = f.ecode + int(GET(C, f.ecode + 1))
		if C[f.temp_sptr[0]] != OP_ALT {
			f.ecode += int(OP_lengths[C[f.ecode]])
			return .Next
		}
		return rmatch(s, f.ecode + int(OP_lengths[C[f.ecode]]), RM1)
	}

	switch resume {
	case 0:
		switch u32(f.op) {
		case OP_BRA:
			if s.mb.hasthen || f.rdepth == 0 {
				f.temp_32[Lframe_type] = 0
				return grouploop(s)
			}
			return bra_loop(s)
		case OP_CBRA, OP_SCBRA:
			f.temp_32[Lframe_type] = GF_CAPTURE | GET2(C, f.ecode + 1 + LINK_SIZE)
			return grouploop(s)
		case: // OP_ONCE, OP_SCRIPT_RUN, OP_SBRA
			f.temp_32[Lframe_type] = GF_NOCAPTURE | u32(f.op)
			return grouploop(s)
		}

	case RM1:
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		f.ecode = lnext_branch^
		return bra_loop(s)

	case RM2:
		rrc := s.rrc
		if rrc == MATCH_THEN {
			next_ecode := f.ecode + int(GET(C, f.ecode + 1))
			if s.mb.verb_ecode_ptr < next_ecode && (C[f.ecode] == OP_ALT || C[next_ecode] == OP_ALT) do rrc = MATCH_NOMATCH
		}
		if rrc != MATCH_NOMATCH do return rreturn(s, rrc)
		f.ecode += int(GET(C, f.ecode + 1))
		if C[f.ecode] != OP_ALT do return rreturn(s, MATCH_NOMATCH)
		return grouploop(s)
	}
	return done(s, PCRE2_ERROR_INTERNAL)
}

// OP_RECURSE
op_recurse :: proc(s: ^Match_State, resume: u8) -> Action {
	f := s.f
	mb := s.mb
	C := s.code
	lstart_branch := &f.temp_sptr[0]

	recurse_head :: #force_inline proc(s: ^Match_State) -> Action {
		f := s.f
		s.group_frame_type = f.temp_32[Lframe_type]
		return rmatch(s, f.temp_sptr[0] + int(OP_lengths[s.code[f.temp_sptr[0]]]), RM11)
	}

	switch resume {
	case 0:
		bracode := int(GET(C, f.ecode + 1))
		number: u32 = bracode == 0 ? 0 : GET2(C, bracode + 1 + LINK_SIZE)

		// a recursion loop: the same group at the same subject position
		if f.current_recurse != RECURSE_UNSET {
			offset := f.last_group_offset
			for offset >= 0 {
				N := offset
				P := N - 1
				if s.frames[N].group_frame_type == (GF_RECURSE | number) {
					if f.eptr == s.frames[P].eptr && mb.last_used_ptr == s.frames[P].recurse_last_used &&
					   mb.moptions & PCRE2_DISABLE_RECURSELOOP_CHECK == 0 {
						return done(s, PCRE2_ERROR_RECURSELOOP)
					}
					break
				}
				offset = s.frames[P].last_group_offset
			}
		}

		f.recurse_last_used = mb.last_used_ptr
		lstart_branch^ = bracode
		f.temp_32[Lframe_type] = GF_RECURSE | number
		return recurse_head(s)

	case RM11:
		rrc := s.rrc
		next_ecode := lstart_branch^ + int(GET(C, lstart_branch^ + 1))
		if rrc >= MATCH_BACKTRACK_MIN && rrc <= MATCH_BACKTRACK_MAX && mb.verb_current_recurse == (f.temp_32[Lframe_type] ~ GF_RECURSE) {
			if rrc == MATCH_THEN && mb.verb_ecode_ptr < next_ecode && (C[lstart_branch^] == OP_ALT || C[next_ecode] == OP_ALT) {
				rrc = MATCH_NOMATCH
			} else {
				return rreturn(s, MATCH_NOMATCH)
			}
		}
		if rrc != MATCH_NOMATCH do return rreturn(s, rrc)
		lstart_branch^ = next_ecode
		if C[lstart_branch^] != OP_ALT do return rreturn(s, MATCH_NOMATCH)
		return recurse_head(s)
	}
	return done(s, PCRE2_ERROR_INTERNAL)
}

// the captures and mark of the frame that reached OP_ASSERT_ACCEPT into the current frame
@(private)
copy_assert_accept :: proc(s: ^Match_State, with_mark: bool) {
	f := s.f
	a := &s.frames[s.assert_accept_frame]
	copy(s.ov[:a.offset_top], frame_ov(s, s.assert_accept_frame)[:a.offset_top])
	f.offset_top = a.offset_top
	if with_mark do f.mark = a.mark
}

// OP_ASSERT, OP_ASSERTBACK, OP_ASSERT_NA, OP_ASSERTBACK_NA
op_assert :: proc(s: ^Match_State, resume: u8) -> Action {
	f := s.f
	C := s.code
	head :: #force_inline proc(s: ^Match_State) -> Action {
		f := s.f
		s.group_frame_type = f.temp_32[Lframe_type]
		return rmatch(s, f.ecode + int(OP_lengths[s.code[f.ecode]]), RM3)
	}
	switch resume {
	case 0:
		f.temp_32[Lframe_type] = GF_NOCAPTURE | u32(f.op)
		return head(s)
	case RM3:
		rrc := s.rrc
		if rrc == MATCH_ACCEPT {
			copy_assert_accept(s, true)
		} else {
			if rrc != MATCH_NOMATCH && rrc != MATCH_THEN do return rreturn(s, rrc)
			f.ecode += int(GET(C, f.ecode + 1))
			if C[f.ecode] != OP_ALT do return rreturn(s, MATCH_NOMATCH)
			return head(s)
		}
		for {
			f.ecode += int(GET(C, f.ecode + 1))
			if C[f.ecode] != OP_ALT do break
		}
		f.ecode += 1 + LINK_SIZE
		return .Next
	}
	return done(s, PCRE2_ERROR_INTERNAL)
}

// OP_ASSERT_NOT, OP_ASSERTBACK_NOT
op_assert_not :: proc(s: ^Match_State, resume: u8) -> Action {
	f := s.f
	C := s.code
	head :: #force_inline proc(s: ^Match_State) -> Action {
		f := s.f
		s.group_frame_type = f.temp_32[Lframe_type]
		return rmatch(s, f.ecode + int(OP_lengths[s.code[f.ecode]]), RM4)
	}
	switch resume {
	case 0:
		f.temp_32[Lframe_type] = GF_NOCAPTURE | u32(f.op)
		return head(s)
	case RM4:
		switch s.rrc {
		case MATCH_ACCEPT, MATCH_MATCH:
			return rreturn(s, MATCH_NOMATCH)
		case MATCH_NOMATCH, MATCH_THEN:
			f.ecode += int(GET(C, f.ecode + 1))
			if C[f.ecode] != OP_ALT {
				f.ecode += 1 + LINK_SIZE // ASSERT_NOT_FAILED
				return .Next
			}
			return head(s)
		case MATCH_COMMIT, MATCH_SKIP, MATCH_PRUNE:
			for {
				f.ecode += int(GET(C, f.ecode + 1))
				if C[f.ecode] != OP_ALT do break
			}
			f.ecode += 1 + LINK_SIZE // ASSERT_NOT_FAILED
			return .Next
		case:
			return rreturn(s, s.rrc)
		}
	}
	return done(s, PCRE2_ERROR_INTERNAL)
}

// do_callout without a callout function (ripgrep sets none): the length of the item
@(private)
callout_length :: #force_inline proc(s: ^Match_State) -> uint {
	f := s.f
	if s.code[f.ecode] == OP_CALLOUT do return uint(OP_lengths[OP_CALLOUT])
	return uint(GET(s.code, f.ecode + 1 + 2 * LINK_SIZE))
}

// OP_CALLOUT, OP_CALLOUT_STR
op_callout :: proc(s: ^Match_State) -> Action {
	s.f.ecode += int(callout_length(s))
	return .Next
}

// OP_COND, OP_SCOND
op_cond :: proc(s: ^Match_State, resume: u8) -> Action {
	f := s.f
	mb := s.mb
	C := s.code
	lstart_branch := &f.temp_sptr[0]
	condition := false

	cond_head :: #force_inline proc(s: ^Match_State) -> Action {
		f := s.f
		s.group_frame_type = GF_CONDASSERT | u32(s.code[f.ecode])
		return rmatch(s, f.temp_sptr[0] + int(OP_lengths[s.code[f.temp_sptr[0]]]), RM5)
	}

	switch resume {
	case 0:
		f.length = uint(GET(C, f.ecode + 1))
		if C[f.ecode + int(f.length)] != OP_ALT do f.length -= 1 + LINK_SIZE
		f.ecode += 1 + LINK_SIZE

		if C[f.ecode] == OP_CALLOUT || C[f.ecode] == OP_CALLOUT_STR {
			length := callout_length(s)
			f.ecode += int(length)
			f.length -= length
		}

		switch u32(C[f.ecode]) {
		case OP_RREF:
			if f.current_recurse != RECURSE_UNSET {
				number := GET2(C, f.ecode + 1)
				condition = number == RREF_ANY || number == f.current_recurse
			}
		case OP_DNRREF:
			if f.current_recurse != RECURSE_UNSET {
				count := int(GET2(C, f.ecode + 1 + IMM2_SIZE))
				slot := int(GET2(C, f.ecode + 1)) * int(mb.name_entry_size)
				for count > 0 {
					count -= 1
					number := GET2(mb.name_table, slot)
					condition = number == f.current_recurse
					if condition do break
					slot += int(mb.name_entry_size)
				}
			}
		case OP_CREF:
			offset := uint(GET2(C, f.ecode + 1) << 1) - 2
			condition = offset < f.offset_top && s.ov[offset] != UNSET
		case OP_DNCREF:
			count := int(GET2(C, f.ecode + 1 + IMM2_SIZE))
			slot := int(GET2(C, f.ecode + 1)) * int(mb.name_entry_size)
			for count > 0 {
				count -= 1
				offset := uint(GET2(mb.name_table, slot) << 1) - 2
				condition = offset < f.offset_top && s.ov[offset] != UNSET
				if condition do break
				slot += int(mb.name_entry_size)
			}
		case OP_FALSE, OP_FAIL:
		case OP_TRUE:
			condition = true
		case: // an assertion
			f.temp_32[Lpositive] = (C[f.ecode] == OP_ASSERT || C[f.ecode] == OP_ASSERTBACK) ? 1 : 0
			lstart_branch^ = f.ecode
			return cond_head(s)
		}
		return cond_tail(s, condition)

	case RM5:
		positive := f.temp_32[Lpositive] != 0
		switch s.rrc {
		case MATCH_ACCEPT:
			copy_assert_accept(s, false)
			condition = positive
		case MATCH_MATCH:
			condition = positive
		case MATCH_NOMATCH, MATCH_THEN:
			lstart_branch^ += int(GET(C, lstart_branch^ + 1))
			if C[lstart_branch^] == OP_ALT do return cond_head(s)
			condition = !positive
		case MATCH_COMMIT, MATCH_SKIP, MATCH_PRUNE:
			condition = !positive
		case:
			return rreturn(s, s.rrc)
		}
		if condition {
			for {
				f.ecode += int(GET(C, f.ecode + 1))
				if C[f.ecode] != OP_ALT do break
			}
		}
		return cond_tail(s, condition)

	case RM35:
		return rreturn(s, s.rrc)
	}
	return done(s, PCRE2_ERROR_INTERNAL)
}

// after the condition: into the yes or the no branch; an OP_SCOND through RMATCH
@(private)
cond_tail :: proc(s: ^Match_State, condition: bool) -> Action {
	f := s.f
	f.ecode += condition ? int(OP_lengths[s.code[f.ecode]]) : int(f.length)
	if f.op == OP_SCOND {
		s.group_frame_type = GF_NOCAPTURE | u32(f.op)
		return rmatch(s, f.ecode, RM35)
	}
	return .Next
}

// OP_REVERSE
op_reverse :: proc(s: ^Match_State) -> Action {
	f := s.f
	mb := s.mb
	number := GET2(s.code, f.ecode + 1)
	if s.utf {
		for number > 0 {
			number -= 1
			if f.eptr <= mb.check_subject do return rreturn(s, MATCH_NOMATCH)
			f.eptr -= 1
			for s.subj[f.eptr] & 0xc0 == 0x80 do f.eptr -= 1
		}
	} else {
		if int(number) > f.eptr do return rreturn(s, MATCH_NOMATCH)
		f.eptr -= int(number)
	}
	if f.eptr < mb.start_used_ptr do mb.start_used_ptr = f.eptr
	f.ecode += 1 + IMM2_SIZE
	return .Next
}

// OP_VREVERSE: a variable-length lookbehind branch
op_vreverse :: proc(s: ^Match_State, resume: u8) -> Action {
	f := s.f
	mb := s.mb
	S := s.subj
	switch resume {
	case 0:
		f.temp_32[Lmin] = GET2(s.code, f.ecode + 1)
		f.temp_32[Lmax] = GET2(s.code, f.ecode + 1 + IMM2_SIZE)
		f.temp_sptr[0] = f.eptr // Leptr
		if s.utf {
			for i: u32 = 0; i < f.temp_32[Lmax]; i += 1 {
				// The C (10.43 to 10.46) checks only start_subject, and so steps back over the
				// invalid code units before a MATCH_INVALID_UTF fragment, decodes them and
				// reads past its tables (a crash). The fragment's start is a barrier, as the
				// documented "invalid UTF acts as a barrier" the JIT follows: like the
				// subject's start, it caps the length, and fails only below the minimum
				// (docs/PARITY.md, P-PCRE2-1)
				if f.eptr == 0 || f.eptr <= mb.check_subject {
					if i < f.temp_32[Lmin] do return rreturn(s, MATCH_NOMATCH)
					f.temp_32[Lmax] = i
					break
				}
				f.eptr -= 1
				for S[f.eptr] & 0xc0 == 0x80 do f.eptr -= 1
			}
		} else {
			diff := f.eptr
			available: u32 = diff > 65535 ? 65535 : (diff > 0 ? u32(diff) : 0)
			if f.temp_32[Lmin] > available do return rreturn(s, MATCH_NOMATCH)
			if f.temp_32[Lmax] > available do f.temp_32[Lmax] = available
			f.eptr -= int(f.temp_32[Lmax])
		}
		return rmatch(s, f.ecode + 1 + 2 * IMM2_SIZE, RM37)
	case RM37:
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		m := f.temp_32[Lmax]
		f.temp_32[Lmax] -= 1
		if m <= f.temp_32[Lmin] do return rreturn(s, MATCH_NOMATCH)
		f.eptr += 1
		if s.utf {
			for f.eptr < mb.end_subject && S[f.eptr] & 0xc0 == 0x80 do f.eptr += 1 // FORWARDCHARTEST
		}
		return rmatch(s, f.ecode + 1 + 2 * IMM2_SIZE, RM37)
	}
	return done(s, PCRE2_ERROR_INTERNAL)
}

// OP_ALT: the end of a branch; skip to the group's end
op_alt :: proc(s: ^Match_State) -> Action {
	f := s.f
	C := s.code
	s.branch_end = f.ecode
	for {
		f.ecode += int(GET(C, f.ecode + 1))
		if C[f.ecode] != OP_ALT do break
	}
	return .Next
}

// OP_KET, OP_KETRMIN, OP_KETRMAX, OP_KETRPOS: the end of a group
op_ket :: proc(s: ^Match_State, resume: u8) -> Action {
	f := s.f
	mb := s.mb
	C := s.code

	switch resume {
	case RM6:
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		f.ecode -= int(GET(C, f.ecode + 1))
		return .Next
	case RM7:
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		f.ecode += 1 + LINK_SIZE
		return .Next
	}

	bracode := f.ecode - int(GET(C, f.ecode + 1))
	if s.branch_end < 0 do s.branch_end = f.ecode
	branch_start := bracode
	for branch_start + int(GET(C, branch_start + 1)) != s.branch_end do branch_start += int(GET(C, branch_start + 1))
	s.branch_end = -1

	N, P := -1, -1
	if C[bracode] != OP_BRA && C[bracode] != OP_COND {
		N = f.last_group_offset
		P = N - 1
		f.last_group_offset = s.frames[P].last_group_offset

		// the end of a condition assertion: pass the captures back
		if GF_IDMASK(s.frames[N].group_frame_type) == GF_CONDASSERT {
			p := &s.frames[P]
			copy(frame_ov(s, P)[:f.offset_top], s.ov[:f.offset_top])
			p.offset_top = f.offset_top
			p.mark = f.mark
			f.back_frame = s.F - P
			return rreturn(s, MATCH_MATCH)
		}
	}

	switch u32(C[bracode]) {
	case OP_BRA:
		// the end of a whole-pattern recursion
		if f.current_recurse != 0 || C[f.ecode + 1 + LINK_SIZE] != OP_END do break
		offset := f.last_group_offset
		if offset < 0 do return done(s, PCRE2_ERROR_INTERNAL)
		N = offset
		P = N - 1
		f.last_group_offset = s.frames[P].last_group_offset
		copy(s.ov[:f.offset_top], frame_ov(s, P)[:f.offset_top])
		p := &s.frames[P]
		f.offset_top = p.offset_top
		f.capture_last = p.capture_last
		f.current_recurse = p.current_recurse
		f.ecode = p.ecode + 1 + LINK_SIZE
		return .Next

	case OP_COND, OP_SCOND:

	case OP_ASSERTBACK_NA, OP_ASSERT_NA:
		if u32(C[bracode]) == OP_ASSERTBACK_NA && C[branch_start + 1 + LINK_SIZE] == OP_VREVERSE && f.eptr != s.frames[P].eptr {
			return rreturn(s, MATCH_NOMATCH)
		}
		if f.eptr > mb.last_used_ptr do mb.last_used_ptr = f.eptr
		f.eptr = s.frames[P].eptr

	case OP_ASSERTBACK, OP_ASSERT, OP_ONCE:
		if u32(C[bracode]) == OP_ASSERTBACK && C[branch_start + 1 + LINK_SIZE] == OP_VREVERSE && f.eptr != s.frames[P].eptr {
			return rreturn(s, MATCH_NOMATCH)
		}
		if u32(C[bracode]) != OP_ONCE {
			if f.eptr > mb.last_used_ptr do mb.last_used_ptr = f.eptr
			f.eptr = s.frames[P].eptr
		}
		f.back_frame = s.F - P
		p := &s.frames[P]
		for {
			y := int(GET(C, p.ecode + 1))
			if C[p.ecode + y] != OP_ALT do break
			p.ecode += y
		}

	case OP_ASSERTBACK_NOT, OP_ASSERT_NOT:
		if u32(C[bracode]) == OP_ASSERTBACK_NOT && C[branch_start + 1 + LINK_SIZE] == OP_VREVERSE && f.eptr != s.frames[P].eptr {
			return rreturn(s, MATCH_NOMATCH)
		}
		return rreturn(s, MATCH_MATCH)

	case OP_SCRIPT_RUN:
		if !script_run(s.subj, s.frames[P].eptr, f.eptr, s.utf) do return rreturn(s, MATCH_NOMATCH)

	case OP_CBRA, OP_CBRAPOS, OP_SCBRA, OP_SCBRAPOS:
		number := GET2(C, bracode + 1 + LINK_SIZE)
		// the end of a recursion into this group
		if f.current_recurse == number {
			P = N - 1
			copy(s.ov[:f.offset_top], frame_ov(s, P)[:f.offset_top])
			p := &s.frames[P]
			f.offset_top = p.offset_top
			f.capture_last = p.capture_last
			f.current_recurse = p.current_recurse
			f.ecode = p.ecode + 1 + LINK_SIZE
			return .Next
		}
		o := uint(number << 1) - 2
		f.capture_last = number
		s.ov[o] = uint(s.frames[P].eptr)
		s.ov[o + 1] = uint(f.eptr)
		if o >= f.offset_top do f.offset_top = o + 2
	}

	// OP_KETRPOS: the iteration's state goes back to the possessive group's frame
	if C[f.ecode] == OP_KETRPOS {
		p := &s.frames[P]
		p.eptr = f.eptr
		p.start_match = f.start_match
		p.mark = f.mark
		p.recurse_last_used = f.recurse_last_used
		p.current_recurse = f.current_recurse
		p.capture_last = f.capture_last
		p.last_group_offset = f.last_group_offset
		p.offset_top = f.offset_top
		copy(frame_ov(s, P), s.ov)
		return rreturn(s, MATCH_KETRPOS)
	}

	// repeat a group that has matched something
	if f.op != OP_KET && (P < 0 || f.eptr != s.frames[P].eptr) {
		if f.op == OP_KETRMIN do return rmatch(s, f.ecode + 1 + LINK_SIZE, RM6)
		return rmatch(s, bracode, RM7)
	}

	f.ecode += 1 + LINK_SIZE
	return .Next
}

// OP_CIRC, OP_SOD, OP_DOLL, OP_EOD, OP_EODN, OP_CIRCM, OP_DOLLM, OP_SOM, OP_SET_SOM
op_anchor :: proc(s: ^Match_State) -> Action {
	f := s.f
	mb := s.mb
	S := s.subj
	switch u32(f.op) {
	case OP_CIRC:
		if f.eptr != 0 || mb.moptions & PCRE2_NOTBOL != 0 do return rreturn(s, MATCH_NOMATCH)
	case OP_SOD:
		if f.eptr != 0 do return rreturn(s, MATCH_NOMATCH)
	case OP_DOLL, OP_EOD, OP_EODN:
		eod := u32(f.op) == OP_EOD
		if u32(f.op) == OP_DOLL {
			if mb.moptions & PCRE2_NOTEOL != 0 do return rreturn(s, MATCH_NOMATCH)
			eod = mb.poptions & PCRE2_DOLLAR_ENDONLY != 0
		}
		if eod {
			if f.eptr < mb.true_end_subject do return rreturn(s, MATCH_NOMATCH)
			if mb.partial != 0 {
				mb.hitend = true
				if mb.partial > 1 do return done(s, PCRE2_ERROR_PARTIAL)
			}
		} else {
			// ASSERT_NL_OR_EOS
			if f.eptr < mb.end_subject && (!is_newline_mb(mb, f.eptr, s.utf) || f.eptr != mb.end_subject - int(mb.nllen)) {
				if mb.partial != 0 && f.eptr + 1 >= mb.end_subject && mb.nltype == NLTYPE_FIXED && mb.nllen == 2 && S[f.eptr] == mb.nl[0] {
					mb.hitend = true
					if mb.partial > 1 do return done(s, PCRE2_ERROR_PARTIAL)
				}
				return rreturn(s, MATCH_NOMATCH)
			}
			if mb.partial != 0 {
				mb.hitend = true
				if mb.partial > 1 do return done(s, PCRE2_ERROR_PARTIAL)
			}
		}
	case OP_CIRCM:
		if mb.moptions & PCRE2_NOTBOL != 0 && f.eptr == 0 do return rreturn(s, MATCH_NOMATCH)
		if f.eptr != 0 && ((f.eptr == mb.end_subject && mb.poptions & PCRE2_ALT_CIRCUMFLEX == 0) || !was_newline_mb(mb, f.eptr, s.utf)) {
			return rreturn(s, MATCH_NOMATCH)
		}
	case OP_DOLLM:
		if f.eptr < mb.end_subject {
			if !is_newline_mb(mb, f.eptr, s.utf) {
				if mb.partial != 0 && f.eptr + 1 >= mb.end_subject && mb.nltype == NLTYPE_FIXED && mb.nllen == 2 && S[f.eptr] == mb.nl[0] {
					mb.hitend = true
					if mb.partial > 1 do return done(s, PCRE2_ERROR_PARTIAL)
				}
				return rreturn(s, MATCH_NOMATCH)
			}
		} else {
			if mb.moptions & PCRE2_NOTEOL != 0 do return rreturn(s, MATCH_NOMATCH)
			if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
		}
	case OP_SOM:
		if f.eptr != int(mb.start_offset) do return rreturn(s, MATCH_NOMATCH)
	case OP_SET_SOM:
		f.start_match = f.eptr
	}
	f.ecode += 1
	return .Next
}

// whether the character at code[p] is a word character, by the ASCII tables or Unicode
@(private)
is_word :: #force_inline proc(s: ^Match_State, fc: u32, ucp_boundary: bool) -> bool {
	if ucp_boundary {
		chartype := ucd_chartype(fc)
		category := ucp_gentype[chartype]
		return category == ucp_L || category == ucp_N || chartype == ucp_Mn || chartype == ucp_Pc
	}
	return fc <= 255 && s.mb.ctypes[fc] & ctype_word != 0
}

// OP_NOT_WORD_BOUNDARY, OP_WORD_BOUNDARY and their UCP forms
op_word_boundary :: proc(s: ^Match_State) -> Action {
	f := s.f
	mb := s.mb
	S := s.subj
	prev_is_word, cur_is_word: bool
	ucp_boundary := f.op == OP_UCP_WORD_BOUNDARY || f.op == OP_NOT_UCP_WORD_BOUNDARY
	fc: u32

	if f.eptr == mb.check_subject {
		prev_is_word = false
	} else {
		lastptr := f.eptr - 1
		if s.utf {
			for S[lastptr] & 0xc0 == 0x80 do lastptr -= 1
			fc = GETCHAR(S, lastptr)
		} else {
			fc = u32(S[lastptr])
		}
		if lastptr < mb.start_used_ptr do mb.start_used_ptr = lastptr
		prev_is_word = is_word(s, fc, ucp_boundary)
	}

	if f.eptr >= mb.end_subject {
		if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
		cur_is_word = false
	} else {
		nextptr := f.eptr + 1
		if s.utf {
			for nextptr < mb.end_subject && S[nextptr] & 0xc0 == 0x80 do nextptr += 1
			fc = GETCHAR(S, f.eptr)
		} else {
			fc = u32(S[f.eptr])
		}
		if nextptr > mb.last_used_ptr do mb.last_used_ptr = nextptr
		cur_is_word = is_word(s, fc, ucp_boundary)
	}

	op := s.code[f.ecode]
	f.ecode += 1
	if (op == OP_WORD_BOUNDARY || f.op == OP_UCP_WORD_BOUNDARY) ? cur_is_word == prev_is_word : cur_is_word != prev_is_word {
		return rreturn(s, MATCH_NOMATCH)
	}
	return .Next
}

// the zero-terminated strings at code[a] and code[b] are equal (PRIV(strcmp) == 0)
@(private)
code_streq :: proc(C: []u8, a, b: int) -> bool {
	for k := 0; ; k += 1 {
		if C[a + k] != C[b + k] do return false
		if C[a + k] == 0 do return true
	}
}

// OP_MARK, OP_FAIL, OP_COMMIT(_ARG), OP_PRUNE(_ARG), OP_SKIP(_ARG), OP_THEN(_ARG)
op_verb :: proc(s: ^Match_State, resume: u8) -> Action {
	f := s.f
	mb := s.mb
	C := s.code
	arg_next :: #force_inline proc(s: ^Match_State) -> int {
		f := s.f
		return f.ecode + int(OP_lengths[s.code[f.ecode]]) + int(s.code[f.ecode + 1])
	}

	switch resume {
	case 0:
		switch u32(f.op) {
		case OP_MARK:
			f.mark = f.ecode + 2
			mb.nomatch_mark = f.mark
			return rmatch(s, arg_next(s), RM12)
		case OP_FAIL:
			return rreturn(s, MATCH_NOMATCH)
		case OP_COMMIT:
			return rmatch(s, f.ecode + int(OP_lengths[C[f.ecode]]), RM13)
		case OP_COMMIT_ARG:
			f.mark = f.ecode + 2
			mb.nomatch_mark = f.mark
			return rmatch(s, arg_next(s), RM36)
		case OP_PRUNE:
			return rmatch(s, f.ecode + int(OP_lengths[C[f.ecode]]), RM14)
		case OP_PRUNE_ARG:
			f.mark = f.ecode + 2
			mb.nomatch_mark = f.mark
			return rmatch(s, arg_next(s), RM15)
		case OP_SKIP:
			return rmatch(s, f.ecode + int(OP_lengths[C[f.ecode]]), RM16)
		case OP_SKIP_ARG:
			mb.skip_arg_count += 1
			if mb.skip_arg_count <= mb.ignore_skip_arg {
				f.ecode = arg_next(s)
				return .Next
			}
			return rmatch(s, arg_next(s), RM17)
		case OP_THEN:
			return rmatch(s, f.ecode + int(OP_lengths[C[f.ecode]]), RM18)
		case OP_THEN_ARG:
			f.mark = f.ecode + 2
			mb.nomatch_mark = f.mark
			return rmatch(s, arg_next(s), RM19)
		}

	case RM12:
		if s.rrc == MATCH_SKIP_ARG && code_streq(C, f.ecode + 2, mb.verb_skip_ptr) {
			mb.verb_skip_ptr = f.eptr // Pass back current position
			return rreturn(s, MATCH_SKIP)
		}
		return rreturn(s, s.rrc)

	case RM13, RM36:
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		mb.verb_current_recurse = f.current_recurse
		return rreturn(s, MATCH_COMMIT)

	case RM14, RM15:
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		mb.verb_current_recurse = f.current_recurse
		return rreturn(s, MATCH_PRUNE)

	case RM16:
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		mb.verb_skip_ptr = f.eptr // Pass back current position
		mb.verb_current_recurse = f.current_recurse
		return rreturn(s, MATCH_SKIP)

	case RM17:
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		mb.verb_skip_ptr = f.ecode + 2
		mb.verb_current_recurse = f.current_recurse
		return rreturn(s, MATCH_SKIP_ARG)

	case RM18, RM19:
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		mb.verb_ecode_ptr = f.ecode
		mb.verb_current_recurse = f.current_recurse
		return rreturn(s, MATCH_THEN)
	}
	return done(s, PCRE2_ERROR_INTERNAL)
}

// The opcode switch of match(): the procedure for an opcode, entered at resume
dispatch :: proc(s: ^Match_State, op: u8, resume: u8) -> Action {
	switch u32(op) {
	case OP_CLOSE: return op_close(s)
	case OP_ASSERT_ACCEPT: return op_assert_accept(s)
	case OP_ACCEPT, OP_END: return op_accept_end(s)
	case OP_ANY, OP_ALLANY, OP_ANYBYTE: return op_any(s)
	case OP_CHAR: return op_char(s)
	case OP_CHARI: return op_chari(s)
	case OP_NOT, OP_NOTI: return op_not(s)
	case OP_EXACT, OP_EXACTI, OP_POSUPTO, OP_POSUPTOI, OP_UPTO, OP_UPTOI, OP_MINUPTO, OP_MINUPTOI,
	     OP_POSSTAR, OP_POSSTARI, OP_POSPLUS, OP_POSPLUSI, OP_POSQUERY, OP_POSQUERYI,
	     OP_STAR, OP_STARI, OP_MINSTAR, OP_MINSTARI, OP_PLUS, OP_PLUSI, OP_MINPLUS, OP_MINPLUSI,
	     OP_QUERY, OP_QUERYI, OP_MINQUERY, OP_MINQUERYI:
		return op_repeatchar(s, resume)
	case OP_NOTEXACT, OP_NOTEXACTI, OP_NOTUPTO, OP_NOTUPTOI, OP_NOTMINUPTO, OP_NOTMINUPTOI,
	     OP_NOTPOSSTAR, OP_NOTPOSSTARI, OP_NOTPOSPLUS, OP_NOTPOSPLUSI, OP_NOTPOSQUERY, OP_NOTPOSQUERYI,
	     OP_NOTPOSUPTO, OP_NOTPOSUPTOI, OP_NOTSTAR, OP_NOTSTARI, OP_NOTMINSTAR, OP_NOTMINSTARI,
	     OP_NOTPLUS, OP_NOTPLUSI, OP_NOTMINPLUS, OP_NOTMINPLUSI, OP_NOTQUERY, OP_NOTQUERYI,
	     OP_NOTMINQUERY, OP_NOTMINQUERYI:
		return op_repeatnotchar(s, resume)
	case OP_NCLASS, OP_CLASS: return op_class(s, resume)
	case OP_XCLASS: return op_xclass(s, resume)
	case OP_NOT_DIGIT, OP_DIGIT, OP_NOT_WHITESPACE, OP_WHITESPACE, OP_NOT_WORDCHAR, OP_WORDCHAR,
	     OP_ANYNL, OP_NOT_HSPACE, OP_HSPACE, OP_NOT_VSPACE, OP_VSPACE:
		return op_chartype(s)
	case OP_PROP, OP_NOTPROP: return op_prop(s)
	case OP_EXTUNI: return op_extuni(s)
	case OP_TYPEEXACT, OP_TYPEUPTO, OP_TYPEMINUPTO, OP_TYPEPOSSTAR, OP_TYPEPOSPLUS, OP_TYPEPOSQUERY,
	     OP_TYPEPOSUPTO, OP_TYPESTAR, OP_TYPEMINSTAR, OP_TYPEPLUS, OP_TYPEMINPLUS, OP_TYPEQUERY,
	     OP_TYPEMINQUERY:
		return op_repeattype(s, resume)
	case OP_DNREF, OP_DNREFI, OP_REF, OP_REFI: return op_ref(s, resume)
	case OP_BRAZERO, OP_BRAMINZERO, OP_SKIPZERO: return op_brazero(s, resume)
	case OP_BRAPOSZERO, OP_BRAPOS, OP_SBRAPOS, OP_CBRAPOS, OP_SCBRAPOS: return op_brapos(s, resume)
	case OP_BRA, OP_CBRA, OP_SCBRA, OP_ONCE, OP_SCRIPT_RUN, OP_SBRA: return op_group(s, resume)
	case OP_RECURSE: return op_recurse(s, resume)
	case OP_ASSERT, OP_ASSERTBACK, OP_ASSERT_NA, OP_ASSERTBACK_NA: return op_assert(s, resume)
	case OP_ASSERT_NOT, OP_ASSERTBACK_NOT: return op_assert_not(s, resume)
	case OP_CALLOUT, OP_CALLOUT_STR: return op_callout(s)
	case OP_COND, OP_SCOND: return op_cond(s, resume)
	case OP_REVERSE: return op_reverse(s)
	case OP_VREVERSE: return op_vreverse(s, resume)
	case OP_ALT: return op_alt(s)
	case OP_KET, OP_KETRMIN, OP_KETRMAX, OP_KETRPOS: return op_ket(s, resume)
	case OP_CIRC, OP_SOD, OP_DOLL, OP_EOD, OP_EODN, OP_CIRCM, OP_DOLLM, OP_SOM, OP_SET_SOM: return op_anchor(s)
	case OP_NOT_WORD_BOUNDARY, OP_WORD_BOUNDARY, OP_NOT_UCP_WORD_BOUNDARY, OP_UCP_WORD_BOUNDARY: return op_word_boundary(s)
	case OP_MARK, OP_FAIL, OP_COMMIT, OP_COMMIT_ARG, OP_PRUNE, OP_PRUNE_ARG, OP_SKIP, OP_SKIP_ARG, OP_THEN, OP_THEN_ARG:
		return op_verb(s, resume)
	}
	return done(s, PCRE2_ERROR_INTERNAL)
}
