// A port of PCRE2 10.43 (the version ripgrep 14.1.1 bundles through pcre2-sys 0.2.9), 8-bit
// code units, with Unicode support and no JIT: the pattern compiler (pcre2_compile.c with
// pcre2_auto_possess.c and pcre2_study.c) and the backtracking matcher (pcre2_match.c).
// Names follow the C so each function can be read against its original. The C's pointers
// into the pattern, the compiled code and the subject are indices into slices here.
//
// PCRE2 is Copyright (c) 1997-2024 University of Cambridge, licensed BSD-3-Clause; this port
// keeps that licence (src/pcre2/LICENCE). Copyright (c) 2026 Matías Alemán (5hif7y).
package pcre2

// pcre2_internal.h: Unicode character database records
Ucd_Record :: struct {
	script:            u8,  // ucp_Arabic, etc.
	chartype:          u8,  // ucp_Cc, etc. (general categories)
	gbprop:            u8,  // ucp_gbControl, etc. (grapheme break property)
	caseset:           u8,  // offset to multichar other cases or zero
	other_case:        i32, // offset to other case, or zero if none
	scriptx_bidiclass: u16, // script extension (11 bit) and bidi class (5 bit) values
	bprops:            u16, // binary properties offset
}

Ucp_Type_Table :: struct {
	name_offset: u16,
	type:        u16,
	value:       u16,
}

// flags the constant generator cannot evaluate (they sit next to C case-list macros)
PCRE2_HASCRORLF :: 0x00000800 // explicit CR or LF in pattern
PCRE2_HASTHEN :: 0x00001000 // pattern contains (*THEN)
PCRE2_HASBKPORX :: 0x00100000 // contains \P, \p, or \X
PCRE2_HASBKC :: 0x00400000 // contains \C
PCRE2_HASACCEPT :: 0x00800000 // contains (*ACCEPT)

// GET_UCD. The 8-bit C library indexes the tables with any value; past U+10FFFF (an invalid
// UTF-8 byte decoded as a 5- or 6-byte character, which 10.43's OP_VREVERSE can step back
// onto before a MATCH_INVALID_UTF fragment) it reads out of bounds and may crash. Here such
// values get the 32-bit library's dummy record (docs/PARITY.md, P-PCRE2-1)
get_ucd :: #force_inline proc "contextless" (ch: u32) -> ^Ucd_Record {
	if ch > MAX_UTF_CODE_POINT do return &dummy_ucd_record
	c := int(ch)
	return &ucd_records[ucd_stage2[int(ucd_stage1[c / UCD_BLOCK_SIZE]) * UCD_BLOCK_SIZE + c % UCD_BLOCK_SIZE]]
}

// pcre2_ucd.c's dummy_ucd_record of the 32-bit library
@(private)
dummy_ucd_record := Ucd_Record{ucp_Unknown, ucp_Cn, ucp_gbOther, 0, 0, 0 | (ucp_bidiL << UCD_BIDICLASS_SHIFT), 0}
ucd_chartype :: #force_inline proc "contextless" (ch: u32) -> u32 { return u32(get_ucd(ch).chartype) }
ucd_script :: #force_inline proc "contextless" (ch: u32) -> u32 { return u32(get_ucd(ch).script) }
ucd_category :: #force_inline proc "contextless" (ch: u32) -> u32 { return ucp_gentype[get_ucd(ch).chartype] }
ucd_graphbreak :: #force_inline proc "contextless" (ch: u32) -> u32 { return u32(get_ucd(ch).gbprop) }
ucd_caseset :: #force_inline proc "contextless" (ch: u32) -> u32 { return u32(get_ucd(ch).caseset) }
ucd_othercase :: #force_inline proc "contextless" (ch: u32) -> u32 { return u32(i32(ch) + get_ucd(ch).other_case) }
ucd_scriptx_prop :: #force_inline proc "contextless" (p: ^Ucd_Record) -> u32 { return u32(p.scriptx_bidiclass & UCD_SCRIPTX_MASK) }
ucd_bidiclass_prop :: #force_inline proc "contextless" (p: ^Ucd_Record) -> u32 { return u32(p.scriptx_bidiclass >> UCD_BIDICLASS_SHIFT) }
ucd_bprops_prop :: #force_inline proc "contextless" (p: ^Ucd_Record) -> u32 { return u32(p.bprops & UCD_BPROPS_MASK) }
ucd_scriptx :: #force_inline proc "contextless" (ch: u32) -> u32 { return ucd_scriptx_prop(get_ucd(ch)) }
ucd_bprops :: #force_inline proc "contextless" (ch: u32) -> u32 { return ucd_bprops_prop(get_ucd(ch)) }
ucd_bidiclass :: #force_inline proc "contextless" (ch: u32) -> u32 { return ucd_bidiclass_prop(get_ucd(ch)) }

// MAPBIT over a vector of 32-bit words starting at index base
mapbit :: #force_inline proc "contextless" (m: []u32, base: u32, n: u32) -> bool {
	return m[base + n / 32] & (1 << (n % 32)) != 0
}

// pcre2_intmodedep.h, LINK_SIZE 2: offsets are big-endian 16-bit values
GET :: #force_inline proc "contextless" (a: []u8, n: int) -> u32 { return u32(a[n]) << 8 | u32(a[n + 1]) }
PUT :: #force_inline proc "contextless" (a: []u8, n: int, d: u32) {
	a[n] = u8(d >> 8)
	a[n + 1] = u8(d & 255)
}
GET2 :: #force_inline proc "contextless" (a: []u8, n: int) -> u32 { return u32(a[n]) << 8 | u32(a[n + 1]) }
PUT2 :: #force_inline proc "contextless" (a: []u8, n: int, d: u32) {
	a[n] = u8(d >> 8)
	a[n + 1] = u8(d & 255)
}
PUTINC :: #force_inline proc "contextless" (a: []u8, p: ^int, n: int, d: u32) {
	PUT(a, p^ + n, d)
	p^ += LINK_SIZE
}
PUT2INC :: #force_inline proc "contextless" (a: []u8, p: ^int, n: int, d: u32) {
	PUT2(a, p^ + n, d)
	p^ += IMM2_SIZE
}

SETBIT :: #force_inline proc "contextless" (a: []u8, b: u32) { a[b / 8] |= u8(1 << (b & 7)) }

HAS_EXTRALEN :: #force_inline proc "contextless" (c: u32) -> bool { return c >= 0xc0 }
GET_EXTRALEN :: #force_inline proc "contextless" (c: u32) -> u32 { return u32(utf8_table4[c & 0x3f]) }
NOT_FIRSTCU :: #force_inline proc "contextless" (c: u32) -> bool { return c & 0xc0 == 0x80 }

// GETUTF8: the rest of a UTF-8 character whose first byte c is at e[i], not advancing
// The C decodes without bounds: at an invalid lead byte next to the end of the subject (in
// WAS_NEWLINE before a fragment of MATCH_INVALID_UTF, for one) it reads past the end. Here
// a code unit past the end reads as 0; the C's value there is whatever memory follows
GETUTF8 :: #force_inline proc "contextless" (c: u32, e: []u8, i: int) -> u32 {
	if i + 5 >= len(e) do return getutf8_short(c, e, i)
	if c & 0x20 == 0 {
		return (c & 0x1f) << 6 | u32(e[i + 1] & 0x3f)
	} else if c & 0x10 == 0 {
		return (c & 0x0f) << 12 | u32(e[i + 1] & 0x3f) << 6 | u32(e[i + 2] & 0x3f)
	} else if c & 0x08 == 0 {
		return (c & 0x07) << 18 | u32(e[i + 1] & 0x3f) << 12 | u32(e[i + 2] & 0x3f) << 6 | u32(e[i + 3] & 0x3f)
	} else if c & 0x04 == 0 {
		return (c & 0x03) << 24 | u32(e[i + 1] & 0x3f) << 18 | u32(e[i + 2] & 0x3f) << 12 |
			u32(e[i + 3] & 0x3f) << 6 | u32(e[i + 4] & 0x3f)
	}
	return (c & 0x01) << 30 | u32(e[i + 1] & 0x3f) << 24 | u32(e[i + 2] & 0x3f) << 18 |
		u32(e[i + 3] & 0x3f) << 12 | u32(e[i + 4] & 0x3f) << 6 | u32(e[i + 5] & 0x3f)
}

// GETUTF8 near the end of the slice, with the units past it as 0
@(private)
getutf8_short :: proc "contextless" (c: u32, e: []u8, i: int) -> u32 {
	b :: #force_inline proc "contextless" (e: []u8, k: int) -> u32 { return k < len(e) ? u32(e[k] & 0x3f) : 0 }
	if c & 0x20 == 0 {
		return (c & 0x1f) << 6 | b(e, i + 1)
	} else if c & 0x10 == 0 {
		return (c & 0x0f) << 12 | b(e, i + 1) << 6 | b(e, i + 2)
	} else if c & 0x08 == 0 {
		return (c & 0x07) << 18 | b(e, i + 1) << 12 | b(e, i + 2) << 6 | b(e, i + 3)
	} else if c & 0x04 == 0 {
		return (c & 0x03) << 24 | b(e, i + 1) << 18 | b(e, i + 2) << 12 | b(e, i + 3) << 6 | b(e, i + 4)
	}
	return (c & 0x01) << 30 | b(e, i + 1) << 24 | b(e, i + 2) << 18 | b(e, i + 3) << 12 | b(e, i + 4) << 6 | b(e, i + 5)
}

// the number of extra bytes GETUTF8 consumed for first byte c (GETUTF8LEN's len increment)
utf8_extra :: #force_inline proc "contextless" (c: u32) -> int {
	if c & 0x20 == 0 do return 1
	if c & 0x10 == 0 do return 2
	if c & 0x08 == 0 do return 3
	if c & 0x04 == 0 do return 4
	return 5
}

// GETCHAR: the character at e[i] (UTF-8 known)
GETCHAR :: #force_inline proc "contextless" (e: []u8, i: int) -> u32 {
	c := u32(e[i])
	if c >= 0xc0 do c = GETUTF8(c, e, i)
	return c
}

// GETCHARTEST: the character at e[i], decoded when utf
GETCHARTEST :: #force_inline proc "contextless" (e: []u8, i: int, utf: bool) -> u32 {
	c := u32(e[i])
	if utf && c >= 0xc0 do c = GETUTF8(c, e, i)
	return c
}

// GETCHARINC: the character at e[i^], advancing i past it (UTF-8 known)
GETCHARINC :: #force_inline proc "contextless" (e: []u8, i: ^int) -> u32 {
	c := u32(e[i^])
	if c >= 0xc0 {
		c2 := GETUTF8(c, e, i^)
		i^ += utf8_extra(c)
		c = c2
	}
	i^ += 1
	return c
}

// GETCHARINCTEST: the same, decoding only when utf
GETCHARINCTEST :: #force_inline proc "contextless" (e: []u8, i: ^int, utf: bool) -> u32 {
	c := u32(e[i^])
	if utf && c >= 0xc0 {
		c2 := GETUTF8(c, e, i^)
		i^ += utf8_extra(c)
		c = c2
	}
	i^ += 1
	return c
}

// GETCHARLEN: the character at e[i] and its length in code units (UTF-8 known)
GETCHARLEN :: #force_inline proc "contextless" (e: []u8, i: int) -> (c: u32, len: int) {
	c = u32(e[i])
	len = 1
	if c >= 0xc0 {
		len += utf8_extra(c)
		c = GETUTF8(c, e, i)
	}
	return
}

// GETCHARLENTEST: the same, decoding only when utf
GETCHARLENTEST :: #force_inline proc "contextless" (e: []u8, i: int, utf: bool) -> (c: u32, len: int) {
	c = u32(e[i])
	len = 1
	if utf && c >= 0xc0 {
		len += utf8_extra(c)
		c = GETUTF8(c, e, i)
	}
	return
}

// pcre2_ord2utf.c: writes cvalue as UTF-8 at buffer[at], returning the number of code units
ord2utf :: proc "contextless" (cvalue: u32, buffer: []u8, at: int) -> int {
	cv := cvalue
	i := 0
	for i = 0; i < len(utf8_table1); i += 1 {
		if int(i32(cv)) <= int(utf8_table1[i]) do break
	}
	b := at + i
	for j := i; j > 0; j -= 1 {
		buffer[b] = u8(0x80 | (cv & 0x3f))
		b -= 1
		cv >>= 6
	}
	buffer[b] = u8(u32(utf8_table2[i]) | cv)
	return i + 1
}

// PUTCHAR: writes c at p[at] as UTF-8 when utf, else as one code unit
PUTCHAR :: #force_inline proc "contextless" (c: u32, p: []u8, at: int, utf: bool) -> int {
	if utf && c > MAX_UTF_SINGLE_CU do return ord2utf(c, p, at)
	p[at] = u8(c)
	return 1
}

// pcre2_real_compile_context, with pcre2_context.c's defaults (no memory hooks, no stack
// guard: Odin's allocator and grepper's thread stacks stand in for them)
Compile_Context :: struct {
	tables:             []u8,
	max_pattern_length: uint,
	bsr_convention:     u16,
	newline_convention: u16,
	parens_nest_limit:  u32,
	extra_options:      u32,
	max_varlookbehind:  u32,
}

default_compile_context :: proc() -> Compile_Context {
	return {
		tables = default_tables[:],
		max_pattern_length = ~uint(0), // PCRE2_UNSET
		bsr_convention = PCRE2_BSR_UNICODE, // BSR_DEFAULT
		newline_convention = NEWLINE_DEFAULT,
		parens_nest_limit = PARENS_NEST_LIMIT,
		extra_options = 0,
		max_varlookbehind = MAX_VARLOOKBEHIND,
	}
}

// pcre2_real_match_context's limits (no callouts are ever set by ripgrep)
Match_Context :: struct {
	offset_limit: uint,
	heap_limit:   u32,
	match_limit:  u32,
	depth_limit:  u32,
}

default_match_context :: proc() -> Match_Context {
	return {offset_limit = ~uint(0), heap_limit = HEAP_LIMIT, match_limit = MATCH_LIMIT, depth_limit = MATCH_LIMIT_DEPTH}
}

// pcre2_real_code: the header fields, then the name table and the code, which the C keeps in
// one block after the header (blocksize counts them all)
Code :: struct {
	tables:             []u8,
	start_bitmap:       [32]u8,
	blocksize:          uint,
	compile_options:    u32,
	overall_options:    u32,
	extra_options:      u32,
	flags:              u32,
	limit_heap:         u32,
	limit_match:        u32,
	limit_depth:        u32,
	first_codeunit:     u32,
	last_codeunit:      u32,
	bsr_convention:     u16,
	newline_convention: u16,
	max_lookbehind:     u16,
	minlength:          u16,
	top_bracket:        u16,
	top_backref:        u16,
	name_entry_size:    u16,
	name_count:         u16,
	// the block after the header: the name table (name_entry_size * name_count code units),
	// then the code; code is a slice of block from the end of the name table
	block:              []u8,
	code:               []u8,
}

// sizeof(pcre2_real_code) on a 64-bit target: the memctl (three pointers), tables,
// executable_jit, start_bitmap[32], blocksize, then 13 uint32_t and 8 uint16_t
SIZEOF_REAL_CODE :: 136

code_free :: proc(re: ^Code) {
	if re == nil do return
	delete(re.block)
	free(re)
}
