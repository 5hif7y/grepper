// pcre2_match.c (PCRE2 10.43), part 2: single characters and their repeats, classes,
// character types and Unicode properties. Each procedure is entered with resume 0 for the
// opcode, or with the RMn of the RMATCH it left from. BSD-3-Clause, src/pcre2/LICENCE.
package pcre2

// the frame's short-term fields under the C's local names
@(private) Lstart_eptr :: 0 // temp_sptr[0]
@(private) Lcharptr :: 1 // temp_sptr[1]
@(private) Lmin :: 0 // temp_32[0]
@(private) Lmax :: 1 // temp_32[1]
@(private) Lc :: 2 // temp_32[2]
@(private) Loc :: 3 // temp_32[3]

// OP_CHAR
op_char :: proc(s: ^Match_State) -> Action {
	f := s.f
	mb := s.mb
	C := s.code
	S := s.subj
	if s.utf {
		f.ecode += 1
		_, l := GETCHARLEN(C, f.ecode)
		f.length = uint(l)
		if f.length > uint(mb.end_subject - f.eptr) {
			if check_partial(s) do return done(s, PCRE2_ERROR_PARTIAL) // Not SCHECK_PARTIAL()
			return rreturn(s, MATCH_NOMATCH)
		}
		for ; f.length > 0; f.length -= 1 {
			a := C[f.ecode]
			f.ecode += 1
			b := S[f.eptr]
			f.eptr += 1
			if a != b do return rreturn(s, MATCH_NOMATCH)
		}
	} else {
		if mb.end_subject - f.eptr < 1 {
			if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
			return rreturn(s, MATCH_NOMATCH)
		}
		b := S[f.eptr]
		f.eptr += 1
		if C[f.ecode + 1] != b do return rreturn(s, MATCH_NOMATCH)
		f.ecode += 2
	}
	return .Next
}

// OP_CHARI
op_chari :: proc(s: ^Match_State) -> Action {
	f := s.f
	mb := s.mb
	C := s.code
	S := s.subj
	if f.eptr >= mb.end_subject {
		if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
		return rreturn(s, MATCH_NOMATCH)
	}
	if s.utf {
		f.ecode += 1
		fc, l := GETCHARLEN(C, f.ecode)
		f.length = uint(l)
		if fc < 128 {
			cc := S[f.eptr]
			if mb.lcc[fc] != mb.lcc[cc] do return rreturn(s, MATCH_NOMATCH)
			f.ecode += 1
			f.eptr += 1
		} else {
			dc := GETCHARINC(S, &f.eptr)
			f.ecode += int(f.length)
			if dc != fc && dc != ucd_othercase(fc) do return rreturn(s, MATCH_NOMATCH)
		}
	} else if s.ucp {
		cc := u32(S[f.eptr])
		fc := u32(C[f.ecode + 1])
		if fc < 128 {
			if mb.lcc[fc] != mb.lcc[cc] do return rreturn(s, MATCH_NOMATCH)
		} else {
			if cc != fc && cc != ucd_othercase(fc) do return rreturn(s, MATCH_NOMATCH)
		}
		f.eptr += 1
		f.ecode += 2
	} else {
		if mb.lcc[C[f.ecode + 1]] != mb.lcc[S[f.eptr]] do return rreturn(s, MATCH_NOMATCH)
		f.eptr += 1
		f.ecode += 2
	}
	return .Next
}

// OP_NOT, OP_NOTI
op_not :: proc(s: ^Match_State) -> Action {
	f := s.f
	mb := s.mb
	C := s.code
	S := s.subj
	if f.eptr >= mb.end_subject {
		if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
		return rreturn(s, MATCH_NOMATCH)
	}
	if s.utf {
		f.ecode += 1
		ch := GETCHARINC(C, &f.ecode)
		fc := GETCHARINC(S, &f.eptr)
		if ch == fc {
			return rreturn(s, MATCH_NOMATCH) // Caseful match
		} else if f.op == OP_NOTI {
			if ch > 127 do ch = ucd_othercase(ch)
			else do ch = u32(mb.fcc[ch])
			if ch == fc do return rreturn(s, MATCH_NOMATCH)
		}
	} else if s.ucp {
		fc := u32(S[f.eptr])
		f.eptr += 1
		ch := u32(C[f.ecode + 1])
		f.ecode += 2
		if ch == fc {
			return rreturn(s, MATCH_NOMATCH)
		} else if f.op == OP_NOTI {
			if ch > 127 do ch = ucd_othercase(ch)
			else do ch = u32(mb.fcc[ch])
			if ch == fc do return rreturn(s, MATCH_NOMATCH)
		}
	} else {
		ch := u32(C[f.ecode + 1])
		fc := u32(S[f.eptr])
		f.eptr += 1
		if ch == fc || (f.op == OP_NOTI && u32(mb.fcc[ch]) == fc) do return rreturn(s, MATCH_NOMATCH)
		f.ecode += 2
	}
	return .Next
}

// memcmp(S[at:], C[from:], n) == 0
@(private)
eq_bytes :: #force_inline proc(S: []u8, at: int, C: []u8, from: int, n: int) -> bool {
	for k in 0 ..< n {
		if S[at + k] != C[from + k] do return false
	}
	return true
}

// one repeated multi-code-unit character at eptr (the character or its other case in occu)
@(private)
match_wide_char :: #force_inline proc(s: ^Match_State) -> bool {
	f := s.f
	mb := s.mb
	if f.eptr <= mb.end_subject - int(f.length) && eq_bytes(s.subj, f.eptr, s.code, f.temp_sptr[Lcharptr], int(f.length)) {
		f.eptr += int(f.length)
		return true
	}
	if f.temp_size > 0 && f.eptr <= mb.end_subject - int(f.temp_size) && eq_bytes(s.subj, f.eptr, f.occu[:], 0, int(f.temp_size)) {
		f.eptr += int(f.temp_size)
		return true
	}
	return false
}

// OP_EXACT .. OP_MINQUERYI, OP_POS*: a single character repeated (REPEATCHAR)
op_repeatchar :: proc(s: ^Match_State, resume: u8) -> Action {
	f := s.f
	mb := s.mb
	C := s.code
	S := s.subj

	switch resume {
	case 0:
		reptype: u32 = REPTYPE_MAX
		switch u32(f.op) {
		case OP_EXACT, OP_EXACTI:
			f.temp_32[Lmin] = GET2(C, f.ecode + 1)
			f.temp_32[Lmax] = f.temp_32[Lmin]
			f.ecode += 1 + IMM2_SIZE
		case OP_POSUPTO, OP_POSUPTOI:
			reptype = REPTYPE_POS
			f.temp_32[Lmin] = 0
			f.temp_32[Lmax] = GET2(C, f.ecode + 1)
			f.ecode += 1 + IMM2_SIZE
		case OP_UPTO, OP_UPTOI:
			reptype = REPTYPE_MAX
			f.temp_32[Lmin] = 0
			f.temp_32[Lmax] = GET2(C, f.ecode + 1)
			f.ecode += 1 + IMM2_SIZE
		case OP_MINUPTO, OP_MINUPTOI:
			reptype = REPTYPE_MIN
			f.temp_32[Lmin] = 0
			f.temp_32[Lmax] = GET2(C, f.ecode + 1)
			f.ecode += 1 + IMM2_SIZE
		case OP_POSSTAR, OP_POSSTARI:
			reptype = REPTYPE_POS
			f.temp_32[Lmin] = 0
			f.temp_32[Lmax] = UINT32_MAX
			f.ecode += 1
		case OP_POSPLUS, OP_POSPLUSI:
			reptype = REPTYPE_POS
			f.temp_32[Lmin] = 1
			f.temp_32[Lmax] = UINT32_MAX
			f.ecode += 1
		case OP_POSQUERY, OP_POSQUERYI:
			reptype = REPTYPE_POS
			f.temp_32[Lmin] = 0
			f.temp_32[Lmax] = 1
			f.ecode += 1
		case:
			fc := u32(C[f.ecode]) - (u32(f.op) < OP_STARI ? OP_STAR : OP_STARI)
			f.ecode += 1
			f.temp_32[Lmin] = rep_min[fc]
			f.temp_32[Lmax] = rep_max[fc]
			reptype = rep_typ[fc]
		}

		// REPEATCHAR
		if s.utf {
			f.temp_sptr[Lcharptr] = f.ecode
			fc, l := GETCHARLEN(C, f.ecode)
			f.length = uint(l)
			f.ecode += int(f.length)

			if f.length > 1 {
				othercase: u32
				if u32(f.op) >= OP_STARI {
					othercase = ucd_othercase(fc)
				}
				if u32(f.op) >= OP_STARI && othercase != fc {
					f.temp_size = uint(ord2utf(othercase, f.occu[:], 0))
				} else {
					f.temp_size = 0
				}
				for i: u32 = 1; i <= f.temp_32[Lmin]; i += 1 {
					if !match_wide_char(s) {
						if check_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
						return rreturn(s, MATCH_NOMATCH)
					}
				}
				if f.temp_32[Lmin] == f.temp_32[Lmax] do return .Next
				if reptype == REPTYPE_MIN do return rmatch(s, f.ecode, RM202)
				f.temp_sptr[Lstart_eptr] = f.eptr
				for i := f.temp_32[Lmin]; i < f.temp_32[Lmax]; i += 1 {
					if !match_wide_char(s) {
						if check_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
						break
					}
				}
				if reptype != REPTYPE_POS {
					if f.eptr <= f.temp_sptr[Lstart_eptr] do return .Next
					return rmatch(s, f.ecode, RM203)
				}
				return .Next
			}
			f.temp_32[Lc] = fc
		} else {
			f.temp_32[Lc] = u32(C[f.ecode])
			f.ecode += 1
		}

		if u32(f.op) >= OP_STARI { // Caseless
			if s.ucp && !s.utf && f.temp_32[Lc] > 127 {
				f.temp_32[Loc] = ucd_othercase(f.temp_32[Lc])
			} else {
				f.temp_32[Loc] = u32(mb.fcc[f.temp_32[Lc]])
			}
			for i: u32 = 1; i <= f.temp_32[Lmin]; i += 1 {
				if f.eptr >= mb.end_subject {
					if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
					return rreturn(s, MATCH_NOMATCH)
				}
				cc := u32(S[f.eptr])
				if f.temp_32[Lc] != cc && f.temp_32[Loc] != cc do return rreturn(s, MATCH_NOMATCH)
				f.eptr += 1
			}
			if f.temp_32[Lmin] == f.temp_32[Lmax] do return .Next
			if reptype == REPTYPE_MIN do return rmatch(s, f.ecode, RM25)
			f.temp_sptr[Lstart_eptr] = f.eptr
			for i := f.temp_32[Lmin]; i < f.temp_32[Lmax]; i += 1 {
				if f.eptr >= mb.end_subject {
					if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
					break
				}
				cc := u32(S[f.eptr])
				if f.temp_32[Lc] != cc && f.temp_32[Loc] != cc do break
				f.eptr += 1
			}
			if reptype != REPTYPE_POS {
				if f.eptr == f.temp_sptr[Lstart_eptr] do return .Next
				return rmatch(s, f.ecode, RM26)
			}
		} else { // Caseful
			for i: u32 = 1; i <= f.temp_32[Lmin]; i += 1 {
				if f.eptr >= mb.end_subject {
					if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
					return rreturn(s, MATCH_NOMATCH)
				}
				b := u32(S[f.eptr]) // UCHAR21INCTEST: one code unit
				f.eptr += 1
				if f.temp_32[Lc] != b do return rreturn(s, MATCH_NOMATCH)
			}
			if f.temp_32[Lmin] == f.temp_32[Lmax] do return .Next
			if reptype == REPTYPE_MIN do return rmatch(s, f.ecode, RM27)
			f.temp_sptr[Lstart_eptr] = f.eptr
			for i := f.temp_32[Lmin]; i < f.temp_32[Lmax]; i += 1 {
				if f.eptr >= mb.end_subject {
					if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
					break
				}
				if f.temp_32[Lc] != u32(S[f.eptr]) do break
				f.eptr += 1
			}
			if reptype != REPTYPE_POS {
				if f.eptr <= f.temp_sptr[Lstart_eptr] do return .Next
				return rmatch(s, f.ecode, RM28)
			}
		}
		return .Next

	case RM202:
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		m := f.temp_32[Lmin]
		f.temp_32[Lmin] += 1
		if m >= f.temp_32[Lmax] do return rreturn(s, MATCH_NOMATCH)
		if !match_wide_char(s) {
			if check_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
			return rreturn(s, MATCH_NOMATCH)
		}
		return rmatch(s, f.ecode, RM202)

	case RM203:
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		f.eptr -= 1
		for S[f.eptr] & 0xc0 == 0x80 do f.eptr -= 1 // BACKCHAR
		if f.eptr <= f.temp_sptr[Lstart_eptr] do return .Next
		return rmatch(s, f.ecode, RM203)

	case RM25:
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		m := f.temp_32[Lmin]
		f.temp_32[Lmin] += 1
		if m >= f.temp_32[Lmax] do return rreturn(s, MATCH_NOMATCH)
		if f.eptr >= mb.end_subject {
			if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
			return rreturn(s, MATCH_NOMATCH)
		}
		cc := u32(S[f.eptr])
		if f.temp_32[Lc] != cc && f.temp_32[Loc] != cc do return rreturn(s, MATCH_NOMATCH)
		f.eptr += 1
		return rmatch(s, f.ecode, RM25)

	case RM26:
		f.eptr -= 1
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		if f.eptr == f.temp_sptr[Lstart_eptr] do return .Next
		return rmatch(s, f.ecode, RM26)

	case RM27:
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		m := f.temp_32[Lmin]
		f.temp_32[Lmin] += 1
		if m >= f.temp_32[Lmax] do return rreturn(s, MATCH_NOMATCH)
		if f.eptr >= mb.end_subject {
			if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
			return rreturn(s, MATCH_NOMATCH)
		}
		b := u32(S[f.eptr]) // UCHAR21INCTEST: one code unit
		f.eptr += 1
		if f.temp_32[Lc] != b do return rreturn(s, MATCH_NOMATCH)
		return rmatch(s, f.ecode, RM27)

	case RM28:
		f.eptr -= 1
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		if f.eptr <= f.temp_sptr[Lstart_eptr] do return .Next
		return rmatch(s, f.ecode, RM28)
	}
	return done(s, PCRE2_ERROR_INTERNAL)
}

// OP_NOTEXACT .. OP_NOTMINQUERYI, OP_NOTPOS*: a negated single character repeated
op_repeatnotchar :: proc(s: ^Match_State, resume: u8) -> Action {
	f := s.f
	mb := s.mb
	C := s.code
	S := s.subj
	lc := &f.temp_32[Lc]
	loc := &f.temp_32[Loc]

	switch resume {
	case 0:
		reptype: u32 = REPTYPE_MAX
		switch u32(f.op) {
		case OP_NOTEXACT, OP_NOTEXACTI:
			f.temp_32[Lmin] = GET2(C, f.ecode + 1)
			f.temp_32[Lmax] = f.temp_32[Lmin]
			f.ecode += 1 + IMM2_SIZE
		case OP_NOTUPTO, OP_NOTUPTOI:
			f.temp_32[Lmin] = 0
			f.temp_32[Lmax] = GET2(C, f.ecode + 1)
			reptype = REPTYPE_MAX
			f.ecode += 1 + IMM2_SIZE
		case OP_NOTMINUPTO, OP_NOTMINUPTOI:
			f.temp_32[Lmin] = 0
			f.temp_32[Lmax] = GET2(C, f.ecode + 1)
			reptype = REPTYPE_MIN
			f.ecode += 1 + IMM2_SIZE
		case OP_NOTPOSSTAR, OP_NOTPOSSTARI:
			reptype = REPTYPE_POS
			f.temp_32[Lmin] = 0
			f.temp_32[Lmax] = UINT32_MAX
			f.ecode += 1
		case OP_NOTPOSPLUS, OP_NOTPOSPLUSI:
			reptype = REPTYPE_POS
			f.temp_32[Lmin] = 1
			f.temp_32[Lmax] = UINT32_MAX
			f.ecode += 1
		case OP_NOTPOSQUERY, OP_NOTPOSQUERYI:
			reptype = REPTYPE_POS
			f.temp_32[Lmin] = 0
			f.temp_32[Lmax] = 1
			f.ecode += 1
		case OP_NOTPOSUPTO, OP_NOTPOSUPTOI:
			reptype = REPTYPE_POS
			f.temp_32[Lmin] = 0
			f.temp_32[Lmax] = GET2(C, f.ecode + 1)
			f.ecode += 1 + IMM2_SIZE
		case:
			fc := u32(C[f.ecode]) - (u32(f.op) >= OP_NOTSTARI ? OP_NOTSTARI : OP_NOTSTAR)
			f.ecode += 1
			f.temp_32[Lmin] = rep_min[fc]
			f.temp_32[Lmax] = rep_max[fc]
			reptype = rep_typ[fc]
		}

		// REPEATNOTCHAR
		lc^ = GETCHARINCTEST(C, &f.ecode, s.utf)
		if u32(f.op) >= OP_NOTSTARI { // Caseless
			if (s.utf || s.ucp) && lc^ > 127 {
				loc^ = ucd_othercase(lc^)
			} else {
				loc^ = u32(mb.fcc[lc^])
			}
			if s.utf {
				for i: u32 = 1; i <= f.temp_32[Lmin]; i += 1 {
					if f.eptr >= mb.end_subject {
						if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
						return rreturn(s, MATCH_NOMATCH)
					}
					d := GETCHARINC(S, &f.eptr)
					if lc^ == d || loc^ == d do return rreturn(s, MATCH_NOMATCH)
				}
			} else {
				for i: u32 = 1; i <= f.temp_32[Lmin]; i += 1 {
					if f.eptr >= mb.end_subject {
						if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
						return rreturn(s, MATCH_NOMATCH)
					}
					if lc^ == u32(S[f.eptr]) || loc^ == u32(S[f.eptr]) do return rreturn(s, MATCH_NOMATCH)
					f.eptr += 1
				}
			}
			if f.temp_32[Lmin] == f.temp_32[Lmax] do return .Next
			if reptype == REPTYPE_MIN {
				return rmatch(s, f.ecode, s.utf ? RM204 : RM29)
			}
			f.temp_sptr[Lstart_eptr] = f.eptr
			if s.utf {
				for i := f.temp_32[Lmin]; i < f.temp_32[Lmax]; i += 1 {
					if f.eptr >= mb.end_subject {
						if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
						break
					}
					d, l := GETCHARLEN(S, f.eptr)
					if lc^ == d || loc^ == d do break
					f.eptr += l
				}
				if reptype != REPTYPE_POS {
					if f.eptr <= f.temp_sptr[Lstart_eptr] do return .Next
					return rmatch(s, f.ecode, RM205)
				}
			} else {
				for i := f.temp_32[Lmin]; i < f.temp_32[Lmax]; i += 1 {
					if f.eptr >= mb.end_subject {
						if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
						break
					}
					if lc^ == u32(S[f.eptr]) || loc^ == u32(S[f.eptr]) do break
					f.eptr += 1
				}
				if reptype != REPTYPE_POS {
					if f.eptr == f.temp_sptr[Lstart_eptr] do return .Next
					return rmatch(s, f.ecode, RM30)
				}
			}
		} else { // Caseful
			if s.utf {
				for i: u32 = 1; i <= f.temp_32[Lmin]; i += 1 {
					if f.eptr >= mb.end_subject {
						if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
						return rreturn(s, MATCH_NOMATCH)
					}
					d := GETCHARINC(S, &f.eptr)
					if lc^ == d do return rreturn(s, MATCH_NOMATCH)
				}
			} else {
				for i: u32 = 1; i <= f.temp_32[Lmin]; i += 1 {
					if f.eptr >= mb.end_subject {
						if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
						return rreturn(s, MATCH_NOMATCH)
					}
					b := u32(S[f.eptr])
					f.eptr += 1
					if lc^ == b do return rreturn(s, MATCH_NOMATCH)
				}
			}
			if f.temp_32[Lmin] == f.temp_32[Lmax] do return .Next
			if reptype == REPTYPE_MIN {
				return rmatch(s, f.ecode, s.utf ? RM206 : RM31)
			}
			f.temp_sptr[Lstart_eptr] = f.eptr
			if s.utf {
				for i := f.temp_32[Lmin]; i < f.temp_32[Lmax]; i += 1 {
					if f.eptr >= mb.end_subject {
						if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
						break
					}
					d, l := GETCHARLEN(S, f.eptr)
					if lc^ == d do break
					f.eptr += l
				}
				if reptype != REPTYPE_POS {
					if f.eptr <= f.temp_sptr[Lstart_eptr] do return .Next
					return rmatch(s, f.ecode, RM207)
				}
			} else {
				for i := f.temp_32[Lmin]; i < f.temp_32[Lmax]; i += 1 {
					if f.eptr >= mb.end_subject {
						if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
						break
					}
					if lc^ == u32(S[f.eptr]) do break
					f.eptr += 1
				}
				if reptype != REPTYPE_POS {
					if f.eptr == f.temp_sptr[Lstart_eptr] do return .Next
					return rmatch(s, f.ecode, RM32)
				}
			}
		}
		return .Next

	case RM204, RM29, RM206, RM31: // minimizing
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		m := f.temp_32[Lmin]
		f.temp_32[Lmin] += 1
		if m >= f.temp_32[Lmax] do return rreturn(s, MATCH_NOMATCH)
		if f.eptr >= mb.end_subject {
			if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
			return rreturn(s, MATCH_NOMATCH)
		}
		switch resume {
		case RM204:
			d := GETCHARINC(S, &f.eptr)
			if lc^ == d || loc^ == d do return rreturn(s, MATCH_NOMATCH)
		case RM29:
			if lc^ == u32(S[f.eptr]) || loc^ == u32(S[f.eptr]) do return rreturn(s, MATCH_NOMATCH)
			f.eptr += 1
		case RM206:
			d := GETCHARINC(S, &f.eptr)
			if lc^ == d do return rreturn(s, MATCH_NOMATCH)
		case RM31:
			b := u32(S[f.eptr])
			f.eptr += 1
			if lc^ == b do return rreturn(s, MATCH_NOMATCH)
		}
		return rmatch(s, f.ecode, resume)

	case RM205, RM207: // maximizing, UTF
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		f.eptr -= 1
		for S[f.eptr] & 0xc0 == 0x80 do f.eptr -= 1 // BACKCHAR
		if f.eptr <= f.temp_sptr[Lstart_eptr] do return .Next
		return rmatch(s, f.ecode, resume)

	case RM30, RM32: // maximizing
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		f.eptr -= 1
		if f.eptr == f.temp_sptr[Lstart_eptr] do return .Next
		return rmatch(s, f.ecode, resume)
	}
	return done(s, PCRE2_ERROR_INTERNAL)
}

// the repeat after a class: Lmin, Lmax and the repeat type, ecode past it
@(private)
class_repeat :: proc(s: ^Match_State) -> u32 {
	f := s.f
	C := s.code
	reptype: u32 = REPTYPE_MAX
	switch u32(C[f.ecode]) {
	case OP_CRSTAR, OP_CRMINSTAR, OP_CRPLUS, OP_CRMINPLUS, OP_CRQUERY, OP_CRMINQUERY, OP_CRPOSSTAR, OP_CRPOSPLUS, OP_CRPOSQUERY:
		fc := u32(C[f.ecode]) - OP_CRSTAR
		f.ecode += 1
		f.temp_32[Lmin] = rep_min[fc]
		f.temp_32[Lmax] = rep_max[fc]
		reptype = rep_typ[fc]
	case OP_CRRANGE, OP_CRMINRANGE, OP_CRPOSRANGE:
		f.temp_32[Lmin] = GET2(C, f.ecode + 1)
		f.temp_32[Lmax] = GET2(C, f.ecode + 1 + IMM2_SIZE)
		if f.temp_32[Lmax] == 0 do f.temp_32[Lmax] = UINT32_MAX
		reptype = rep_typ[u32(C[f.ecode]) - OP_CRSTAR]
		f.ecode += 1 + 2 * IMM2_SIZE
	case:
		f.temp_32[Lmin] = 1
		f.temp_32[Lmax] = 1
	}
	return reptype
}

// whether character fc is in the class whose map is at code[map] (OP_CLASS: no char > 255)
@(private)
in_class :: #force_inline proc(s: ^Match_State, fc: u32) -> bool {
	f := s.f
	if fc > 255 do return f.op != OP_CLASS
	return s.code[f.temp_sptr[1] + int(fc / 8)] & (1 << (fc & 7)) != 0
}

// OP_NCLASS, OP_CLASS
op_class :: proc(s: ^Match_State, resume: u8) -> Action {
	f := s.f
	mb := s.mb
	S := s.subj

	switch resume {
	case 0:
		f.temp_sptr[1] = f.ecode + 1 // Lbyte_map_address
		f.ecode += 1 + 32
		reptype := class_repeat(s)

		if s.utf {
			for i: u32 = 1; i <= f.temp_32[Lmin]; i += 1 {
				if f.eptr >= mb.end_subject {
					if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
					return rreturn(s, MATCH_NOMATCH)
				}
				fc := GETCHARINC(S, &f.eptr)
				if !in_class(s, fc) do return rreturn(s, MATCH_NOMATCH)
			}
		} else {
			for i: u32 = 1; i <= f.temp_32[Lmin]; i += 1 {
				if f.eptr >= mb.end_subject {
					if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
					return rreturn(s, MATCH_NOMATCH)
				}
				fc := u32(S[f.eptr])
				f.eptr += 1
				if !in_class(s, fc) do return rreturn(s, MATCH_NOMATCH)
			}
		}

		if f.temp_32[Lmin] == f.temp_32[Lmax] do return .Next

		if reptype == REPTYPE_MIN {
			return rmatch(s, f.ecode, s.utf ? RM200 : RM23)
		}

		f.temp_sptr[Lstart_eptr] = f.eptr
		if s.utf {
			for i := f.temp_32[Lmin]; i < f.temp_32[Lmax]; i += 1 {
				if f.eptr >= mb.end_subject {
					if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
					break
				}
				fc, l := GETCHARLEN(S, f.eptr)
				if !in_class(s, fc) do break
				f.eptr += l
			}
			if reptype == REPTYPE_POS do return .Next
			return rmatch(s, f.ecode, RM201)
		}
		for i := f.temp_32[Lmin]; i < f.temp_32[Lmax]; i += 1 {
			if f.eptr >= mb.end_subject {
				if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
				break
			}
			fc := u32(S[f.eptr])
			if !in_class(s, fc) do break
			f.eptr += 1
		}
		if reptype == REPTYPE_POS do return .Next
		if f.eptr >= f.temp_sptr[Lstart_eptr] do return rmatch(s, f.ecode, RM24)
		return rreturn(s, MATCH_NOMATCH)

	case RM200, RM23:
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		m := f.temp_32[Lmin]
		f.temp_32[Lmin] += 1
		if m >= f.temp_32[Lmax] do return rreturn(s, MATCH_NOMATCH)
		if f.eptr >= mb.end_subject {
			if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
			return rreturn(s, MATCH_NOMATCH)
		}
		fc: u32
		if resume == RM200 {
			fc = GETCHARINC(S, &f.eptr)
		} else {
			fc = u32(S[f.eptr])
			f.eptr += 1
		}
		if !in_class(s, fc) do return rreturn(s, MATCH_NOMATCH)
		return rmatch(s, f.ecode, resume)

	case RM201:
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		e := f.eptr
		f.eptr -= 1
		if e <= f.temp_sptr[Lstart_eptr] do return rreturn(s, MATCH_NOMATCH)
		for S[f.eptr] & 0xc0 == 0x80 do f.eptr -= 1 // BACKCHAR
		return rmatch(s, f.ecode, RM201)

	case RM24:
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		f.eptr -= 1
		if f.eptr >= f.temp_sptr[Lstart_eptr] do return rmatch(s, f.ecode, RM24)
		return rreturn(s, MATCH_NOMATCH)
	}
	return done(s, PCRE2_ERROR_INTERNAL)
}

// OP_XCLASS
op_xclass :: proc(s: ^Match_State, resume: u8) -> Action {
	f := s.f
	mb := s.mb
	C := s.code
	S := s.subj

	switch resume {
	case 0:
		f.temp_sptr[1] = f.ecode + 1 + LINK_SIZE // Lxclass_data
		f.ecode += int(GET(C, f.ecode + 1))
		reptype := class_repeat(s)

		for i: u32 = 1; i <= f.temp_32[Lmin]; i += 1 {
			if f.eptr >= mb.end_subject {
				if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
				return rreturn(s, MATCH_NOMATCH)
			}
			fc := GETCHARINCTEST(S, &f.eptr, s.utf)
			if !xclass(fc, C, f.temp_sptr[1], s.utf) do return rreturn(s, MATCH_NOMATCH)
		}

		if f.temp_32[Lmin] == f.temp_32[Lmax] do return .Next

		if reptype == REPTYPE_MIN do return rmatch(s, f.ecode, RM100)

		f.temp_sptr[Lstart_eptr] = f.eptr
		for i := f.temp_32[Lmin]; i < f.temp_32[Lmax]; i += 1 {
			if f.eptr >= mb.end_subject {
				if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
				break
			}
			fc, l := GETCHARLENTEST(S, f.eptr, s.utf)
			if !xclass(fc, C, f.temp_sptr[1], s.utf) do break
			f.eptr += l
		}
		if reptype == REPTYPE_POS do return .Next
		return rmatch(s, f.ecode, RM101)

	case RM100:
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		m := f.temp_32[Lmin]
		f.temp_32[Lmin] += 1
		if m >= f.temp_32[Lmax] do return rreturn(s, MATCH_NOMATCH)
		if f.eptr >= mb.end_subject {
			if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
			return rreturn(s, MATCH_NOMATCH)
		}
		fc := GETCHARINCTEST(S, &f.eptr, s.utf)
		if !xclass(fc, C, f.temp_sptr[1], s.utf) do return rreturn(s, MATCH_NOMATCH)
		return rmatch(s, f.ecode, RM100)

	case RM101:
		if s.rrc != MATCH_NOMATCH do return rreturn(s, s.rrc)
		e := f.eptr
		f.eptr -= 1
		if e <= f.temp_sptr[Lstart_eptr] do return rreturn(s, MATCH_NOMATCH)
		if s.utf {
			for S[f.eptr] & 0xc0 == 0x80 do f.eptr -= 1 // BACKCHAR
		}
		return rmatch(s, f.ecode, RM101)
	}
	return done(s, PCRE2_ERROR_INTERNAL)
}

// OP_NOT_DIGIT .. OP_WORDCHAR, OP_ANYNL, OP_(NOT_)HSPACE, OP_(NOT_)VSPACE
op_chartype :: proc(s: ^Match_State) -> Action {
	f := s.f
	mb := s.mb
	S := s.subj
	if f.eptr >= mb.end_subject {
		if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
		return rreturn(s, MATCH_NOMATCH)
	}
	fc := GETCHARINCTEST(S, &f.eptr, s.utf)
	switch u32(f.op) {
	case OP_NOT_DIGIT:
		if fc <= 255 && mb.ctypes[fc] & ctype_digit != 0 do return rreturn(s, MATCH_NOMATCH)
	case OP_DIGIT:
		if fc > 255 || mb.ctypes[fc] & ctype_digit == 0 do return rreturn(s, MATCH_NOMATCH)
	case OP_NOT_WHITESPACE:
		if fc <= 255 && mb.ctypes[fc] & ctype_space != 0 do return rreturn(s, MATCH_NOMATCH)
	case OP_WHITESPACE:
		if fc > 255 || mb.ctypes[fc] & ctype_space == 0 do return rreturn(s, MATCH_NOMATCH)
	case OP_NOT_WORDCHAR:
		if fc <= 255 && mb.ctypes[fc] & ctype_word != 0 do return rreturn(s, MATCH_NOMATCH)
	case OP_WORDCHAR:
		if fc > 255 || mb.ctypes[fc] & ctype_word == 0 do return rreturn(s, MATCH_NOMATCH)
	case OP_ANYNL:
		switch fc {
		case:
			return rreturn(s, MATCH_NOMATCH)
		case CHAR_CR:
			if f.eptr >= mb.end_subject {
				if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
			} else if S[f.eptr] == CHAR_LF {
				f.eptr += 1
			}
		case CHAR_LF:
		case CHAR_VT, CHAR_FF, CHAR_NEL, 0x2028, 0x2029:
			if mb.bsr_convention == PCRE2_BSR_ANYCRLF do return rreturn(s, MATCH_NOMATCH)
		}
	case OP_NOT_HSPACE:
		if is_hspace(fc) do return rreturn(s, MATCH_NOMATCH)
	case OP_HSPACE:
		if !is_hspace(fc) do return rreturn(s, MATCH_NOMATCH)
	case OP_NOT_VSPACE:
		if is_vspace(fc) do return rreturn(s, MATCH_NOMATCH)
	case OP_VSPACE:
		if !is_vspace(fc) do return rreturn(s, MATCH_NOMATCH)
	}
	f.ecode += 1
	return .Next
}

// whether fc has the property (type, value) of a \p item; false with ok false for an
// unknown type (PCRE2_ERROR_INTERNAL)
@(private)
has_prop :: proc(fc: u32, ptype, pvalue: u32) -> (yes: bool, ok: bool) {
	prop := get_ucd(fc)
	switch ptype {
	case PT_ANY:
		return true, true
	case PT_LAMP:
		ct := u32(prop.chartype)
		return ct == ucp_Lu || ct == ucp_Ll || ct == ucp_Lt, true
	case PT_GC:
		return pvalue == ucp_gentype[prop.chartype], true
	case PT_PC:
		return pvalue == u32(prop.chartype), true
	case PT_SC:
		return pvalue == u32(prop.script), true
	case PT_SCX:
		return pvalue == u32(prop.script) || mapbit(ucd_script_sets[:], ucd_scriptx_prop(prop), pvalue), true
	case PT_ALNUM:
		g := ucp_gentype[prop.chartype]
		return g == ucp_L || g == ucp_N, true
	case PT_SPACE, PT_PXSPACE:
		if is_hspace(fc) || is_vspace(fc) do return true, true
		return ucp_gentype[prop.chartype] == ucp_Z, true
	case PT_WORD:
		ct := u32(prop.chartype)
		g := ucp_gentype[ct]
		return g == ucp_L || g == ucp_N || ct == ucp_Mn || ct == ucp_Pc, true
	case PT_CLIST:
		cp := int(pvalue)
		for {
			if fc < ucd_caseless_sets[cp] do return false, true
			if fc == ucd_caseless_sets[cp] do return true, true
			cp += 1
		}
	case PT_UCNC:
		return fc == CHAR_DOLLAR_SIGN || fc == CHAR_COMMERCIAL_AT || fc == CHAR_GRAVE_ACCENT || (fc >= 0xa0 && fc <= 0xd7ff) || fc >= 0xe000, true
	case PT_BIDICL:
		return ucd_bidiclass_prop(prop) == pvalue, true
	case PT_BOOL:
		return mapbit(ucd_boolprop_sets[:], ucd_bprops_prop(prop), pvalue), true
	}
	return false, false
}

// OP_PROP, OP_NOTPROP
op_prop :: proc(s: ^Match_State) -> Action {
	f := s.f
	mb := s.mb
	C := s.code
	if f.eptr >= mb.end_subject {
		if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
		return rreturn(s, MATCH_NOMATCH)
	}
	fc := GETCHARINCTEST(s.subj, &f.eptr, s.utf)
	notmatch := f.op == OP_NOTPROP
	yes, ok := has_prop(fc, u32(C[f.ecode + 1]), u32(C[f.ecode + 2]))
	if !ok do return done(s, PCRE2_ERROR_INTERNAL)
	if yes == notmatch do return rreturn(s, MATCH_NOMATCH)
	f.ecode += 3
	return .Next
}

// OP_EXTUNI
op_extuni :: proc(s: ^Match_State) -> Action {
	f := s.f
	mb := s.mb
	if f.eptr >= mb.end_subject {
		if scheck_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
		return rreturn(s, MATCH_NOMATCH)
	} else {
		fc := GETCHARINCTEST(s.subj, &f.eptr, s.utf)
		f.eptr = extuni(fc, s.subj, f.eptr, 0, mb.end_subject, s.utf, nil)
	}
	if check_partial(s) do return done(s, PCRE2_ERROR_PARTIAL)
	f.ecode += 1
	return .Next
}
