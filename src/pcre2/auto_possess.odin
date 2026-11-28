// pcre2_auto_possess.c (PCRE2 10.43): turns single-character repeats into possessive
// ones where what follows can never match their character. BSD-3-Clause, src/pcre2/LICENCE.
package pcre2

APTROWS :: LAST_AUTOTAB_LEFT_OP - FIRST_AUTOTAB_OP + 1
APTCOLS :: LAST_AUTOTAB_RIGHT_OP - FIRST_AUTOTAB_OP + 1

@(rodata)
autoposstab := [APTROWS][APTCOLS]u8{
	// \D \d \S \s \W \w  . .+ \C \P \p \R \H \h \V \v \X \Z \z  $ $M
	{0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0}, // \D
	{1, 0, 0, 1, 1, 0, 0, 0, 0, 0, 0, 1, 0, 1, 0, 1, 0, 1, 1, 1, 1}, // \d
	{0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 1, 0, 1, 0, 1, 0, 1, 1, 1, 1}, // \S
	{0, 1, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0}, // \s
	{0, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0}, // \W
	{0, 0, 0, 1, 1, 0, 0, 0, 0, 0, 0, 1, 0, 1, 0, 1, 0, 1, 1, 1, 1}, // \w
	{0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 1, 0, 0}, // .
	{0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0}, // .+
	{0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0}, // \C
	{0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0}, // \P
	{0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0}, // \p
	{0, 1, 0, 1, 0, 1, 1, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0}, // \R
	{0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0}, // \H
	{0, 1, 1, 0, 0, 1, 0, 0, 0, 0, 0, 1, 1, 0, 0, 1, 0, 0, 1, 0, 0}, // \h
	{0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 1, 0, 0}, // \V
	{0, 1, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 1, 1, 0, 0, 0, 1, 0, 0}, // \v
	{0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0}, // \X
}

@(rodata)
propposstab := [PT_TABSIZE][PT_TABSIZE]u8{
	// ANY LAMP GC  PC  SC  SCX ALNUM SPACE PXSPACE WORD CLIST UCNC BIDICL BOOL
	{0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0}, // PT_ANY
	{0, 3, 0, 0, 0, 0, 3, 1, 1, 0, 0, 0, 0, 0}, // PT_LAMP
	{0, 0, 2, 4, 0, 0, 9, 10, 10, 11, 0, 0, 0, 0}, // PT_GC
	{0, 0, 5, 2, 0, 0, 15, 16, 16, 17, 0, 0, 0, 0}, // PT_PC
	{0, 0, 0, 0, 2, 2, 0, 0, 0, 0, 0, 0, 0, 0}, // PT_SC
	{0, 0, 0, 0, 2, 2, 0, 0, 0, 0, 0, 0, 0, 0}, // PT_SCX
	{0, 3, 6, 12, 0, 0, 3, 1, 1, 0, 0, 0, 0, 0}, // PT_ALNUM
	{0, 1, 7, 13, 0, 0, 1, 3, 3, 1, 0, 0, 0, 0}, // PT_SPACE
	{0, 1, 7, 13, 0, 0, 1, 3, 3, 1, 0, 0, 0, 0}, // PT_PXSPACE
	{0, 0, 8, 14, 0, 0, 0, 1, 1, 3, 0, 0, 0, 0}, // PT_WORD
	{0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0}, // PT_CLIST
	{0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 3, 0, 0}, // PT_UCNC
	{0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0}, // PT_BIDICL
	{0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0}, // PT_BOOL
}

@(rodata)
catposstab := [7][30]u8{
	// Cc Cf Cn Co Cs Ll Lm Lo Lt Lu Mc Me Mn Nd Nl No Pc Pd Pe Pf Pi Po Ps Sc Sk Sm So Zl Zp Zs
	{0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1}, // C
	{1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1}, // L
	{1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1}, // M
	{1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1}, // N
	{1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1, 1}, // P
	{1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 1, 1, 1}, // S
	{1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0}, // Z
}

@(rodata)
posspropstab := [3][4]u8{
	{ucp_L, ucp_N, ucp_N, ucp_Nl}, // ALNUM, 3rd and 4th values redundant
	{ucp_Z, ucp_Z, ucp_C, ucp_Cc}, // SPACE and PXSPACE, 2nd value redundant
	{ucp_L, ucp_N, ucp_P, ucp_Po}, // WORD
}

// check_char_prop: whether a character next to a property item allows possessifying
check_char_prop :: proc(c: u32, ptype, pdata: u32, negated: bool) -> bool {
	prop := get_ucd(c)
	switch ptype {
	case PT_LAMP:
		return (prop.chartype == ucp_Lu || prop.chartype == ucp_Ll || prop.chartype == ucp_Lt) == negated
	case PT_GC:
		return (pdata == ucp_gentype[prop.chartype]) == negated
	case PT_PC:
		return (pdata == u32(prop.chartype)) == negated
	case PT_SC:
		return (pdata == u32(prop.script)) == negated
	case PT_SCX:
		ok := pdata == u32(prop.script) || mapbit(ucd_script_sets[:], ucd_scriptx_prop(prop), pdata)
		return ok == negated
	case PT_ALNUM:
		return (ucp_gentype[prop.chartype] == ucp_L || ucp_gentype[prop.chartype] == ucp_N) == negated
	case PT_SPACE, PT_PXSPACE:
		if is_hspace(c) || is_vspace(c) do return negated
		return (ucp_gentype[prop.chartype] == ucp_Z) == negated
	case PT_WORD:
		return (ucp_gentype[prop.chartype] == ucp_L || ucp_gentype[prop.chartype] == ucp_N || c == CHAR_UNDERSCORE) == negated
	case PT_CLIST:
		p := int(prop.caseset)
		for {
			if c < ucd_caseless_sets[p] do return !negated
			if c == ucd_caseless_sets[p] do return negated
			p += 1
		}
	case PT_BIDICL:
		return false
	case PT_BOOL:
		return false
	}
	return false
}

// get_repeat_base: the base opcode of a repeated single character (type) opcode
get_repeat_base :: proc "contextless" (c: u32) -> u32 {
	return c > OP_TYPEPOSUPTO ? c : c >= OP_TYPESTAR ? OP_TYPESTAR : c >= OP_NOTSTARI ? OP_NOTSTARI : c >= OP_NOTSTAR ? OP_NOTSTAR : c >= OP_STARI ? OP_STARI : OP_STAR
}

// get_chr_property_list: the properties of the opcode at code[c] into list; the index of
// the next opcode, or -1 when the opcode cannot take part
get_chr_property_list :: proc(code: []u8, c_in: int, utf, ucp: bool, fcc: []u8, list: []u32) -> int {
	cp := c_in
	c := u32(code[cp])
	base: u32
	end: int
	chr: u32

	list[0] = c
	list[1] = 0
	cp += 1

	if c >= OP_STAR && c <= OP_TYPEPOSUPTO {
		base = get_repeat_base(c)
		c -= base - OP_STAR
		if c == OP_UPTO || c == OP_MINUPTO || c == OP_EXACT || c == OP_POSUPTO do cp += IMM2_SIZE
		list[1] = (c != OP_PLUS && c != OP_MINPLUS && c != OP_EXACT && c != OP_POSPLUS) ? 1 : 0
		switch base {
		case OP_STAR:
			list[0] = OP_CHAR
		case OP_STARI:
			list[0] = OP_CHARI
		case OP_NOTSTAR:
			list[0] = OP_NOT
		case OP_NOTSTARI:
			list[0] = OP_NOTI
		case OP_TYPESTAR:
			list[0] = u32(code[cp])
			cp += 1
		}
		c = list[0]
	}

	switch c {
	case OP_NOT_DIGIT, OP_DIGIT, OP_NOT_WHITESPACE, OP_WHITESPACE, OP_NOT_WORDCHAR, OP_WORDCHAR, OP_ANY, OP_ALLANY,
	     OP_ANYNL, OP_NOT_HSPACE, OP_HSPACE, OP_NOT_VSPACE, OP_VSPACE, OP_EXTUNI, OP_EODN, OP_EOD, OP_DOLL, OP_DOLLM:
		return cp

	case OP_CHAR, OP_NOT:
		chr = GETCHARINCTEST(code, &cp, utf)
		list[2] = chr
		list[3] = NOTACHAR
		return cp

	case OP_CHARI, OP_NOTI:
		list[0] = c == OP_CHARI ? OP_CHAR : OP_NOT
		chr = GETCHARINCTEST(code, &cp, utf)
		list[2] = chr
		if chr < 128 || (chr < 256 && !utf && !ucp) {
			list[3] = u32(fcc[chr])
		} else {
			list[3] = ucd_othercase(chr)
		}
		if chr == list[3] {
			list[3] = NOTACHAR
		} else {
			list[4] = NOTACHAR
		}
		return cp

	case OP_PROP, OP_NOTPROP:
		if code[cp] != PT_CLIST {
			list[2] = u32(code[cp])
			list[3] = u32(code[cp + 1])
			return cp + 2
		}
		clist_src := int(code[cp + 1])
		clist_dest := 2
		cp += 2
		for {
			if clist_dest >= 8 {
				list[2] = u32(code[cp])
				list[3] = u32(code[cp + 1])
				return cp
			}
			list[clist_dest] = ucd_caseless_sets[clist_src]
			clist_dest += 1
			v := ucd_caseless_sets[clist_src]
			clist_src += 1
			if v == NOTACHAR do break
		}
		list[0] = c == OP_PROP ? OP_CHAR : OP_NOT
		return cp

	case OP_NCLASS, OP_CLASS, OP_XCLASS:
		if c == OP_XCLASS {
			end = cp + int(GET(code, cp)) - 1
		} else {
			end = cp + 32
		}
		switch u32(code[end]) {
		case OP_CRSTAR, OP_CRMINSTAR, OP_CRQUERY, OP_CRMINQUERY, OP_CRPOSSTAR, OP_CRPOSQUERY:
			list[1] = 1
			end += 1
		case OP_CRPLUS, OP_CRMINPLUS, OP_CRPOSPLUS:
			end += 1
		case OP_CRRANGE, OP_CRMINRANGE, OP_CRPOSRANGE:
			list[1] = GET2(code, end + 1) == 0 ? 1 : 0
			end += 1 + 2 * IMM2_SIZE
		}
		list[2] = u32(end - cp)
		return end
	}
	return -1 // Opcode not accepted
}

// compare_opcodes: whether the base (base_list, ending at base_end) can be possessified
// given what follows at code[c]
compare_opcodes :: proc(code: []u8, c_in: int, utf, ucp: bool, cb: ^Compile_Block, base_list: []u32, base_end: int, rec_limit: ^int) -> bool {
	cp := c_in
	c: u32
	list: [8]u32
	chr_ptr: []u32
	list_ptr: []u32
	list_is_local: bool
	next_code: int
	entered_a_group := false

	rec_limit^ -= 1
	if rec_limit^ <= 0 do return false // Recursion has gone too deep

	for {
		c = u32(code[cp])

		if c == OP_CALLOUT {
			cp += int(OP_lengths[c])
			continue
		}
		if c == OP_CALLOUT_STR {
			cp += int(GET(code, cp + 1 + 2 * LINK_SIZE))
			continue
		}

		if c == OP_ALT {
			for {
				cp += int(GET(code, cp + 1))
				if code[cp] != OP_ALT do break
			}
			c = u32(code[cp])
		}

		switch c {
		case OP_END:
			return base_list[1] != 0

		case OP_KET, OP_KETRPOS:
			if base_list[1] == 0 do return false
			bracode := cp - int(GET(code, cp + 1))
			switch u32(code[bracode]) {
			case OP_CBRA, OP_SCBRA, OP_CBRAPOS, OP_SCBRAPOS:
				if cb.had_recurse do return false
			case OP_SCRIPT_RUN:
				if base_list[0] != OP_CHAR && base_list[0] != OP_CHARI do return false
			case OP_ASSERT, OP_ASSERT_NOT, OP_ONCE:
				return !entered_a_group
			case OP_ASSERTBACK, OP_ASSERTBACK_NOT:
				return code[bracode + 1 + LINK_SIZE] == OP_VREVERSE ? false : !entered_a_group
			case OP_ASSERT_NA, OP_ASSERTBACK_NA:
				return false
			}
			cp += int(OP_lengths[c])
			continue

		case OP_ONCE, OP_BRA, OP_CBRA:
			next_code = cp + int(GET(code, cp + 1))
			cp += int(OP_lengths[c])
			for code[next_code] == OP_ALT {
				if !compare_opcodes(code, cp, utf, ucp, cb, base_list, base_end, rec_limit) do return false
				cp = next_code + 1 + LINK_SIZE
				next_code += int(GET(code, next_code + 1))
			}
			entered_a_group = true
			continue

		case OP_BRAZERO, OP_BRAMINZERO:
			next_code = cp + 1
			if code[next_code] != OP_BRA && code[next_code] != OP_CBRA && code[next_code] != OP_ONCE do return false
			for {
				next_code += int(GET(code, next_code + 1))
				if code[next_code] != OP_ALT do break
			}
			next_code += 1 + LINK_SIZE
			if !compare_opcodes(code, next_code, utf, ucp, cb, base_list, base_end, rec_limit) do return false
			cp += int(OP_lengths[c])
			continue
		}

		cp = get_chr_property_list(code, cp, utf, ucp, cb.fcc, list[:])
		if cp < 0 do return false // Unsupported

		if base_list[0] == OP_CHAR {
			chr_ptr = base_list[2:]
			list_ptr = list[:]
			list_is_local = true
		} else if list[0] == OP_CHAR {
			chr_ptr = list[2:]
			list_ptr = base_list
			list_is_local = false
		} else if base_list[0] == OP_CLASS || list[0] == OP_CLASS || (!utf && (base_list[0] == OP_NCLASS || list[0] == OP_NCLASS)) {
			set1, set2: int // indices in code, or in cbits when set2_cbits
			set2_cbits := false
			if base_list[0] == OP_CLASS || (!utf && base_list[0] == OP_NCLASS) {
				set1 = base_end - int(base_list[2])
				list_ptr = list[:]
				list_is_local = true
			} else {
				set1 = cp - int(list[2])
				list_ptr = base_list
				list_is_local = false
			}

			invert_bits := false
			switch list_ptr[0] {
			case OP_CLASS, OP_NCLASS:
				set2 = (list_is_local ? cp : base_end) - int(list_ptr[2])
			case OP_XCLASS:
				xclass_flags := (list_is_local ? cp : base_end) - int(list_ptr[2]) + LINK_SIZE
				if code[xclass_flags] & XCL_HASPROP != 0 do return false
				if code[xclass_flags] & XCL_MAP == 0 {
					if list[1] == 0 do return code[xclass_flags] & XCL_NOT == 0
					continue // Might be an empty repeat
				}
				set2 = xclass_flags + 1
			case OP_NOT_DIGIT:
				invert_bits = true
				set2 = cbit_digit
				set2_cbits = true
			case OP_DIGIT:
				set2 = cbit_digit
				set2_cbits = true
			case OP_NOT_WHITESPACE:
				invert_bits = true
				set2 = cbit_space
				set2_cbits = true
			case OP_WHITESPACE:
				set2 = cbit_space
				set2_cbits = true
			case OP_NOT_WORDCHAR:
				invert_bits = true
				set2 = cbit_word
				set2_cbits = true
			case OP_WORDCHAR:
				set2 = cbit_word
				set2_cbits = true
			case:
				return false
			}

			s2 := set2_cbits ? cb.cbits : code
			for k in 0 ..< 32 {
				b2 := s2[set2 + k]
				if invert_bits do b2 = ~b2
				if code[set1 + k] & b2 != 0 do return false
			}
			if list[1] == 0 do return true
			continue // Might be an empty repeat
		} else {
			leftop := base_list[0]
			rightop := list[0]
			accepted := false

			if leftop == OP_PROP || leftop == OP_NOTPROP {
				if rightop == OP_EOD {
					accepted = true
				} else if rightop == OP_PROP || rightop == OP_NOTPROP {
					same := leftop == rightop
					lisprop := leftop == OP_PROP
					risprop := rightop == OP_PROP
					bothprop := lisprop && risprop
					n := propposstab[base_list[2]][list[2]]
					switch n {
					case 0:
					case 1:
						accepted = bothprop
					case 2:
						accepted = (base_list[3] == list[3]) != same
					case 3:
						accepted = !same
					case 4:
						accepted = risprop && (catposstab[base_list[3]][list[3]] != 0) == same
					case 5:
						accepted = lisprop && (catposstab[list[3]][base_list[3]] != 0) == same
					case 6, 7, 8:
						p := posspropstab[n - 6]
						accepted = risprop && lisprop == (list[3] != u32(p[0]) && list[3] != u32(p[1]) && (list[3] != u32(p[2]) || !lisprop))
					case 9, 10, 11:
						p := posspropstab[n - 9]
						accepted = lisprop && risprop == (base_list[3] != u32(p[0]) && base_list[3] != u32(p[1]) && (base_list[3] != u32(p[2]) || !risprop))
					case 12, 13, 14:
						p := posspropstab[n - 12]
						accepted = risprop && lisprop == (catposstab[p[0]][list[3]] != 0 && catposstab[p[1]][list[3]] != 0 && (list[3] != u32(p[3]) || !lisprop))
					case 15, 16, 17:
						p := posspropstab[n - 15]
						accepted = lisprop && risprop == (catposstab[p[0]][base_list[3]] != 0 && catposstab[p[1]][base_list[3]] != 0 && (base_list[3] != u32(p[3]) || !risprop))
					}
				}
			} else {
				accepted = leftop >= FIRST_AUTOTAB_OP && leftop <= LAST_AUTOTAB_LEFT_OP && rightop >= FIRST_AUTOTAB_OP &&
					rightop <= LAST_AUTOTAB_RIGHT_OP && autoposstab[leftop - FIRST_AUTOTAB_OP][rightop - FIRST_AUTOTAB_OP] != 0
			}

			if !accepted do return false
			if list[1] == 0 do return true
			continue // Might be an empty repeat
		}

		// one of the items is a small character list: check each character against the other
		ci := 0
		for {
			chr := chr_ptr[ci]
			switch list_ptr[0] {
			case OP_CHAR:
				o := 2
				for {
					if chr == list_ptr[o] do return false
					o += 1
					if list_ptr[o] == NOTACHAR do break
				}
			case OP_NOT:
				o := 2
				for {
					if chr == list_ptr[o] do break
					o += 1
					if list_ptr[o] == NOTACHAR do break
				}
				if list_ptr[o] == NOTACHAR do return false // Not found
			case OP_DIGIT:
				if chr < 256 && cb.ctypes[chr] & ctype_digit != 0 do return false
			case OP_NOT_DIGIT:
				if chr > 255 || cb.ctypes[chr] & ctype_digit == 0 do return false
			case OP_WHITESPACE:
				if chr < 256 && cb.ctypes[chr] & ctype_space != 0 do return false
			case OP_NOT_WHITESPACE:
				if chr > 255 || cb.ctypes[chr] & ctype_space == 0 do return false
			case OP_WORDCHAR:
				if chr < 255 && cb.ctypes[chr] & ctype_word != 0 do return false
			case OP_NOT_WORDCHAR:
				if chr > 255 || cb.ctypes[chr] & ctype_word == 0 do return false
			case OP_HSPACE:
				if is_hspace(chr) do return false
			case OP_NOT_HSPACE:
				if !is_hspace(chr) do return false
			case OP_ANYNL, OP_VSPACE:
				if is_vspace(chr) do return false
			case OP_NOT_VSPACE:
				if !is_vspace(chr) do return false
			case OP_DOLL, OP_EODN:
				switch chr {
				case CHAR_CR, CHAR_LF, CHAR_VT, CHAR_FF, CHAR_NEL, 0x2028, 0x2029:
					return false
				}
			case OP_EOD: // Can always possessify before \z
			case OP_PROP, OP_NOTPROP:
				if !check_char_prop(chr, list_ptr[2], list_ptr[3], list_ptr[0] == OP_NOTPROP) do return false
			case OP_NCLASS, OP_CLASS:
				if list_ptr[0] == OP_NCLASS && chr > 255 do return false
				if chr > 255 do break
				class_bitset := (list_is_local ? cp : base_end) - int(list_ptr[2])
				if code[class_bitset + int(chr >> 3)] & (1 << (chr & 7)) != 0 do return false
			case OP_XCLASS:
				if xclass(chr, code, (list_is_local ? cp : base_end) - int(list_ptr[2]) + LINK_SIZE, utf) do return false
			case:
				return false
			}
			ci += 1
			if chr_ptr[ci] == NOTACHAR do break
		}

		if list[1] == 0 do return true
	}
}

// auto_possessify: replaces single character iterations with possessive ones where
// possible. -1 for a non-existent opcode
auto_possessify :: proc(code: []u8, start: int, cb: ^Compile_Block) -> int {
	cp := start
	c: u32
	end: int
	repeat_opcode: int
	list: [8]u32
	rec_limit := 1000
	utf := cb.external_options & PCRE2_UTF != 0
	ucp := cb.external_options & PCRE2_UCP != 0

	for {
		c = u32(code[cp])
		if c >= OP_TABLE_LENGTH do return -1 // Something gone wrong

		if c >= OP_STAR && c <= OP_TYPEPOSUPTO {
			c -= get_repeat_base(c) - OP_STAR
			end = c <= OP_MINUPTO ? get_chr_property_list(code, cp, utf, ucp, cb.fcc, list[:]) : -1
			list[1] = (c == OP_STAR || c == OP_PLUS || c == OP_QUERY || c == OP_UPTO) ? 1 : 0

			if end >= 0 && compare_opcodes(code, end, utf, ucp, cb, list[:], end, &rec_limit) {
				switch c {
				case OP_STAR:
					code[cp] += OP_POSSTAR - OP_STAR
				case OP_MINSTAR:
					code[cp] += OP_POSSTAR - OP_MINSTAR
				case OP_PLUS:
					code[cp] += OP_POSPLUS - OP_PLUS
				case OP_MINPLUS:
					code[cp] += OP_POSPLUS - OP_MINPLUS
				case OP_QUERY:
					code[cp] += OP_POSQUERY - OP_QUERY
				case OP_MINQUERY:
					code[cp] += OP_POSQUERY - OP_MINQUERY
				case OP_UPTO:
					code[cp] += OP_POSUPTO - OP_UPTO
				case OP_MINUPTO:
					code[cp] += OP_POSUPTO - OP_MINUPTO
				}
			}
			c = u32(code[cp])
		} else if c == OP_CLASS || c == OP_NCLASS || c == OP_XCLASS {
			if c == OP_XCLASS {
				repeat_opcode = cp + int(GET(code, cp + 1))
			} else {
				repeat_opcode = cp + 1 + 32
			}
			c = u32(code[repeat_opcode])
			if c >= OP_CRSTAR && c <= OP_CRMINRANGE {
				end = get_chr_property_list(code, cp, utf, ucp, cb.fcc, list[:])
				list[1] = c & 1 == 0 ? 1 : 0
				if end >= 0 && compare_opcodes(code, end, utf, ucp, cb, list[:], end, &rec_limit) {
					switch c {
					case OP_CRSTAR, OP_CRMINSTAR:
						code[repeat_opcode] = OP_CRPOSSTAR
					case OP_CRPLUS, OP_CRMINPLUS:
						code[repeat_opcode] = OP_CRPOSPLUS
					case OP_CRQUERY, OP_CRMINQUERY:
						code[repeat_opcode] = OP_CRPOSQUERY
					case OP_CRRANGE, OP_CRMINRANGE:
						code[repeat_opcode] = OP_CRPOSRANGE
					}
				}
			}
			c = u32(code[cp])
		}

		switch c {
		case OP_END:
			return 0
		case OP_TYPESTAR, OP_TYPEMINSTAR, OP_TYPEPLUS, OP_TYPEMINPLUS, OP_TYPEQUERY, OP_TYPEMINQUERY,
		     OP_TYPEPOSSTAR, OP_TYPEPOSPLUS, OP_TYPEPOSQUERY:
			if code[cp + 1] == OP_PROP || code[cp + 1] == OP_NOTPROP do cp += 2
		case OP_TYPEUPTO, OP_TYPEMINUPTO, OP_TYPEEXACT, OP_TYPEPOSUPTO:
			if code[cp + 1 + IMM2_SIZE] == OP_PROP || code[cp + 1 + IMM2_SIZE] == OP_NOTPROP do cp += 2
		case OP_CALLOUT_STR:
			cp += int(GET(code, cp + 1 + 2 * LINK_SIZE))
		case OP_XCLASS:
			cp += int(GET(code, cp + 1))
		case OP_MARK, OP_COMMIT_ARG, OP_PRUNE_ARG, OP_SKIP_ARG, OP_THEN_ARG:
			cp += int(code[cp + 1])
		}

		cp += int(OP_lengths[c])

		if utf && op_has_char(c) {
			if HAS_EXTRALEN(u32(code[cp - 1])) do cp += int(GET_EXTRALEN(u32(code[cp - 1])))
		}
	}
}
