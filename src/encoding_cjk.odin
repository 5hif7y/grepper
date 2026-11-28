// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
package grepper

// encoding_rs 0.8.34's CJK decoders: Big5, EUC-KR and Shift_JIS through
// ascii_compatible_two_byte_decoder_function (macros.rs), gb18030 (and GBK, which WHATWG
// decodes the same way) through gb18030_decoder_function, EUC-JP through
// euc_jp_decoder_function, ISO-2022-JP through decoder_function. Ported with their space checks
// and the positions each malformed sequence leaves (a byte that could start something else is
// unread); the index tables are data.rs's (src/encoding_data.odin).

Cjk_State :: struct {
	// the two-byte decoders: a lead byte, less its offset
	lead:          u8,
	has_lead:      bool,
	// gb18030
	gb_pending:    int,       // bytes of a four-byte sequence seen (0-3), or 1 for a two-byte lead
	gb_first, gb_second, gb_third: u8,
	gb_pending_ascii: u8,
	gb_has_pending_ascii: bool,
	// EUC-JP
	jp_pending:    Euc_Jp_Pending,
	jp_lead:       u8,
	// ISO-2022-JP
	iso:           Iso_State,
	iso_output:    Iso_State,
	iso_lead:      u8,
	iso_output_flag: bool,
	iso_pending_prepended: bool,
}

Euc_Jp_Pending :: enum u8 { None, Jis0208_Lead, Jis0212_Shift, Jis0212_Lead, Half_Width_Katakana }
Iso_State :: enum u8 { Ascii, Roman, Katakana, Lead_Byte, Trail_Byte, Escape_Start, Escape }

// ---------------------------------------------------------------------------------------------
// Utf8Destination's writes, each as encoding_rs has it (write_upper_bmp always writes three
// bytes, write_mid_bmp two)

@(private="file")
w_ascii :: #force_inline proc(dst: []u8, dp: ^int, b: u8) { dst[dp^] = b; dp^ += 1 }

@(private="file")
w_mid :: #force_inline proc(dst: []u8, dp: ^int, c: u16) {
	p := dp^
	dst[p] = u8((c >> 6) | 0xC0)
	dst[p + 1] = u8((c & 0x3F) | 0x80)
	dp^ = p + 2
}

@(private="file")
w_upper :: #force_inline proc(dst: []u8, dp: ^int, c: u16) {
	p := dp^
	dst[p] = u8((c >> 12) | 0xE0)
	dst[p + 1] = u8(((c & 0xFC0) >> 6) | 0x80)
	dst[p + 2] = u8((c & 0x3F) | 0x80)
	dp^ = p + 3
}

@(private="file")
w_bmp_excl_ascii :: #force_inline proc(dst: []u8, dp: ^int, c: u16) {
	if c < 0x800 { w_mid(dst, dp, c) } else { w_upper(dst, dp, c) }
}

@(private="file")
w_astral :: #force_inline proc(dst: []u8, dp: ^int, c: u32) {
	p := dp^
	dst[p] = u8((c >> 18) | 0xF0)
	dst[p + 1] = u8(((c & 0x3F000) >> 12) | 0x80)
	dst[p + 2] = u8(((c & 0xFC0) >> 6) | 0x80)
	dst[p + 3] = u8((c & 0x3F) | 0x80)
	dp^ = p + 4
}

// ---------------------------------------------------------------------------------------------
// data.rs's lookups

// map_with_ranges: the offset of the range the needle falls in (haystack sorted)
@(private="file")
map_with_ranges :: proc(haystack: []u16, other: []u16, needle: u16) -> u16 {
	lo, hi := 0, len(haystack)
	for lo < hi {
		mid := (lo + hi) / 2
		if haystack[mid] == needle { return other[mid] }
		if haystack[mid] < needle { lo = mid + 1 } else { hi = mid }
	}
	return other[lo - 1] + (needle - haystack[lo - 1])
}

@(private="file") gb18030_range_decode :: proc(p: u16) -> u16 { return map_with_ranges(GB18030_RANGE_POINTERS[:], GB18030_RANGE_OFFSETS[:], p) }
@(private="file") gbk_top_ideograph_decode :: proc(p: u16) -> u16 { return map_with_ranges(GBK_TOP_IDEOGRAPH_POINTERS[:], GBK_TOP_IDEOGRAPH_OFFSETS[:], p) }
@(private="file") gbk_left_ideograph_decode :: proc(p: u16) -> u16 { return map_with_ranges(GBK_LEFT_IDEOGRAPH_POINTERS[:], GBK_LEFT_IDEOGRAPH_OFFSETS[:], p) }
@(private="file") cp949_top_hangul_decode :: proc(p: u16) -> u16 { return map_with_ranges(CP949_TOP_HANGUL_POINTERS[:], CP949_TOP_HANGUL_OFFSETS[:], p) }
@(private="file") cp949_left_hangul_decode :: proc(p: u16) -> u16 { return map_with_ranges(CP949_LEFT_HANGUL_POINTERS[:], CP949_LEFT_HANGUL_OFFSETS[:], p) }
@(private="file") gbk_other_decode :: proc(p: u16) -> u16 { return map_with_ranges(GBK_OTHER_POINTERS[:len(GBK_OTHER_POINTERS) - 1], GBK_OTHER_UNSORTED_OFFSETS[:], p) }
@(private="file") gb2312_other_decode :: proc(p: u16) -> u16 { return map_with_ranges(GB2312_OTHER_POINTERS[:len(GB2312_OTHER_POINTERS) - 1], GB2312_OTHER_UNSORTED_OFFSETS[:], p) }
@(private="file") ksx1001_other_decode :: proc(p: u16) -> u16 { return map_with_ranges(KSX1001_OTHER_POINTERS[:len(KSX1001_OTHER_POINTERS) - 1], KSX1001_OTHER_UNSORTED_OFFSETS[:], p) }

@(private="file")
jis0208_symbol_decode :: proc(pointer: uint) -> (u16, bool) {
	for i := 0; i < len(JIS0208_SYMBOL_TRIPLES); i += 3 {
		start := uint(JIS0208_SYMBOL_TRIPLES[i])
		length := uint(JIS0208_SYMBOL_TRIPLES[i + 1])
		if pointer - start < length {
			return JIS0208_SYMBOLS[pointer - start + uint(JIS0208_SYMBOL_TRIPLES[i + 2])], true
		}
	}
	return 0, false
}

@(private="file")
jis0208_range_decode :: proc(pointer: uint) -> (u16, bool) {
	for i := 0; i < len(JIS0208_RANGE_TRIPLES); i += 3 {
		start := uint(JIS0208_RANGE_TRIPLES[i])
		length := uint(JIS0208_RANGE_TRIPLES[i + 1])
		if pointer - start < length { return u16(pointer - start + uint(JIS0208_RANGE_TRIPLES[i + 2])), true }
	}
	return 0, false
}

@(private="file")
jis0212_accented_decode :: proc(pointer: uint) -> (u16, bool) {
	for i := 0; i < len(JIS0212_ACCENTED_TRIPLES); i += 3 {
		start := uint(JIS0212_ACCENTED_TRIPLES[i])
		length := uint(JIS0212_ACCENTED_TRIPLES[i + 1])
		if pointer - start < length {
			c := JIS0212_ACCENTED[pointer - start + uint(JIS0212_ACCENTED_TRIPLES[i + 2])]
			return c, c != 0
		}
	}
	return 0, false
}

// the JIS 0208 pointer of a lead and trail (EUC-JP and ISO-2022-JP share it); false: unmapped
@(private="file")
jis0208_write :: proc(lead_minus_offset: u8, trail_minus_offset: u8, dst: []u8, dp: ^int) -> bool {
	pointer := uint(lead_minus_offset) * 94 + uint(trail_minus_offset)
	if p := pointer - 1410; p < len(JIS0208_LEVEL1_KANJI) { w_upper(dst, dp, JIS0208_LEVEL1_KANJI[p]); return true }
	if p := pointer - 4418; p < len(JIS0208_LEVEL2_AND_ADDITIONAL_KANJI) { w_upper(dst, dp, JIS0208_LEVEL2_AND_ADDITIONAL_KANJI[p]); return true }
	if p := pointer - 8272; p < len(IBM_KANJI) { w_upper(dst, dp, IBM_KANJI[p]); return true }
	if c, ok := jis0208_symbol_decode(pointer); ok { w_bmp_excl_ascii(dst, dp, c); return true }
	if c, ok := jis0208_range_decode(pointer); ok { w_bmp_excl_ascii(dst, dp, c); return true }
	return false
}

// ---------------------------------------------------------------------------------------------
// ascii_compatible_two_byte_decoder_function: Big5 (check_space_astral, no punctuation loop),
// EUC-KR (check_space_bmp, the punctuation loop), Shift_JIS (check_space_bmp, none)

Two_Byte :: enum u8 { Big5, Euc_Kr, Shift_Jis }

// a trail's outcome: written, or malformed with the trail unread or consumed
@(private="file")
Trail :: enum u8 { Ok, Bad_Unread, Bad_Consumed }

// a lead's outcome: a lead to pair, malformed, or a character written alone (Shift_JIS)
@(private="file")
Lead :: enum u8 { Pair, Bad, Alone }

@(private="file")
two_byte_lead :: #force_inline proc($kind: Two_Byte, non_ascii: u8, dst: []u8, dp: ^int) -> (u8, Lead) {
	switch kind {
	case .Big5, .Euc_Kr:
		m := non_ascii - 0x81
		if m > 0xFE - 0x81 { return 0, .Bad }
		return m, .Pair
	case .Shift_Jis:
		m := non_ascii - 0x81
		if m > 0x9F - 0x81 {
			if non_ascii - 0xE0 > 0xFC - 0xE0 {
				k := non_ascii - 0xA1
				if k > 0xDF - 0xA1 {
					if non_ascii == 0x80 { w_mid(dst, dp, 0x80); return 0, .Alone }
					return 0, .Bad
				}
				w_upper(dst, dp, 0xFF61 + u16(k))
				return 0, .Alone
			}
			m = non_ascii - 0xC1
		}
		return m, .Pair
	}
	return 0, .Bad
}

@(private="file")
bad_trail :: #force_inline proc(b: u8) -> Trail { return .Bad_Unread if b < 0x80 else .Bad_Consumed }

@(private="file")
two_byte_trail :: #force_inline proc($kind: Two_Byte, lead: u8, b: u8, dst: []u8, dp: ^int) -> Trail {
	switch kind {
	case .Big5:
		t := b - 0x40
		if t > 0x7E - 0x40 {
			if b - 0xA1 > 0xFE - 0xA1 { return bad_trail(b) }
			t = b - 0x62
		}
		pointer := uint(lead) * 157 + uint(t)
		rebased := pointer - 942
		low_bits := BIG5_LOW_BITS[rebased] if rebased < len(BIG5_LOW_BITS) else 0
		if low_bits == 0 {
			switch pointer {
			case 1133: w_mid(dst, dp, 0x00CA); w_mid(dst, dp, 0x0304)
			case 1135: w_mid(dst, dp, 0x00CA); w_mid(dst, dp, 0x030C)
			case 1164: w_mid(dst, dp, 0x00EA); w_mid(dst, dp, 0x0304)
			case 1166: w_mid(dst, dp, 0x00EA); w_mid(dst, dp, 0x030C)
			case: return bad_trail(b)
			}
		} else if BIG5_ASTRALNESS[rebased >> 5] & (1 << (rebased & 0x1F)) != 0 {
			w_astral(dst, dp, u32(low_bits) | 0x20000)
		} else {
			w_bmp_excl_ascii(dst, dp, low_bits)
		}
		return .Ok
	case .Euc_Kr:
		if lead >= 0x20 {
			t := b - 0xA1
			if t <= 0xFE - 0xA1 {
				ksx := uint(lead - 0x20) * 94 + uint(t)
				if h := ksx - (0x2F - 0x20) * 94; h < len(KSX1001_HANGUL) {
					w_upper(dst, dp, KSX1001_HANGUL[h])
				} else if ksx < len(KSX1001_SYMBOLS) {
					w_bmp_excl_ascii(dst, dp, KSX1001_SYMBOLS[ksx])
				} else if hj := ksx - (0x49 - 0x20) * 94; hj < len(KSX1001_HANJA) {
					w_upper(dst, dp, KSX1001_HANJA[hj])
				} else if lead == 0x27 && int(t) < len(KSX1001_UPPERCASE) {
					c := KSX1001_UPPERCASE[t]
					if c == 0 { return .Bad_Consumed }
					w_mid(dst, dp, c)
				} else if lead == 0x28 && int(t) < len(KSX1001_LOWERCASE) {
					w_mid(dst, dp, KSX1001_LOWERCASE[t])
				} else if lead == 0x25 && int(t) < len(KSX1001_BOX) {
					w_upper(dst, dp, KSX1001_BOX[t])
				} else {
					other := ksx - 2 * 94
					if other >= 0x039F { return .Bad_Consumed }
					c := ksx1001_other_decode(u16(other))
					if c < 0x80 { return .Bad_Consumed }
					w_bmp_excl_ascii(dst, dp, c)
				}
				return .Ok
			}
			left_lead := lead - 0x20
			left_trail: u8
			switch {
			case b - (0x40 + 0x41) < 0x60 - 0x40: left_trail = b - (12 + 0x41)
			case b - (0x20 + 0x41) < 0x3A - 0x20: left_trail = b - (6 + 0x41)
			case b - 0x41 < 0x1A:                 left_trail = b - 0x41
			case: return bad_trail(b)
			}
			left_pointer := uint(left_lead) * (190 - 94 - 12) + uint(left_trail)
			if left_pointer >= (0x45 - 0x20) * (190 - 94 - 12) + 0x12 { return bad_trail(b) }
			w_upper(dst, dp, cp949_left_hangul_decode(u16(left_pointer)))
			return .Ok
		}
		top_trail: u8
		switch {
		case b - (0x40 + 0x41) < 0xBE - 0x40: top_trail = b - (12 + 0x41)
		case b - (0x20 + 0x41) < 0x3A - 0x20: top_trail = b - (6 + 0x41)
		case b - 0x41 < 0x1A:                 top_trail = b - 0x41
		case: return bad_trail(b)
		}
		top_pointer := uint(lead) * (190 - 12) + uint(top_trail)
		w_upper(dst, dp, cp949_top_hangul_decode(u16(top_pointer)))
		return .Ok
	case .Shift_Jis:
		hira := b - 0x9F
		if lead == 0x01 && hira < 0x53 { w_upper(dst, dp, 0x3041 + u16(hira)); return .Ok }
		t := b - 0x40
		if t > 0x7E - 0x40 {
			if b - 0x80 > 0xFC - 0x80 { return bad_trail(b) }
			t = b - 0x41
		}
		if lead == 0x02 && t < 0x56 { w_upper(dst, dp, 0x30A1 + u16(t)); return .Ok }
		pointer := uint(lead) * 188 + uint(t)
		if p := pointer - 1410; p < len(JIS0208_LEVEL1_KANJI) { w_upper(dst, dp, JIS0208_LEVEL1_KANJI[p]); return .Ok }
		if p := pointer - 4418; p < len(JIS0208_LEVEL2_AND_ADDITIONAL_KANJI) { w_upper(dst, dp, JIS0208_LEVEL2_AND_ADDITIONAL_KANJI[p]); return .Ok }
		if p := pointer - 10744; p < len(IBM_KANJI) { w_upper(dst, dp, IBM_KANJI[p]); return .Ok }
		if p := pointer - 8272; p < len(IBM_KANJI) { w_upper(dst, dp, IBM_KANJI[p]); return .Ok }
		if pointer >= 8836 && pointer <= 10715 { w_upper(dst, dp, u16(0xE000 - 8836 + pointer)); return .Ok }
		if c, ok := jis0208_symbol_decode(pointer); ok { w_bmp_excl_ascii(dst, dp, c); return .Ok }
		if c, ok := jis0208_range_decode(pointer); ok { w_bmp_excl_ascii(dst, dp, c); return .Ok }
		return bad_trail(b)
	}
	return .Bad_Consumed
}

// $kind: one decoder per encoding, as Rust's macro gives
two_byte_decode :: proc($kind: Two_Byte, st: ^Cjk_State, src: []u8, dst: []u8, last: bool) -> (Decoder_Result, int, int) {
	need := 3 if kind == .Big5 else 2       // check_space_astral or check_space_bmp: pos + need < len
	punct := kind == .Euc_Kr
	sp, dp := 0, 0
	if st.has_lead {
		lead := st.lead
		st.has_lead = false
		if sp >= len(src) {
			if last { return .Malformed, sp, dp }
			return .Input_Empty, sp, dp
		}
		if !(dp + need < len(dst)) { return .Output_Full, sp, dp }
		b := src[sp]
		sp += 1
		switch two_byte_trail(kind, lead, b, dst, &dp) {
		case .Ok:
		case .Bad_Unread:   return .Malformed, sp - 1, dp
		case .Bad_Consumed: return .Malformed, sp, dp
		}
	}
	outermost: for {
		// copy_ascii_from_check_space_bmp / _astral
		pending := Decoder_Result.Input_Empty
		length := len(src) - sp
		if len(dst) - dp < length { pending, length = .Output_Full, len(dst) - dp }
		k := 0
		for k < length && src[sp + k] < 0x80 {
			dst[dp + k] = src[sp + k]
			k += 1
		}
		sp += k
		dp += k
		if k == length { return pending, sp, dp }
		if !(dp + need < len(dst)) { return .Output_Full, sp, dp }
		non_ascii := src[sp]
		sp += 1
		middle: for {
			lead, l := two_byte_lead(kind, non_ascii, dst, &dp)
			switch l {
			case .Bad:   return .Malformed, sp, dp
			case .Alone: continue outermost
			case .Pair:
			}
			if sp >= len(src) {
				if last { return .Malformed, sp, dp }
				st.lead = lead
				st.has_lead = true
				return .Input_Empty, sp, dp
			}
			b := src[sp]
			sp += 1
			switch two_byte_trail(kind, lead, b, dst, &dp) {
			case .Ok:
			case .Bad_Unread:   return .Malformed, sp - 1, dp
			case .Bad_Consumed: return .Malformed, sp, dp
			}
			if sp >= len(src) { return .Input_Empty, sp, dp }
			if !(dp + need < len(dst)) { return .Output_Full, sp, dp }
			b = src[sp]
			sp += 1
			for {
				if b > 127 { non_ascii = b; continue middle }
				w_ascii(dst, &dp, b)
				if punct && b < 60 {
					if sp >= len(src) { return .Input_Empty, sp, dp }
					if !(dp + need < len(dst)) { return .Output_Full, sp, dp }
					b = src[sp]
					sp += 1
					continue
				}
				continue outermost
			}
		}
	}
}

// ---------------------------------------------------------------------------------------------
// gb18030 (gb18030.rs through gb18030_decoder_function); check_space_astral throughout

// the second byte of a two-byte sequence (second_body); not ok: malformed, the byte unread or not
@(private="file")
gb_second :: proc(first: u8, second: u8, dst: []u8, dp: ^int) -> Trail {
	if first >= 0x20 {
		t := second - 0xA1
		if t <= 0xFE - 0xA1 {
			hanzi_lead := first - 0x2F
			switch {
			case hanzi_lead < 0x77 - 0x2F:
				w_upper(dst, dp, GB2312_HANZI[uint(hanzi_lead) * 94 + uint(t)])
			case first == 0x20:
				w_bmp_excl_ascii(dst, dp, GB2312_SYMBOLS[t])
			case first == 0x25 && uint(t - 63) < len(GB2312_SYMBOLS_AFTER_GREEK):
				w_bmp_excl_ascii(dst, dp, GB2312_SYMBOLS_AFTER_GREEK[t - 63])
			case first == 0x27 && int(t) < len(GB2312_PINYIN):
				w_bmp_excl_ascii(dst, dp, GB2312_PINYIN[t])
			case first > 0x76:
				w_upper(dst, dp, u16(0xE234 + uint(first - 0x77) * 94 + uint(t)))
			case:
				w_bmp_excl_ascii(dst, dp, gb2312_other_decode(u16(uint(first - 0x21) * 94 + uint(t))))
			}
			return .Ok
		}
		t = second - 0x40
		if t > 0x7E - 0x40 {
			if second - 0x80 > 0xA0 - 0x80 { return bad_trail(second) }
			t = second - 0x41
		}
		left_lead := first - 0x20
		left_pointer := uint(left_lead) * (190 - 94) + uint(t)
		ideo := left_pointer - (0x29 - 0x20) * (190 - 94)
		if ideo < ((0x7D - 0x29) * (190 - 94)) - 5 {
			w_upper(dst, dp, gbk_left_ideograph_decode(u16(ideo)))
		} else if left_pointer < (0x29 - 0x20) * (190 - 94) {
			w_bmp_excl_ascii(dst, dp, gbk_other_decode(u16(left_pointer)))
		} else {
			w_upper(dst, dp, GBK_BOTTOM[left_pointer - (((0x7D - 0x20) * (190 - 94)) - 5)])
		}
		return .Ok
	}
	t := second - 0x40
	if t > 0x7E - 0x40 {
		if second - 0x80 > 0xFE - 0x80 { return bad_trail(second) }
		t = second - 0x41
	}
	w_upper(dst, dp, gbk_top_ideograph_decode(u16(uint(first) * 190 + uint(t))))
	return .Ok
}

// the fourth byte (fourth_body): written, malformed with the 2nd byte pending as ASCII and the
// 3rd as a new lead (the 4th unread), or a pointer out of the ranges (all four consumed)
@(private="file")
Gb_Fourth :: enum u8 { Ok, Bad_Prepend, Bad_Consumed }

@(private="file")
gb_fourth :: proc(st: ^Cjk_State, first, second, third, fourth: u8, dst: []u8, dp: ^int) -> Gb_Fourth {
	f := fourth - 0x30
	if f > 0x39 - 0x30 {
		st.gb_pending_ascii = second + 0x30
		st.gb_has_pending_ascii = true
		st.gb_pending = 1
		st.gb_first = third
		return .Bad_Prepend
	}
	pointer := uint(first) * (10 * 126 * 10) + uint(second) * (10 * 126) + uint(third) * 10 + uint(f)
	if pointer <= 39419 {
		if pointer == 7457 { w_upper(dst, dp, 0xE7C7) } else { w_bmp_excl_ascii(dst, dp, gb18030_range_decode(u16(pointer))) }
	} else if pointer >= 189_000 && pointer <= 1_237_575 {
		w_astral(dst, dp, u32(pointer - (189_000 - 0x1_0000)))
	} else {
		return .Bad_Consumed
	}
	return .Ok
}

gb18030_decode :: proc(st: ^Cjk_State, src: []u8, dst: []u8, last: bool) -> (Decoder_Result, int, int) {
	sp, dp := 0, 0
	if st.gb_has_pending_ascii {
		if !(dp + 2 < len(dst)) { return .Output_Full, 0, 0 }
		st.gb_has_pending_ascii = false
		w_ascii(dst, &dp, st.gb_pending_ascii)
	}
	for st.gb_pending != 0 {
		if sp >= len(src) {
			if last {
				st.gb_pending = 0
				return .Malformed, sp, dp
			}
			return .Input_Empty, sp, dp
		}
		if !(dp + 3 < len(dst)) { return .Output_Full, sp, dp }
		b := src[sp]
		sp += 1
		switch st.gb_pending {
		case 1:
			st.gb_pending = 0
			if b - 0x30 > 0x39 - 0x30 {
				switch gb_second(st.gb_first, b, dst, &dp) {
				case .Ok:
				case .Bad_Unread:   return .Malformed, sp - 1, dp
				case .Bad_Consumed: return .Malformed, sp, dp
				}
			} else {
				st.gb_pending = 2
				st.gb_second = b - 0x30
			}
		case 2:
			st.gb_pending = 0
			third := b - 0x81
			if third > 0xFE - 0x81 {
				st.gb_pending_ascii = st.gb_second + 0x30
				st.gb_has_pending_ascii = true
				return .Malformed, sp - 1, dp
			}
			st.gb_pending = 3
			st.gb_third = third
		case 3:
			st.gb_pending = 0
			switch gb_fourth(st, st.gb_first, st.gb_second, st.gb_third, b, dst, &dp) {
			case .Ok:
			case .Bad_Prepend:  return .Malformed, sp - 1, dp
			case .Bad_Consumed: return .Malformed, sp, dp
			}
		}
	}
	outermost: for {
		pending := Decoder_Result.Input_Empty
		length := len(src) - sp
		if len(dst) - dp < length { pending, length = .Output_Full, len(dst) - dp }
		k := 0
		for k < length && src[sp + k] < 0x80 {
			dst[dp + k] = src[sp + k]
			k += 1
		}
		sp += k
		dp += k
		if k == length { return pending, sp, dp }
		if !(dp + 3 < len(dst)) { return .Output_Full, sp, dp }
		non_ascii := src[sp]
		sp += 1
		middle: for {
			first := non_ascii - 0x81
			if first > 0xFE - 0x81 {
				if non_ascii == 0x80 {
					w_upper(dst, &dp, 0x20AC)
					continue outermost
				}
				return .Malformed, sp, dp
			}
			if sp >= len(src) {
				if last { return .Malformed, sp, dp }
				st.gb_pending = 1
				st.gb_first = first
				return .Input_Empty, sp, dp
			}
			second := src[sp]
			sp += 1
			if second - 0x30 > 0x39 - 0x30 {
				switch gb_second(first, second, dst, &dp) {
				case .Ok:
				case .Bad_Unread:   return .Malformed, sp - 1, dp
				case .Bad_Consumed: return .Malformed, sp, dp
				}
			} else {
				s2 := second - 0x30
				if sp >= len(src) {
					if last { return .Malformed, sp, dp }
					st.gb_pending = 2
					st.gb_first = first
					st.gb_second = s2
					return .Input_Empty, sp, dp
				}
				third := src[sp] - 0x81
				sp += 1
				if third > 0xFE - 0x81 {
					st.gb_pending_ascii = s2 + 0x30
					st.gb_has_pending_ascii = true
					return .Malformed, sp - 1, dp
				}
				if sp >= len(src) {
					if last { return .Malformed, sp, dp }
					st.gb_pending = 3
					st.gb_first = first
					st.gb_second = s2
					st.gb_third = third
					return .Input_Empty, sp, dp
				}
				fourth := src[sp]
				sp += 1
				switch gb_fourth(st, first, s2, third, fourth, dst, &dp) {
				case .Ok:
				case .Bad_Prepend:  return .Malformed, sp - 1, dp
				case .Bad_Consumed: return .Malformed, sp, dp
				}
			}
			if sp >= len(src) { return .Input_Empty, sp, dp }
			if !(dp + 3 < len(dst)) { return .Output_Full, sp, dp }
			b := src[sp]
			sp += 1
			if b > 127 { non_ascii = b; continue middle }
			w_ascii(dst, &dp, b)
			continue outermost
		}
	}
}

// ---------------------------------------------------------------------------------------------
// EUC-JP (euc_jp.rs through euc_jp_decoder_function); check_space_bmp throughout

@(private="file")
jp_jis0208_trail :: proc(lead: u8, b: u8, dst: []u8, dp: ^int) -> Trail {
	t := b - 0xA1
	if lead == 0x03 && t < 0x53 { w_upper(dst, dp, 0x3041 + u16(t)); return .Ok }
	if lead == 0x04 && t < 0x56 { w_upper(dst, dp, 0x30A1 + u16(t)); return .Ok }
	if t > 0xFE - 0xA1 { return bad_trail(b) }
	if !jis0208_write(lead, t, dst, dp) { return .Bad_Consumed }
	return .Ok
}

// JIS 0212's trail: malformed counts differ (the 0x8F and the lead come before), but where the
// position ends is all that matters here
@(private="file")
jp_jis0212_trail :: proc(lead: u8, b: u8, dst: []u8, dp: ^int) -> Trail {
	t := b - 0xA1
	if t > 0xFE - 0xA1 { return bad_trail(b) }
	pointer := uint(lead) * 94 + uint(t)
	if p := pointer - 1410; p < len(JIS0212_KANJI) { w_upper(dst, dp, JIS0212_KANJI[p]); return .Ok }
	if c, ok := jis0212_accented_decode(pointer); ok { w_bmp_excl_ascii(dst, dp, c); return .Ok }
	if p := pointer - 597; p <= 607 - 597 { w_mid(dst, dp, 0x0402 + u16(p)); return .Ok }
	if p := pointer - 645; p <= 655 - 645 { w_mid(dst, dp, 0x0452 + u16(p)); return .Ok }
	return .Bad_Consumed
}

@(private="file")
jp_katakana :: proc(b: u8, dst: []u8, dp: ^int) -> Trail {
	t := b - 0xA1
	if t > 0xDF - 0xA1 { return bad_trail(b) }
	w_upper(dst, dp, 0xFF61 + u16(t))
	return .Ok
}

euc_jp_decode :: proc(st: ^Cjk_State, src: []u8, dst: []u8, last: bool) -> (Decoder_Result, int, int) {
	sp, dp := 0, 0
	for st.jp_pending != .None {
		if sp >= len(src) {
			if last {
				st.jp_pending = .None
				return .Malformed, sp, dp
			}
			return .Input_Empty, sp, dp
		}
		if !(dp + 2 < len(dst)) { return .Output_Full, sp, dp }
		b := src[sp]
		sp += 1
		r := Trail.Ok
		switch st.jp_pending {
		case .Jis0208_Lead:
			st.jp_pending = .None
			r = jp_jis0208_trail(st.jp_lead, b, dst, &dp)
		case .Jis0212_Shift:
			st.jp_pending = .None
			l := b - 0xA1
			if l > 0xFE - 0xA1 {
				r = bad_trail(b)
			} else {
				st.jp_pending = .Jis0212_Lead
				st.jp_lead = l
			}
		case .Jis0212_Lead:
			st.jp_pending = .None
			r = jp_jis0212_trail(st.jp_lead, b, dst, &dp)
		case .Half_Width_Katakana:
			st.jp_pending = .None
			r = jp_katakana(b, dst, &dp)
		case .None:
		}
		switch r {
		case .Ok:
		case .Bad_Unread:   return .Malformed, sp - 1, dp
		case .Bad_Consumed: return .Malformed, sp, dp
		}
	}
	outermost: for {
		pending := Decoder_Result.Input_Empty
		length := len(src) - sp
		if len(dst) - dp < length { pending, length = .Output_Full, len(dst) - dp }
		k := 0
		for k < length && src[sp + k] < 0x80 {
			dst[dp + k] = src[sp + k]
			k += 1
		}
		sp += k
		dp += k
		if k == length { return pending, sp, dp }
		if !(dp + 2 < len(dst)) { return .Output_Full, sp, dp }
		non_ascii := src[sp]
		sp += 1
		middle: for {
			r: Trail
			if lead := non_ascii - 0xA1; lead <= 0xFE - 0xA1 {
				if sp >= len(src) {
					if last { return .Malformed, sp, dp }
					st.jp_pending = .Jis0208_Lead
					st.jp_lead = lead
					return .Input_Empty, sp, dp
				}
				b := src[sp]
				sp += 1
				r = jp_jis0208_trail(lead, b, dst, &dp)
			} else if non_ascii == 0x8F {
				if sp >= len(src) {
					if last { return .Malformed, sp, dp }
					st.jp_pending = .Jis0212_Shift
					return .Input_Empty, sp, dp
				}
				l := src[sp]
				sp += 1
				l0212 := l - 0xA1
				if l0212 > 0xFE - 0xA1 {
					if l < 0x80 { return .Malformed, sp - 1, dp }
					return .Malformed, sp, dp
				}
				if sp >= len(src) {
					if last { return .Malformed, sp, dp }
					st.jp_pending = .Jis0212_Lead
					st.jp_lead = l0212
					return .Input_Empty, sp, dp
				}
				b := src[sp]
				sp += 1
				r = jp_jis0212_trail(l0212, b, dst, &dp)
			} else if non_ascii == 0x8E {
				if sp >= len(src) {
					if last { return .Malformed, sp, dp }
					st.jp_pending = .Half_Width_Katakana
					return .Input_Empty, sp, dp
				}
				b := src[sp]
				sp += 1
				r = jp_katakana(b, dst, &dp)
			} else {
				return .Malformed, sp, dp
			}
			switch r {
			case .Ok:
			case .Bad_Unread:   return .Malformed, sp - 1, dp
			case .Bad_Consumed: return .Malformed, sp, dp
			}
			if sp >= len(src) { return .Input_Empty, sp, dp }
			if !(dp + 2 < len(dst)) { return .Output_Full, sp, dp }
			b := src[sp]
			sp += 1
			if b > 127 { non_ascii = b; continue middle }
			w_ascii(dst, &dp, b)
			continue outermost
		}
	}
}

// ---------------------------------------------------------------------------------------------
// ISO-2022-JP (iso_2022_jp.rs through decoder_function, check_space_bmp)

iso_2022_jp_decode :: proc(st: ^Cjk_State, src: []u8, dst: []u8, last: bool) -> (Decoder_Result, int, int) {
	sp, dp := 0, 0
	if st.iso_pending_prepended {
		if !(dp + 2 < len(dst)) { return .Output_Full, 0, 0 }
		st.iso_pending_prepended = false
		st.iso_output_flag = false
		#partial switch st.iso {
		case .Ascii, .Roman:
			w_ascii(dst, &dp, st.iso_lead)
			st.iso_lead = 0
		case .Katakana:
			w_upper(dst, &dp, u16(st.iso_lead) - 0x21 + 0xFF61)
			st.iso_lead = 0
		case .Lead_Byte:
			st.iso = .Trail_Byte
		case:
			panic("unreachable")
		}
	}
	for {
		if sp >= len(src) {
			if last {
				#partial switch st.iso {
				case .Trail_Byte, .Escape_Start:
					st.iso = st.iso_output
					return .Malformed, sp, dp
				case .Escape:
					st.iso_pending_prepended = true
					st.iso = st.iso_output
					return .Malformed, sp, dp
				}
			}
			return .Input_Empty, sp, dp
		}
		if !(dp + 2 < len(dst)) { return .Output_Full, sp, dp }
		b := src[sp]
		sp += 1
		switch st.iso {
		case .Ascii:
			if b == 0x1B { st.iso = .Escape_Start; continue }
			st.iso_output_flag = false
			if b > 0x7F || b == 0x0E || b == 0x0F { return .Malformed, sp, dp }
			w_ascii(dst, &dp, b)
		case .Roman:
			if b == 0x1B { st.iso = .Escape_Start; continue }
			st.iso_output_flag = false
			if b == 0x5C { w_mid(dst, &dp, 0x00A5); continue }
			if b == 0x7E { w_upper(dst, &dp, 0x203E); continue }
			if b > 0x7F || b == 0x0E || b == 0x0F { return .Malformed, sp, dp }
			w_ascii(dst, &dp, b)
		case .Katakana:
			if b == 0x1B { st.iso = .Escape_Start; continue }
			st.iso_output_flag = false
			if b >= 0x21 && b <= 0x5F { w_upper(dst, &dp, u16(b) - 0x21 + 0xFF61); continue }
			return .Malformed, sp, dp
		case .Lead_Byte:
			if b == 0x1B { st.iso = .Escape_Start; continue }
			st.iso_output_flag = false
			if b >= 0x21 && b <= 0x7E {
				st.iso_lead = b
				st.iso = .Trail_Byte
				continue
			}
			return .Malformed, sp, dp
		case .Trail_Byte:
			if b == 0x1B {
				st.iso = .Escape_Start
				return .Malformed, sp, dp
			}
			st.iso = .Lead_Byte
			lead := st.iso_lead - 0x21
			t := b - 0x21
			if lead == 0x03 && t < 0x53 { w_upper(dst, &dp, 0x3041 + u16(t)); continue }
			if lead == 0x04 && t < 0x56 { w_upper(dst, &dp, 0x30A1 + u16(t)); continue }
			if t > 0xFE - 0xA1 { return .Malformed, sp, dp }
			if !jis0208_write(lead, t, dst, &dp) { return .Malformed, sp, dp }
		case .Escape_Start:
			if b == 0x24 || b == 0x28 {
				st.iso_lead = b
				st.iso = .Escape
				continue
			}
			st.iso_output_flag = false
			st.iso = st.iso_output
			return .Malformed, sp - 1, dp
		case .Escape:
			s: Iso_State
			found := true
			switch {
			case st.iso_lead == 0x28 && b == 0x42:              s = .Ascii
			case st.iso_lead == 0x28 && b == 0x4A:              s = .Roman
			case st.iso_lead == 0x28 && b == 0x49:              s = .Katakana
			case st.iso_lead == 0x24 && (b == 0x40 || b == 0x42): s = .Lead_Byte
			case: found = false
			}
			if found {
				st.iso_lead = 0
				st.iso = s
				st.iso_output = s
				flag := st.iso_output_flag
				st.iso_output_flag = true
				if flag { return .Malformed, sp, dp }
				continue
			}
			st.iso_pending_prepended = true
			st.iso_output_flag = false
			st.iso = st.iso_output
			return .Malformed, sp - 1, dp
		}
	}
}
