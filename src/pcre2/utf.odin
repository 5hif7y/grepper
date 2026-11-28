// pcre2_valid_utf.c and pcre2_find_bracket.c (PCRE2 10.43). BSD-3-Clause, src/pcre2/LICENCE.
package pcre2

// valid_utf: 0 when s[start:start+length] is valid UTF-8 (RFC 3629), else a
// PCRE2_ERROR_UTF8_ERRn code with the offset (from start) of the bad character
valid_utf :: proc(s: []u8, start: int, length_in: uint, erroroffset: ^uint) -> int {
	length := length_in
	p := start
	for ; length > 0; p += 1 {
		ab, d: u32
		c := u32(s[p])
		length -= 1
		if c < 128 do continue // ASCII character
		if c < 0xc0 { // Isolated 10xx xxxx byte
			erroroffset^ = uint(p - start)
			return PCRE2_ERROR_UTF8_ERR20
		}
		if c >= 0xfe { // Invalid 0xfe or 0xff bytes
			erroroffset^ = uint(p - start)
			return PCRE2_ERROR_UTF8_ERR21
		}
		ab = u32(utf8_table4[c & 0x3f]) // Number of additional bytes (1-5)
		if length < uint(ab) { // Missing bytes
			erroroffset^ = uint(p - start)
			switch uint(ab) - length {
			case 1: return PCRE2_ERROR_UTF8_ERR1
			case 2: return PCRE2_ERROR_UTF8_ERR2
			case 3: return PCRE2_ERROR_UTF8_ERR3
			case 4: return PCRE2_ERROR_UTF8_ERR4
			case 5: return PCRE2_ERROR_UTF8_ERR5
			}
		}
		length -= uint(ab)

		p += 1
		d = u32(s[p])
		if d & 0xc0 != 0x80 {
			erroroffset^ = uint(p - start) - 1
			return PCRE2_ERROR_UTF8_ERR6
		}

		switch ab {
		case 1:
			if c & 0x3e == 0 {
				erroroffset^ = uint(p - start) - 1
				return PCRE2_ERROR_UTF8_ERR15
			}
		case 2:
			p += 1
			if s[p] & 0xc0 != 0x80 { // Third byte
				erroroffset^ = uint(p - start) - 2
				return PCRE2_ERROR_UTF8_ERR7
			}
			if c == 0xe0 && d & 0x20 == 0 {
				erroroffset^ = uint(p - start) - 2
				return PCRE2_ERROR_UTF8_ERR16
			}
			if c == 0xed && d >= 0xa0 {
				erroroffset^ = uint(p - start) - 2
				return PCRE2_ERROR_UTF8_ERR14
			}
		case 3:
			p += 1
			if s[p] & 0xc0 != 0x80 { // Third byte
				erroroffset^ = uint(p - start) - 2
				return PCRE2_ERROR_UTF8_ERR7
			}
			p += 1
			if s[p] & 0xc0 != 0x80 { // Fourth byte
				erroroffset^ = uint(p - start) - 3
				return PCRE2_ERROR_UTF8_ERR8
			}
			if c == 0xf0 && d & 0x30 == 0 {
				erroroffset^ = uint(p - start) - 3
				return PCRE2_ERROR_UTF8_ERR17
			}
			if c > 0xf4 || (c == 0xf4 && d > 0x8f) {
				erroroffset^ = uint(p - start) - 3
				return PCRE2_ERROR_UTF8_ERR13
			}
		case 4:
			p += 1
			if s[p] & 0xc0 != 0x80 {
				erroroffset^ = uint(p - start) - 2
				return PCRE2_ERROR_UTF8_ERR7
			}
			p += 1
			if s[p] & 0xc0 != 0x80 {
				erroroffset^ = uint(p - start) - 3
				return PCRE2_ERROR_UTF8_ERR8
			}
			p += 1
			if s[p] & 0xc0 != 0x80 {
				erroroffset^ = uint(p - start) - 4
				return PCRE2_ERROR_UTF8_ERR9
			}
			if c == 0xf8 && d & 0x38 == 0 {
				erroroffset^ = uint(p - start) - 4
				return PCRE2_ERROR_UTF8_ERR18
			}
		case 5:
			p += 1
			if s[p] & 0xc0 != 0x80 {
				erroroffset^ = uint(p - start) - 2
				return PCRE2_ERROR_UTF8_ERR7
			}
			p += 1
			if s[p] & 0xc0 != 0x80 {
				erroroffset^ = uint(p - start) - 3
				return PCRE2_ERROR_UTF8_ERR8
			}
			p += 1
			if s[p] & 0xc0 != 0x80 {
				erroroffset^ = uint(p - start) - 4
				return PCRE2_ERROR_UTF8_ERR9
			}
			p += 1
			if s[p] & 0xc0 != 0x80 {
				erroroffset^ = uint(p - start) - 5
				return PCRE2_ERROR_UTF8_ERR10
			}
			if c == 0xfc && d & 0x3c == 0 {
				erroroffset^ = uint(p - start) - 5
				return PCRE2_ERROR_UTF8_ERR19
			}
		}

		// 5- and 6-byte characters are excluded by RFC 3629
		if ab > 3 {
			erroroffset^ = uint(p - start) - uint(ab)
			return ab == 4 ? PCRE2_ERROR_UTF8_ERR11 : PCRE2_ERROR_UTF8_ERR12
		}
	}
	return 0
}

// find_bracket: the capturing bracket number (or, for a negative number, the first
// OP_REVERSE/OP_VREVERSE) from code[c], or -1
find_bracket :: proc(code: []u8, c_in: int, utf: bool, number: int) -> int {
	c := c_in
	for {
		op := u32(code[c])
		if op == OP_END do return -1

		if op == OP_XCLASS {
			c += int(GET(code, c + 1))
		} else if op == OP_CALLOUT_STR {
			c += int(GET(code, c + 1 + 2 * LINK_SIZE))
		} else if op == OP_REVERSE || op == OP_VREVERSE {
			if number < 0 do return c
			c += int(OP_lengths[op])
		} else if op == OP_CBRA || op == OP_SCBRA || op == OP_CBRAPOS || op == OP_SCBRAPOS {
			n := int(GET2(code, c + 1 + LINK_SIZE))
			if n == number do return c
			c += int(OP_lengths[op])
		} else {
			switch op {
			case OP_TYPESTAR, OP_TYPEMINSTAR, OP_TYPEPLUS, OP_TYPEMINPLUS, OP_TYPEQUERY, OP_TYPEMINQUERY,
			     OP_TYPEPOSSTAR, OP_TYPEPOSPLUS, OP_TYPEPOSQUERY:
				if code[c + 1] == OP_PROP || code[c + 1] == OP_NOTPROP do c += 2
			case OP_TYPEUPTO, OP_TYPEMINUPTO, OP_TYPEEXACT, OP_TYPEPOSUPTO:
				if code[c + 1 + IMM2_SIZE] == OP_PROP || code[c + 1 + IMM2_SIZE] == OP_NOTPROP do c += 2
			case OP_MARK, OP_COMMIT_ARG, OP_PRUNE_ARG, OP_SKIP_ARG, OP_THEN_ARG:
				c += int(code[c + 1])
			}
			c += int(OP_lengths[op])
			if utf && op_has_char(op) {
				if HAS_EXTRALEN(u32(code[c - 1])) do c += int(GET_EXTRALEN(u32(code[c - 1])))
			}
		}
	}
}
