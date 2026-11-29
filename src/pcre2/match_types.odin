// pcre2_match.c (PCRE2 10.43), part 3: repeated character types and properties
// (OP_TYPESTAR .. OP_TYPEPOSUPTO, REPEATTYPE). BSD-3-Clause, src/pcre2/LICENCE.
package pcre2

@(private) Lctype :: 2 // temp_32[2]
@(private) Lpropvalue :: 3 // temp_32[3]

// HSPACE_BYTE_CASES and VSPACE_BYTE_CASES in the 8-bit library
@(private)
is_hspace_byte :: #force_inline proc "contextless" (c: u32) -> bool { return c == CHAR_HT || c == CHAR_SPACE || c == CHAR_NBSP }
@(private)
is_vspace_byte :: #force_inline proc "contextless" (c: u32) -> bool {
	return c == CHAR_LF || c == CHAR_VT || c == CHAR_FF || c == CHAR_CR || c == CHAR_NEL
}

// the property type of a repeated \p (the code unit before its value), or -1
@(private)
rt_proptype :: #force_inline proc(s: ^Match_State) -> int {
	f := s.f
	if f.temp_32[Lctype] == OP_PROP || f.temp_32[Lctype] == OP_NOTPROP do return int(s.code[f.ecode - 2])
	return -1
}

// one character of a repeated property at eptr (UTF or not), advancing; false for no match
@(private)
rt_prop_one :: #force_inline proc(s: ^Match_State, proptype: int) -> (ok: bool, internal: bool) {
	f := s.f
	fc := GETCHARINCTEST(s.subj, &f.eptr, s.utf)
	yes, known := has_prop(fc, u32(proptype), f.temp_32[Lpropvalue])
	if !known do return false, true
	return yes != (f.temp_32[Lctype] == OP_NOTPROP), false
}

// one character of a non-property type in the minimizing loops (the C's RM219 and RM33
// bodies): advancing; false for no match
@(private)
rt_type_min_one :: proc(s: ^Match_State) -> (ok: bool, internal: bool) {
	f := s.f
	mb := s.mb
	S := s.subj
	ctype := f.temp_32[Lctype]
	if ctype == OP_ANY && is_newline_mb(mb, f.eptr, s.utf) do return false, false
	fc: u32
	if s.utf {
		fc = GETCHARINC(S, &f.eptr)
	} else {
		fc = u32(S[f.eptr])
		f.eptr += 1
	}
	switch ctype {
	case OP_ANY:
		if mb.partial != 0 && f.eptr >= mb.end_subject && mb.nltype == NLTYPE_FIXED && mb.nllen == 2 && fc == u32(mb.nl[0]) {
			mb.hitend = true
			if mb.partial > 1 do return false, true // PCRE2_ERROR_PARTIAL, handled by the caller
		}
	case OP_ALLANY, OP_ANYBYTE:
	case OP_ANYNL:
		switch fc {
		case:
			return false, false
		case CHAR_CR:
			if f.eptr < mb.end_subject && S[f.eptr] == CHAR_LF do f.eptr += 1
		case CHAR_LF:
		case CHAR_VT, CHAR_FF, CHAR_NEL, 0x2028, 0x2029:
			if mb.bsr_convention == PCRE2_BSR_ANYCRLF do return false, false
		}
	case OP_NOT_HSPACE:
		if (s.utf ? is_hspace(fc) : is_hspace_byte(fc)) do return false, false
	case OP_HSPACE:
		if !(s.utf ? is_hspace(fc) : is_hspace_byte(fc)) do return false, false
	case OP_NOT_VSPACE:
		if (s.utf ? is_vspace(fc) : is_vspace_byte(fc)) do return false, false
	case OP_VSPACE:
		if !(s.utf ? is_vspace(fc) : is_vspace_byte(fc)) do return false, false
	case OP_NOT_DIGIT:
		if fc < 256 && mb.ctypes[fc] & ctype_digit != 0 do return false, false
	case OP_DIGIT:
		if fc >= 256 || mb.ctypes[fc] & ctype_digit == 0 do return false, false
	case OP_NOT_WHITESPACE:
		if fc < 256 && mb.ctypes[fc] & ctype_space != 0 do return false, false
	case OP_WHITESPACE:
		if fc >= 256 || mb.ctypes[fc] & ctype_space == 0 do return false, false
	case OP_NOT_WORDCHAR:
		if fc < 256 && mb.ctypes[fc] & ctype_word != 0 do return false, false
	case OP_WORDCHAR:
		if fc >= 256 || mb.ctypes[fc] & ctype_word == 0 do return false, false
	case:
		return false, true
	}
	return true, false
}

// the minimum number of a repeated character type (the C's "Lmin > 0" block)
@(private)
rt_minimum :: proc(s: ^Match_State, proptype: int) -> (act: Action, stop: bool) {
	f := s.f
	mb := s.mb
	S := s.subj
	ctype := f.temp_32[Lctype]
	lmin := f.temp_32[Lmin]

	nomatch :: #force_inline proc(s: ^Match_State) -> (Action, bool) { return rreturn(s, MATCH_NOMATCH), true }
	at_end :: #force_inline proc(s: ^Match_State) -> (Action, bool) {
		if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL), true
		return rreturn(s, MATCH_NOMATCH), true
	}

	if proptype >= 0 {
		notmatch := ctype == OP_NOTPROP
		if proptype == PT_ANY {
			if notmatch do return nomatch(s)
			for i: u32 = 1; i <= lmin; i += 1 {
				if f.eptr >= mb.end_subject do return at_end(s)
				GETCHARINCTEST(S, &f.eptr, s.utf)
			}
			return .Next, false
		}
		for i: u32 = 1; i <= lmin; i += 1 {
			if f.eptr >= mb.end_subject do return at_end(s)
			ok, internal := rt_prop_one(s, proptype)
			if internal do return done(s, PCRE2_ERROR_INTERNAL), true
			if !ok do return nomatch(s)
		}
		return .Next, false
	}

	if ctype == OP_EXTUNI {
		for i: u32 = 1; i <= lmin; i += 1 {
			if f.eptr >= mb.end_subject do return at_end(s)
			fc := GETCHARINCTEST(S, &f.eptr, s.utf)
			f.eptr = extuni(fc, S, f.eptr, 0, mb.end_subject, s.utf, nil)
			if check_partial(s) do return done(s, PCRE2_ERROR_PARTIAL), true
		}
		return .Next, false
	}

	if s.utf {
		switch ctype {
		case OP_ANY:
			for i: u32 = 1; i <= lmin; i += 1 {
				if f.eptr >= mb.end_subject do return at_end(s)
				if is_newline_mb(mb, f.eptr, true) do return nomatch(s)
				if mb.partial != 0 && f.eptr + 1 >= mb.end_subject && mb.nltype == NLTYPE_FIXED && mb.nllen == 2 && S[f.eptr] == mb.nl[0] {
					mb.hitend = true
					if mb.partial > 1 do return done(s, PCRE2_ERROR_PARTIAL), true
				}
				f.eptr += 1
				for f.eptr < mb.end_subject && S[f.eptr] & 0xc0 == 0x80 do f.eptr += 1 // ACROSSCHAR
			}
		case OP_ALLANY:
			for i: u32 = 1; i <= lmin; i += 1 {
				if f.eptr >= mb.end_subject do return at_end(s)
				f.eptr += 1
				for f.eptr < mb.end_subject && S[f.eptr] & 0xc0 == 0x80 do f.eptr += 1
			}
		case OP_ANYBYTE:
			if f.eptr > mb.end_subject - int(lmin) do return nomatch(s)
			f.eptr += int(lmin)
		case OP_ANYNL:
			for i: u32 = 1; i <= lmin; i += 1 {
				if f.eptr >= mb.end_subject do return at_end(s)
				fc := GETCHARINC(S, &f.eptr)
				switch fc {
				case:
					return nomatch(s)
				case CHAR_CR:
					if f.eptr < mb.end_subject && S[f.eptr] == CHAR_LF do f.eptr += 1
				case CHAR_LF:
				case CHAR_VT, CHAR_FF, CHAR_NEL, 0x2028, 0x2029:
					if mb.bsr_convention == PCRE2_BSR_ANYCRLF do return nomatch(s)
				}
			}
		case OP_NOT_HSPACE, OP_HSPACE, OP_NOT_VSPACE, OP_VSPACE:
			for i: u32 = 1; i <= lmin; i += 1 {
				if f.eptr >= mb.end_subject do return at_end(s)
				fc := GETCHARINC(S, &f.eptr)
				switch ctype {
				case OP_NOT_HSPACE: if is_hspace(fc) do return nomatch(s)
				case OP_HSPACE: if !is_hspace(fc) do return nomatch(s)
				case OP_NOT_VSPACE: if is_vspace(fc) do return nomatch(s)
				case OP_VSPACE: if !is_vspace(fc) do return nomatch(s)
				}
			}
		case OP_NOT_DIGIT:
			for i: u32 = 1; i <= lmin; i += 1 {
				if f.eptr >= mb.end_subject do return at_end(s)
				fc := GETCHARINC(S, &f.eptr)
				if fc < 128 && mb.ctypes[fc] & ctype_digit != 0 do return nomatch(s)
			}
		case OP_DIGIT, OP_WHITESPACE, OP_WORDCHAR:
			bit := ctype == OP_DIGIT ? ctype_digit : ctype == OP_WHITESPACE ? ctype_space : ctype_word
			for i: u32 = 1; i <= lmin; i += 1 {
				if f.eptr >= mb.end_subject do return at_end(s)
				cc := u32(S[f.eptr])
				if cc >= 128 || mb.ctypes[cc] & u8(bit) == 0 do return nomatch(s)
				f.eptr += 1
			}
		case OP_NOT_WHITESPACE, OP_NOT_WORDCHAR:
			bit := ctype == OP_NOT_WHITESPACE ? ctype_space : ctype_word
			for i: u32 = 1; i <= lmin; i += 1 {
				if f.eptr >= mb.end_subject do return at_end(s)
				cc := u32(S[f.eptr])
				if cc < 128 && mb.ctypes[cc] & u8(bit) != 0 do return nomatch(s)
				f.eptr += 1
				for f.eptr < mb.end_subject && S[f.eptr] & 0xc0 == 0x80 do f.eptr += 1
			}
		case:
			return done(s, PCRE2_ERROR_INTERNAL), true
		}
		return .Next, false
	}

	switch ctype {
	case OP_ANY:
		for i: u32 = 1; i <= lmin; i += 1 {
			if f.eptr >= mb.end_subject do return at_end(s)
			if is_newline_mb(mb, f.eptr, false) do return nomatch(s)
			if mb.partial != 0 && f.eptr + 1 >= mb.end_subject && mb.nltype == NLTYPE_FIXED && mb.nllen == 2 && S[f.eptr] == mb.nl[0] {
				mb.hitend = true
				if mb.partial > 1 do return done(s, PCRE2_ERROR_PARTIAL), true
			}
			f.eptr += 1
		}
	case OP_ALLANY:
		if f.eptr > mb.end_subject - int(lmin) do return at_end(s)
		f.eptr += int(lmin)
	case OP_ANYNL:
		for i: u32 = 1; i <= lmin; i += 1 {
			if f.eptr >= mb.end_subject do return at_end(s)
			b := u32(S[f.eptr])
			f.eptr += 1
			switch b {
			case:
				return nomatch(s)
			case CHAR_CR:
				if f.eptr < mb.end_subject && S[f.eptr] == CHAR_LF do f.eptr += 1
			case CHAR_LF:
			case CHAR_VT, CHAR_FF, CHAR_NEL:
				if mb.bsr_convention == PCRE2_BSR_ANYCRLF do return nomatch(s)
			}
		}
	case OP_NOT_HSPACE, OP_HSPACE, OP_NOT_VSPACE, OP_VSPACE:
		for i: u32 = 1; i <= lmin; i += 1 {
			if f.eptr >= mb.end_subject do return at_end(s)
			b := u32(S[f.eptr])
			f.eptr += 1
			switch ctype {
			case OP_NOT_HSPACE: if is_hspace_byte(b) do return nomatch(s)
			case OP_HSPACE: if !is_hspace_byte(b) do return nomatch(s)
			case OP_NOT_VSPACE: if is_vspace_byte(b) do return nomatch(s)
			case OP_VSPACE: if !is_vspace_byte(b) do return nomatch(s)
			}
		}
	case OP_NOT_DIGIT, OP_NOT_WHITESPACE, OP_NOT_WORDCHAR:
		bit := ctype == OP_NOT_DIGIT ? ctype_digit : ctype == OP_NOT_WHITESPACE ? ctype_space : ctype_word
		for i: u32 = 1; i <= lmin; i += 1 {
			if f.eptr >= mb.end_subject do return at_end(s)
			if mb.ctypes[S[f.eptr]] & u8(bit) != 0 do return nomatch(s)
			f.eptr += 1
		}
	case OP_DIGIT, OP_WHITESPACE, OP_WORDCHAR:
		bit := ctype == OP_DIGIT ? ctype_digit : ctype == OP_WHITESPACE ? ctype_space : ctype_word
		for i: u32 = 1; i <= lmin; i += 1 {
			if f.eptr >= mb.end_subject do return at_end(s)
			if mb.ctypes[S[f.eptr]] & u8(bit) == 0 do return nomatch(s)
			f.eptr += 1
		}
	case:
		return done(s, PCRE2_ERROR_INTERNAL), true
	}
	return .Next, false
}

// the RM id of a minimizing repeated property's loop
@(private)
rt_prop_min_rm :: proc(proptype: int) -> u8 {
	switch u32(proptype) {
	case PT_ANY: return RM208
	case PT_LAMP: return RM209
	case PT_GC: return RM210
	case PT_PC: return RM211
	case PT_SC: return RM212
	case PT_SCX: return RM225
	case PT_ALNUM: return RM213
	case PT_SPACE, PT_PXSPACE: return RM214
	case PT_WORD: return RM215
	case PT_CLIST: return RM216
	case PT_UCNC: return RM217
	case PT_BIDICL: return RM224
	case PT_BOOL: return RM223
	}
	return 0
}

// the maximizing advance over up to Lmax - Lmin characters; false when the opcode is unknown
@(private)
rt_maximum :: proc(s: ^Match_State, proptype: int) -> (act: Action, stop: bool) {
	f := s.f
	mb := s.mb
	S := s.subj
	ctype := f.temp_32[Lctype]
	lmin := f.temp_32[Lmin]
	lmax := f.temp_32[Lmax]

	// SCHECK_PARTIAL then break
	at_end :: #force_inline proc(s: ^Match_State) -> bool { return scheck_partial(s) }

	if proptype >= 0 {
		notmatch := ctype == OP_NOTPROP
		for i := lmin; i < lmax; i += 1 {
			if f.eptr >= mb.end_subject {
				if at_end(s) do return done(s, PCRE2_ERROR_PARTIAL), true
				break
			}
			fc, l := GETCHARLENTEST(S, f.eptr, s.utf)
			if u32(proptype) == PT_ANY {
				if notmatch do break
			} else {
				yes, known := has_prop(fc, u32(proptype), f.temp_32[Lpropvalue])
				if !known do return done(s, PCRE2_ERROR_INTERNAL), true
				if yes == notmatch do break
			}
			f.eptr += l
		}
		return .Next, false
	}

	if ctype == OP_EXTUNI {
		for i := lmin; i < lmax; i += 1 {
			if f.eptr >= mb.end_subject {
				if at_end(s) do return done(s, PCRE2_ERROR_PARTIAL), true
				break
			}
			fc := GETCHARINCTEST(S, &f.eptr, s.utf)
			f.eptr = extuni(fc, S, f.eptr, 0, mb.end_subject, s.utf, nil)
			if check_partial(s) do return done(s, PCRE2_ERROR_PARTIAL), true
		}
		return .Next, false
	}

	if s.utf {
		switch ctype {
		case OP_ANY:
			for i := lmin; i < lmax; i += 1 {
				if f.eptr >= mb.end_subject {
					if at_end(s) do return done(s, PCRE2_ERROR_PARTIAL), true
					break
				}
				if is_newline_mb(mb, f.eptr, true) do break
				if mb.partial != 0 && f.eptr + 1 >= mb.end_subject && mb.nltype == NLTYPE_FIXED && mb.nllen == 2 && S[f.eptr] == mb.nl[0] {
					mb.hitend = true
					if mb.partial > 1 do return done(s, PCRE2_ERROR_PARTIAL), true
				}
				f.eptr += 1
				for f.eptr < mb.end_subject && S[f.eptr] & 0xc0 == 0x80 do f.eptr += 1
			}
		case OP_ALLANY:
			if lmax < UINT32_MAX {
				for i := lmin; i < lmax; i += 1 {
					if f.eptr >= mb.end_subject {
						if at_end(s) do return done(s, PCRE2_ERROR_PARTIAL), true
						break
					}
					f.eptr += 1
					for f.eptr < mb.end_subject && S[f.eptr] & 0xc0 == 0x80 do f.eptr += 1
				}
			} else {
				f.eptr = mb.end_subject
				if at_end(s) do return done(s, PCRE2_ERROR_PARTIAL), true
			}
		case OP_ANYBYTE:
			fc := lmax - lmin
			if fc > u32(mb.end_subject - f.eptr) {
				f.eptr = mb.end_subject
				if at_end(s) do return done(s, PCRE2_ERROR_PARTIAL), true
			} else {
				f.eptr += int(fc)
			}
		case OP_ANYNL:
			for i := lmin; i < lmax; i += 1 {
				if f.eptr >= mb.end_subject {
					if at_end(s) do return done(s, PCRE2_ERROR_PARTIAL), true
					break
				}
				fc, l := GETCHARLEN(S, f.eptr)
				if fc == CHAR_CR {
					f.eptr += 1
					if f.eptr >= mb.end_subject do break
					if S[f.eptr] == CHAR_LF do f.eptr += 1
				} else {
					if fc != CHAR_LF && (mb.bsr_convention == PCRE2_BSR_ANYCRLF ||
						   (fc != CHAR_VT && fc != CHAR_FF && fc != CHAR_NEL && fc != 0x2028 && fc != 0x2029)) {
						break
					}
					f.eptr += l
				}
			}
		case OP_NOT_HSPACE, OP_HSPACE, OP_NOT_VSPACE, OP_VSPACE:
			for i := lmin; i < lmax; i += 1 {
				if f.eptr >= mb.end_subject {
					if at_end(s) do return done(s, PCRE2_ERROR_PARTIAL), true
					break
				}
				fc, l := GETCHARLEN(S, f.eptr)
				gotspace: bool
				if ctype == OP_NOT_HSPACE || ctype == OP_HSPACE {
					gotspace = is_hspace(fc)
					if gotspace == (ctype == OP_NOT_HSPACE) do break
				} else {
					gotspace = is_vspace(fc)
					if gotspace == (ctype == OP_NOT_VSPACE) do break
				}
				f.eptr += l
			}
		case OP_NOT_DIGIT, OP_DIGIT, OP_NOT_WHITESPACE, OP_WHITESPACE, OP_NOT_WORDCHAR, OP_WORDCHAR:
			bit: u8
			neg := false
			switch ctype {
			case OP_NOT_DIGIT: bit, neg = ctype_digit, true
			case OP_DIGIT: bit = ctype_digit
			case OP_NOT_WHITESPACE: bit, neg = ctype_space, true
			case OP_WHITESPACE: bit = ctype_space
			case OP_NOT_WORDCHAR: bit, neg = ctype_word, true
			case OP_WORDCHAR: bit = ctype_word
			}
			for i := lmin; i < lmax; i += 1 {
				if f.eptr >= mb.end_subject {
					if at_end(s) do return done(s, PCRE2_ERROR_PARTIAL), true
					break
				}
				fc, l := GETCHARLEN(S, f.eptr)
				if neg {
					if fc < 256 && mb.ctypes[fc] & bit != 0 do break
				} else {
					if fc >= 256 || mb.ctypes[fc] & bit == 0 do break
				}
				f.eptr += l
			}
		case:
			return done(s, PCRE2_ERROR_INTERNAL), true
		}
		return .Next, false
	}

	switch ctype {
	case OP_ANY:
		for i := lmin; i < lmax; i += 1 {
			if f.eptr >= mb.end_subject {
				if at_end(s) do return done(s, PCRE2_ERROR_PARTIAL), true
				break
			}
			if is_newline_mb(mb, f.eptr, false) do break
			if mb.partial != 0 && f.eptr + 1 >= mb.end_subject && mb.nltype == NLTYPE_FIXED && mb.nllen == 2 && S[f.eptr] == mb.nl[0] {
				mb.hitend = true
				if mb.partial > 1 do return done(s, PCRE2_ERROR_PARTIAL), true
			}
			f.eptr += 1
		}
	case OP_ALLANY, OP_ANYBYTE:
		fc := lmax - lmin
		if fc > u32(mb.end_subject - f.eptr) {
			f.eptr = mb.end_subject
			if at_end(s) do return done(s, PCRE2_ERROR_PARTIAL), true
		} else {
			f.eptr += int(fc)
		}
	case OP_ANYNL:
		for i := lmin; i < lmax; i += 1 {
			if f.eptr >= mb.end_subject {
				if at_end(s) do return done(s, PCRE2_ERROR_PARTIAL), true
				break
			}
			fc := u32(S[f.eptr])
			if fc == CHAR_CR {
				f.eptr += 1
				if f.eptr >= mb.end_subject do break
				if S[f.eptr] == CHAR_LF do f.eptr += 1
			} else {
				if fc != CHAR_LF && (mb.bsr_convention == PCRE2_BSR_ANYCRLF || (fc != CHAR_VT && fc != CHAR_FF && fc != CHAR_NEL)) do break
				f.eptr += 1
			}
		}
	case OP_NOT_HSPACE, OP_HSPACE, OP_NOT_VSPACE, OP_VSPACE:
		for i := lmin; i < lmax; i += 1 {
			if f.eptr >= mb.end_subject {
				if at_end(s) do return done(s, PCRE2_ERROR_PARTIAL), true
				break
			}
			b := u32(S[f.eptr])
			sp := (ctype == OP_NOT_HSPACE || ctype == OP_HSPACE) ? is_hspace_byte(b) : is_vspace_byte(b)
			if sp == (ctype == OP_NOT_HSPACE || ctype == OP_NOT_VSPACE) do break
			f.eptr += 1
		}
	case OP_NOT_DIGIT, OP_NOT_WHITESPACE, OP_NOT_WORDCHAR:
		bit := ctype == OP_NOT_DIGIT ? ctype_digit : ctype == OP_NOT_WHITESPACE ? ctype_space : ctype_word
		for i := lmin; i < lmax; i += 1 {
			if f.eptr >= mb.end_subject {
				if at_end(s) do return done(s, PCRE2_ERROR_PARTIAL), true
				break
			}
			if mb.ctypes[S[f.eptr]] & u8(bit) != 0 do break
			f.eptr += 1
		}
	case OP_DIGIT, OP_WHITESPACE, OP_WORDCHAR:
		bit := ctype == OP_DIGIT ? ctype_digit : ctype == OP_WHITESPACE ? ctype_space : ctype_word
		for i := lmin; i < lmax; i += 1 {
			if f.eptr >= mb.end_subject {
				if at_end(s) do return done(s, PCRE2_ERROR_PARTIAL), true
				break
			}
			if mb.ctypes[S[f.eptr]] & u8(bit) == 0 do break
			f.eptr += 1
		}
	case:
		return done(s, PCRE2_ERROR_INTERNAL), true
	}
	return .Next, false
}

// the head of a maximizing type repeat's backtracking loop, for each kind of loop
@(private)
rt_back_head :: #force_inline proc(s: ^Match_State, rid: u8) -> Action {
	f := s.f
	if rid == RM34 {
		if f.eptr == f.temp_sptr[Lstart_eptr] do return .Next
	} else {
		if f.eptr <= f.temp_sptr[Lstart_eptr] do return .Next
	}
	return rmatch(s, f.ecode, rid)
}

// OP_TYPEEXACT .. OP_TYPEPOSUPTO: a character type repeated (REPEATTYPE)
op_repeattype :: proc(s: ^Match_State, resume: u8) -> Action {
	f := s.f
	mb := s.mb
	C := s.code
	S := s.subj

	switch resume {
	case 0:
		reptype: u32 = REPTYPE_MAX
		op := u32(f.op)
		switch op {
		case OP_TYPEEXACT:
			f.temp_32[Lmin] = GET2(C, f.ecode + 1)
			f.temp_32[Lmax] = f.temp_32[Lmin]
			f.ecode += 1 + IMM2_SIZE
		case OP_TYPEUPTO, OP_TYPEMINUPTO:
			f.temp_32[Lmin] = 0
			f.temp_32[Lmax] = GET2(C, f.ecode + 1)
			reptype = op == OP_TYPEMINUPTO ? REPTYPE_MIN : REPTYPE_MAX
			f.ecode += 1 + IMM2_SIZE
		case OP_TYPEPOSSTAR:
			reptype = REPTYPE_POS
			f.temp_32[Lmin] = 0
			f.temp_32[Lmax] = UINT32_MAX
			f.ecode += 1
		case OP_TYPEPOSPLUS:
			reptype = REPTYPE_POS
			f.temp_32[Lmin] = 1
			f.temp_32[Lmax] = UINT32_MAX
			f.ecode += 1
		case OP_TYPEPOSQUERY:
			reptype = REPTYPE_POS
			f.temp_32[Lmin] = 0
			f.temp_32[Lmax] = 1
			f.ecode += 1
		case OP_TYPEPOSUPTO:
			reptype = REPTYPE_POS
			f.temp_32[Lmin] = 0
			f.temp_32[Lmax] = GET2(C, f.ecode + 1)
			f.ecode += 1 + IMM2_SIZE
		case:
			fc := u32(C[f.ecode]) - OP_TYPESTAR
			f.ecode += 1
			f.temp_32[Lmin] = rep_min[fc]
			f.temp_32[Lmax] = rep_max[fc]
			reptype = rep_typ[fc]
		}

		// REPEATTYPE
		f.temp_32[Lctype] = u32(C[f.ecode])
		f.ecode += 1
		proptype := -1
		if f.temp_32[Lctype] == OP_PROP || f.temp_32[Lctype] == OP_NOTPROP {
			proptype = int(C[f.ecode])
			f.ecode += 1
			f.temp_32[Lpropvalue] = u32(C[f.ecode])
			f.ecode += 1
		}

		if f.temp_32[Lmin] > 0 {
			if act, stop := rt_minimum(s, proptype); stop do return act
		}

		if f.temp_32[Lmin] == f.temp_32[Lmax] do return .Next

		if reptype == REPTYPE_MIN {
			if proptype >= 0 {
				rid := rt_prop_min_rm(proptype)
				if rid == 0 do return done(s, PCRE2_ERROR_INTERNAL)
				return rmatch(s, f.ecode, rid)
			}
			if f.temp_32[Lctype] == OP_EXTUNI do return rmatch(s, f.ecode, RM218)
			return rmatch(s, f.ecode, s.utf ? RM219 : RM33)
		}

		f.temp_sptr[Lstart_eptr] = f.eptr
		if act, stop := rt_maximum(s, proptype); stop do return act
		if reptype == REPTYPE_POS do return .Next
		rid: u8
		if proptype >= 0 {
			rid = RM222
		} else if f.temp_32[Lctype] == OP_EXTUNI {
			rid = RM220
		} else {
			rid = s.utf ? RM221 : RM34
		}
		return rt_back_head(s, rid)

	// the minimizing loops
	case RM208, RM209, RM210, RM211, RM212, RM225, RM213, RM214, RM215, RM216, RM217, RM224, RM223, RM218, RM219, RM33:
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		m := f.temp_32[Lmin]
		f.temp_32[Lmin] += 1
		if m >= f.temp_32[Lmax] do return rreturn(s, MATCH_NOMATCH)
		if f.eptr >= mb.end_subject {
			if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
			return rreturn(s, MATCH_NOMATCH)
		}
		switch resume {
		case RM208: // PT_ANY
			GETCHARINCTEST(S, &f.eptr, s.utf)
			if f.temp_32[Lctype] == OP_NOTPROP do return rreturn(s, MATCH_NOMATCH)
		case RM218: // \X
			fc := GETCHARINCTEST(S, &f.eptr, s.utf)
			f.eptr = extuni(fc, S, f.eptr, 0, mb.end_subject, s.utf, nil)
			if check_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
		case RM219, RM33:
			ok, internal := rt_type_min_one(s)
			if internal {
				if mb.hitend && mb.partial > 1 do return done(s, PCRE2_ERROR_PARTIAL)
				return done(s, PCRE2_ERROR_INTERNAL)
			}
			if !ok do return rreturn(s, MATCH_NOMATCH)
		case:
			ok, internal := rt_prop_one(s, rt_proptype(s))
			if internal do return done(s, PCRE2_ERROR_INTERNAL)
			if !ok do return rreturn(s, MATCH_NOMATCH)
		}
		return rmatch(s, f.ecode, resume)

	// the maximizing backtracking loops
	case RM222:
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		f.eptr -= 1
		if s.utf {
			for S[f.eptr] & 0xc0 == 0x80 do f.eptr -= 1
		}
		return rt_back_head(s, RM222)

	case RM220:
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		f.eptr -= 1
		fc: u32
		if !s.utf {
			fc = u32(S[f.eptr])
		} else {
			for S[f.eptr] & 0xc0 == 0x80 do f.eptr -= 1
			fc = GETCHAR(S, f.eptr)
		}
		rgb := ucd_graphbreak(fc)
		for {
			if f.eptr <= f.temp_sptr[Lstart_eptr] do break
			fptr := f.eptr - 1
			if !s.utf {
				fc = u32(S[fptr])
			} else {
				for S[fptr] & 0xc0 == 0x80 do fptr -= 1
				fc = GETCHAR(S, fptr)
			}
			lgb := ucd_graphbreak(fc)
			if ucp_gbtable[lgb] & (1 << rgb) == 0 do break
			f.eptr = fptr
			rgb = lgb
		}
		return rt_back_head(s, RM220)

	case RM221:
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		f.eptr -= 1
		for S[f.eptr] & 0xc0 == 0x80 do f.eptr -= 1
		if f.temp_32[Lctype] == OP_ANYNL && f.eptr > f.temp_sptr[Lstart_eptr] && S[f.eptr] == CHAR_NL && S[f.eptr - 1] == CHAR_CR do f.eptr -= 1
		return rt_back_head(s, RM221)

	case RM34:
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		f.eptr -= 1
		if f.temp_32[Lctype] == OP_ANYNL && f.eptr > f.temp_sptr[Lstart_eptr] && S[f.eptr] == CHAR_LF && S[f.eptr - 1] == CHAR_CR do f.eptr -= 1
		return rt_back_head(s, RM34)
	}
	return done(s, PCRE2_ERROR_INTERNAL)
}
