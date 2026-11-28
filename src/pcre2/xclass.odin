// pcre2_xclass.c (PCRE2 10.43): matching a character against an extended class.
// BSD-3-Clause, src/pcre2/LICENCE.
package pcre2

// The horizontal and vertical white space of HSPACE_CASES and VSPACE_CASES
is_hspace :: #force_inline proc "contextless" (c: u32) -> bool {
	switch c {
	case CHAR_HT, CHAR_SPACE, CHAR_NBSP, 0x1680, 0x180e, 0x2000 ..= 0x200A, 0x202f, 0x205f, 0x3000:
		return true
	}
	return false
}

is_vspace :: #force_inline proc "contextless" (c: u32) -> bool {
	switch c {
	case CHAR_LF, CHAR_VT, CHAR_FF, CHAR_CR, CHAR_NEL, 0x2028, 0x2029:
		return true
	}
	return false
}

// xclass: whether c matches the class data at code[data] (its flags byte). In the 8-bit
// library utf is always TRUE here
xclass :: proc(c: u32, code: []u8, data_in: int, utf_in: bool) -> bool {
	data := data_in
	negated := code[data] & XCL_NOT != 0

	if c < 256 {
		if code[data] & XCL_HASPROP == 0 {
			if code[data] & XCL_MAP == 0 do return negated
			return code[data + 1 + int(c / 8)] & (1 << (c & 7)) != 0
		}
		if code[data] & XCL_MAP != 0 && code[data + 1 + int(c / 8)] & (1 << (c & 7)) != 0 do return !negated
	}

	flags := code[data]
	data += 1
	if flags & XCL_MAP != 0 do data += 32

	for {
		t := u32(code[data])
		data += 1
		if t == XCL_END do break
		x, y: u32
		if t == XCL_SINGLE {
			x = GETCHARINC(code, &data)
			if c == x do return !negated
		} else if t == XCL_RANGE {
			x = GETCHARINC(code, &data)
			y = GETCHARINC(code, &data)
			if c >= x && c <= y do return !negated
		} else { // XCL_PROP & XCL_NOTPROP
			chartype: u32
			prop := get_ucd(c)
			isprop := t == XCL_PROP
			ok: bool
			d1 := u32(code[data + 1])
			switch u32(code[data]) {
			case PT_ANY:
				if isprop do return !negated
			case PT_LAMP:
				chartype = u32(prop.chartype)
				if (chartype == ucp_Lu || chartype == ucp_Ll || chartype == ucp_Lt) == isprop do return !negated
			case PT_GC:
				if (d1 == ucp_gentype[prop.chartype]) == isprop do return !negated
			case PT_PC:
				if (d1 == u32(prop.chartype)) == isprop do return !negated
			case PT_SC:
				if (d1 == u32(prop.script)) == isprop do return !negated
			case PT_SCX:
				ok = d1 == u32(prop.script) || mapbit(ucd_script_sets[:], ucd_scriptx_prop(prop), d1)
				if ok == isprop do return !negated
			case PT_ALNUM:
				chartype = u32(prop.chartype)
				if (ucp_gentype[chartype] == ucp_L || ucp_gentype[chartype] == ucp_N) == isprop do return !negated
			case PT_SPACE, PT_PXSPACE:
				if is_hspace(c) || is_vspace(c) {
					if isprop do return !negated
				} else {
					if (ucp_gentype[prop.chartype] == ucp_Z) == isprop do return !negated
				}
			case PT_WORD:
				chartype = u32(prop.chartype)
				if (ucp_gentype[chartype] == ucp_L || ucp_gentype[chartype] == ucp_N || chartype == ucp_Mn || chartype == ucp_Pc) == isprop do return !negated
			case PT_UCNC:
				if c < 0xa0 {
					if (c == CHAR_DOLLAR_SIGN || c == CHAR_COMMERCIAL_AT || c == CHAR_GRAVE_ACCENT) == isprop do return !negated
				} else {
					if (c < 0xd800 || c > 0xdfff) == isprop do return !negated
				}
			case PT_BIDICL:
				if (ucd_bidiclass_prop(prop) == d1) == isprop do return !negated
			case PT_BOOL:
				ok = mapbit(ucd_boolprop_sets[:], ucd_bprops_prop(prop), d1)
				if ok == isprop do return !negated
			case PT_PXGRAPH:
				chartype = u32(prop.chartype)
				if (ucp_gentype[chartype] != ucp_Z && (ucp_gentype[chartype] != ucp_C ||
						   (chartype == ucp_Cf && c != 0x061c && c != 0x180e && (c < 0x2066 || c > 0x2069)))) == isprop {
					return !negated
				}
			case PT_PXPRINT:
				chartype = u32(prop.chartype)
				if (chartype != ucp_Zl && chartype != ucp_Zp && (ucp_gentype[chartype] != ucp_C ||
						   (chartype == ucp_Cf && c != 0x061c && (c < 0x2066 || c > 0x2069)))) == isprop {
					return !negated
				}
			case PT_PXPUNCT:
				chartype = u32(prop.chartype)
				if (ucp_gentype[chartype] == ucp_P || (c < 128 && ucp_gentype[chartype] == ucp_S)) == isprop do return !negated
			case PT_PXXDIGIT:
				if ((c >= CHAR_0 && c <= CHAR_9) || (c >= CHAR_A && c <= CHAR_F) || (c >= CHAR_a && c <= CHAR_f) ||
					   (c >= 0xff10 && c <= 0xff19) || (c >= 0xff21 && c <= 0xff26) || (c >= 0xff41 && c <= 0xff46)) == isprop {
					return !negated
				}
			case:
				return false
			}
			data += 2
		}
	}
	return negated // char did not match
}
