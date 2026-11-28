// pcre2_newline.c (PCRE2 10.43). BSD-3-Clause, src/pcre2/LICENCE.
package pcre2

// is_newline: whether s[ptr] starts a newline of type NLTYPE_ANY or NLTYPE_ANYCRLF (ptr is
// before endptr), with its length in lenptr
is_newline :: proc(s: []u8, ptr: int, type: u32, endptr: int, lenptr: ^u32, utf: bool) -> bool {
	c: u32
	if utf do c = GETCHAR(s, ptr)
	else do c = u32(s[ptr])

	if type == NLTYPE_ANYCRLF {
		switch c {
		case CHAR_LF:
			lenptr^ = 1
			return true
		case CHAR_CR:
			lenptr^ = (ptr < endptr - 1 && s[ptr + 1] == CHAR_LF) ? 2 : 1
			return true
		}
		return false
	}
	switch c {
	case CHAR_LF, CHAR_VT, CHAR_FF:
		lenptr^ = 1
		return true
	case CHAR_CR:
		lenptr^ = (ptr < endptr - 1 && s[ptr + 1] == CHAR_LF) ? 2 : 1
		return true
	case CHAR_NEL:
		lenptr^ = utf ? 2 : 1
		return true
	case 0x2028, 0x2029: // LS, PS
		lenptr^ = 3
		return true
	}
	return false
}

// was_newline: whether a newline ends just before s[ptr] (ptr is after startptr)
was_newline :: proc(s: []u8, ptr: int, type: u32, startptr: int, lenptr: ^u32, utf: bool) -> bool {
	c: u32
	p := ptr - 1
	if utf {
		for s[p] & 0xc0 == 0x80 do p -= 1 // BACKCHAR
		c = GETCHAR(s, p)
	} else {
		c = u32(s[p])
	}

	if type == NLTYPE_ANYCRLF {
		switch c {
		case CHAR_LF:
			lenptr^ = (p > startptr && s[p - 1] == CHAR_CR) ? 2 : 1
			return true
		case CHAR_CR:
			lenptr^ = 1
			return true
		}
		return false
	}
	switch c {
	case CHAR_LF:
		lenptr^ = (p > startptr && s[p - 1] == CHAR_CR) ? 2 : 1
		return true
	case CHAR_VT, CHAR_FF, CHAR_CR:
		lenptr^ = 1
		return true
	case CHAR_NEL:
		lenptr^ = utf ? 2 : 1
		return true
	case 0x2028, 0x2029: // LS, PS
		lenptr^ = 3
		return true
	}
	return false
}
