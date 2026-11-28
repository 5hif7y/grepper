// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
package grepper

// encoding_rs 0.8.34 (ripgrep 14.1.1's), the decoding side: a Decoder with its BOM life cycle
// (lib.rs, Decoder; macros.rs, public_decode_function) over a variant decoder per encoding,
// and decode_to_utf8, which writes U+FFFD for each malformed sequence. Ported literally,
// including how much a call consumes and writes when the output is nearly full: grep-searcher
// reads through encoding_rs_io, whose chunks are what each line buffer fill sees (src/decode.odin).

// Encoding, its names and variants, the labels and the tables: src/encoding_data.odin,
// generated from encoding_rs by tools/gen_encoding_data.py

// Encoding::for_label: ASCII whitespace trimmed, ASCII letters lowercased, then a binary
// search of LABELS_SORTED (ordered by length, then by bytes compared from the end)
encoding_for_label :: proc(label: string) -> (enc: Encoding, ok: bool) {
	is_space :: #force_inline proc(b: u8) -> bool { return b == 0x09 || b == 0x0A || b == 0x0C || b == 0x0D || b == 0x20 }
	is_label :: #force_inline proc(b: u8) -> bool {
		return ('a' <= b && b <= 'z') || ('0' <= b && b <= '9') || b == '-' || b == '_' || b == ':' || b == '.'
	}
	trimmed: [LONGEST_LABEL_LENGTH]u8
	n, i := 0, 0
	for {     // before
		if i >= len(label) { return }
		b := label[i]
		i += 1
		if is_space(b) { continue }
		if 'A' <= b && b <= 'Z' { trimmed[0] = b + 0x20; n = 1; break }
		if is_label(b) { trimmed[0] = b; n = 1; break }
		return
	}
	for i < len(label) {     // inside
		b := label[i]
		i += 1
		if is_space(b) { break }
		if 'A' <= b && b <= 'Z' { b += 0x20 } else if !is_label(b) { return }
		if n == LONGEST_LABEL_LENGTH { return }   // no label is this long
		trimmed[n] = b
		n += 1
	}
	for i < len(label) {     // after: no label has a space inside
		if !is_space(label[i]) { return }
		i += 1
	}
	cand := string(trimmed[:n])
	lo, hi := 0, len(LABELS_SORTED)
	for lo < hi {
		mid := (lo + hi) / 2
		c := label_cmp(LABELS_SORTED[mid], cand)
		if c == 0 { return ENCODINGS_IN_LABEL_SORT[mid], true }
		if c < 0 { lo = mid + 1 } else { hi = mid }
	}
	return
}

// the order of LABELS_SORTED: by length, then by bytes from the last to the first
@(private="file")
label_cmp :: proc(probe, cand: string) -> int {
	if len(probe) != len(cand) { return -1 if len(probe) < len(cand) else 1 }
	for k := len(probe) - 1; k >= 0; k -= 1 {
		if probe[k] != cand[k] { return -1 if probe[k] < cand[k] else 1 }
	}
	return 0
}

// Encoding::for_label_no_replacement (grep-searcher's Encoding::new): the replacement
// encoding is not one to search with
encoding_for_label_no_replacement :: proc(label: string) -> (Encoding, bool) {
	enc, ok := encoding_for_label(label)
	if !ok || enc == .REPLACEMENT { return {}, false }
	return enc, true
}

// Encoding::for_bom
encoding_for_bom :: proc(b: []u8) -> (enc: Encoding, bom_len: int, ok: bool) {
	if len(b) >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF { return .UTF_8, 3, true }
	if len(b) >= 2 && b[0] == 0xFF && b[1] == 0xFE { return .UTF_16LE, 2, true }
	if len(b) >= 2 && b[0] == 0xFE && b[1] == 0xFF { return .UTF_16BE, 2, true }
	return
}

Decoder_Result :: enum u8 { Input_Empty, Output_Full, Malformed }

@(private="file")
Life_Cycle :: enum u8 {
	At_Start, At_Utf8_Start, At_Utf16Be_Start, At_Utf16Le_Start,
	Seen_Utf8_First, Seen_Utf8_Second, Seen_Utf16Be_First, Seen_Utf16Le_First,
	Converting_With_Pending_BB, Converting, Finished,
}

// Utf16Decoder (utf_16.rs)
@(private="file")
Utf16_State :: struct {
	lead_surrogate: u16,     // if non-zero and !pending_bmp, a pending lead surrogate
	lead_byte:      u8,
	has_lead_byte:  bool,
	be:             bool,
	pending_bmp:    bool,    // lead_surrogate is a pending BMP character
}

// Utf8Decoder (utf_8.rs)
@(private="file")
Utf8_State :: struct {
	code_point:     u32,
	bytes_seen:     int,     // continuations only
	bytes_needed:   int,
	lower_boundary: u8,
	upper_boundary: u8,
}

Decoder :: struct {
	encoding: Encoding,
	life:     Life_Cycle,
	utf16:    Utf16_State,
	utf8:     Utf8_State,
	single:   ^[128]u16,      // SingleByteDecoder's table
	cjk:      Cjk_State,      // the CJK decoders' (src/encoding_cjk.odin)
}

@(private="file")
variant_reset :: proc(d: ^Decoder, enc: Encoding) {
	d.encoding = enc
	d.utf16 = {be = enc == .UTF_16BE}
	d.utf8 = {lower_boundary = 0x80, upper_boundary = 0xBF}
	d.single = single_byte_table(enc)
	d.cjk = {}
}

// Encoding::new_decoder_with_bom_removal: a BOM of this encoding at the start is removed
decoder_new_with_bom_removal :: proc(enc: Encoding) -> (d: Decoder) {
	variant_reset(&d, enc)
	#partial switch enc {
	case .UTF_8:    d.life = .At_Utf8_Start
	case .UTF_16BE: d.life = .At_Utf16Be_Start
	case .UTF_16LE: d.life = .At_Utf16Le_Start
	case:           d.life = .Converting
	}
	return
}

// Decoder::decode_to_utf8: as decode_to_utf8_without_replacement, a U+FFFD written for each
// malformed sequence (there is always room: the variant reports OutputFull first)
decode_to_utf8 :: proc(d: ^Decoder, src: []u8, dst: []u8, last: bool) -> (r: Decoder_Result, read, written: int) {
	for {
		res, nr, nw := decode_to_utf8_without_replacement(d, src[read:], dst[written:], last)
		read += nr
		written += nw
		switch res {
		case .Input_Empty, .Output_Full:
			return res, read, written
		case .Malformed:
			dst[written] = 0xEF
			dst[written + 1] = 0xBF
			dst[written + 2] = 0xBD
			written += 3
		}
	}
}

// public_decode_function: the BOM sniffing and removal states, then the variant
decode_to_utf8_without_replacement :: proc(d: ^Decoder, src: []u8, dst: []u8, last: bool) -> (Decoder_Result, int, int) {
	offset := 0
	for {
		switch d.life {
		case .Converting:
			return checking_end(d, src, dst, last)
		case .At_Start:
			if len(src) == 0 { return .Input_Empty, 0, 0 }
			switch src[0] {
			case 0xEF: d.life = .Seen_Utf8_First; offset += 1
			case 0xFE: d.life = .Seen_Utf16Be_First; offset += 1
			case 0xFF: d.life = .Seen_Utf16Le_First; offset += 1
			case:      d.life = .Converting
			}
		case .At_Utf8_Start:
			if len(src) == 0 { return .Input_Empty, 0, 0 }
			if src[0] == 0xEF { d.life = .Seen_Utf8_First; offset += 1 } else { d.life = .Converting }
		case .At_Utf16Be_Start:
			if len(src) == 0 { return .Input_Empty, 0, 0 }
			if src[0] == 0xFE { d.life = .Seen_Utf16Be_First; offset += 1 } else { d.life = .Converting }
		case .At_Utf16Le_Start:
			if len(src) == 0 { return .Input_Empty, 0, 0 }
			if src[0] == 0xFF { d.life = .Seen_Utf16Le_First; offset += 1 } else { d.life = .Converting }
		case .Seen_Utf8_First:
			if offset >= len(src) {
				if last { return after_one_bom_byte(d, src, dst, last, offset, 0xEF) }
				return .Input_Empty, offset, 0
			}
			if src[offset] == 0xBB { d.life = .Seen_Utf8_Second; offset += 1; continue }
			return after_one_bom_byte(d, src, dst, last, offset, 0xEF)
		case .Seen_Utf8_Second:
			if offset >= len(src) {
				if last { return after_two_bom_bytes(d, src, dst, last, offset) }
				return .Input_Empty, offset, 0
			}
			if src[offset] == 0xBF {
				d.life = .Converting
				offset += 1
				if d.encoding != .UTF_8 { variant_reset(d, .UTF_8) }
				return checking_end_with_offset(d, src, dst, last, offset)
			}
			return after_two_bom_bytes(d, src, dst, last, offset)
		case .Seen_Utf16Be_First:
			if offset >= len(src) {
				if last { return after_one_bom_byte(d, src, dst, last, offset, 0xFE) }
				return .Input_Empty, offset, 0
			}
			if src[offset] == 0xFF {
				d.life = .Converting
				offset += 1
				if d.encoding != .UTF_16BE { variant_reset(d, .UTF_16BE) }
				return checking_end_with_offset(d, src, dst, last, offset)
			}
			return after_one_bom_byte(d, src, dst, last, offset, 0xFE)
		case .Seen_Utf16Le_First:
			if offset >= len(src) {
				if last { return after_one_bom_byte(d, src, dst, last, offset, 0xFF) }
				return .Input_Empty, offset, 0
			}
			if src[offset] == 0xFE {
				d.life = .Converting
				offset += 1
				if d.encoding != .UTF_16LE { variant_reset(d, .UTF_16LE) }
				return checking_end_with_offset(d, src, dst, last, offset)
			}
			return after_one_bom_byte(d, src, dst, last, offset, 0xFF)
		case .Converting_With_Pending_BB:
			return after_one_bom_byte(d, src, dst, last, 0, 0xBB)
		case .Finished:
			panic("Must not use a decoder that has finished.")
		}
	}
}

@(private="file")
after_one_bom_byte :: proc(d: ^Decoder, src: []u8, dst: []u8, last: bool, offset: int, first_byte: u8) -> (Decoder_Result, int, int) {
	d.life = .Converting
	if offset == 0 {
		// the first byte was seen in an earlier call
		first := [1]u8{first_byte}
		res, _, written := variant_decode(d, first[:], dst, false)
		read := 0
		switch res {
		case .Input_Empty:
			r2, nr, nw := checking_end(d, src, dst[written:], last)
			res = r2
			read = nr
			written += nw
		case .Malformed:
		case .Output_Full:
			panic("Output buffer must have been too small.")
		}
		return res, read, written
	}
	return checking_end(d, src, dst, last)
}

@(private="file")
after_two_bom_bytes :: proc(d: ^Decoder, src: []u8, dst: []u8, last: bool, offset: int) -> (Decoder_Result, int, int) {
	d.life = .Converting
	if offset == 0 {
		ef_bb := [2]u8{0xEF, 0xBB}
		res, read, written := variant_decode(d, ef_bb[:], dst, false)
		switch res {
		case .Input_Empty:
			r2, nr, nw := checking_end(d, src, dst[written:], last)
			res = r2
			read = nr
			written += nw
		case .Malformed:
			// the first byte was malformed: the second, not in src, comes before the next buffer
			if read == 1 { d.life = .Converting_With_Pending_BB }
			read = 0
		case .Output_Full:
			panic("Output buffer must have been too small.")
		}
		return res, read, written
	}
	if offset == 1 { return after_one_bom_byte(d, src, dst, last, 0, 0xEF) }
	return checking_end(d, src, dst, last)
}

@(private="file")
checking_end_with_offset :: proc(d: ^Decoder, src: []u8, dst: []u8, last: bool, offset: int) -> (Decoder_Result, int, int) {
	res, read, written := checking_end(d, src[offset:], dst, last)
	return res, read + offset, written
}

@(private="file")
checking_end :: proc(d: ^Decoder, src: []u8, dst: []u8, last: bool) -> (Decoder_Result, int, int) {
	res, read, written := variant_decode(d, src, dst, last)
	if last && res == .Input_Empty { d.life = .Finished }
	return res, read, written
}

@(private="file")
variant_decode :: proc(d: ^Decoder, src: []u8, dst: []u8, last: bool) -> (Decoder_Result, int, int) {
	switch ENCODING_VARIANT[d.encoding] {
	case .Utf16Le, .Utf16Be: return utf16_decode(&d.utf16, src, dst, last)
	case .Utf8:              return utf8_decode(&d.utf8, src, dst, last)
	case .Single_Byte:       return single_byte_decode(d.single, src, dst)
	case .User_Defined:      return user_defined_decode(src, dst)
	case .Gbk, .Gb18030:     return gb18030_decode(&d.cjk, src, dst, last)
	case .Big5:              return two_byte_decode(.Big5, &d.cjk, src, dst, last)
	case .Euc_Kr:            return two_byte_decode(.Euc_Kr, &d.cjk, src, dst, last)
	case .Shift_Jis:         return two_byte_decode(.Shift_Jis, &d.cjk, src, dst, last)
	case .Euc_Jp:            return euc_jp_decode(&d.cjk, src, dst, last)
	case .Iso2022Jp:         return iso_2022_jp_decode(&d.cjk, src, dst, last)
	case .Replacement:
		// for_label_no_replacement refuses it, and no BOM leads to it
		panic("the replacement encoding is never decoded")
	}
	return .Input_Empty, 0, 0
}

// the encodings whose decoders are ported; -E refuses the others until they are
encoding_supported :: proc(e: Encoding) -> bool {
	return ENCODING_VARIANT[e] != .Replacement
}

// ---------------------------------------------------------------------------------------------
// UTF-16 (utf_16.rs, through macros.rs' decoder_function): the bytes two at a time; the fast
// path copies whole code units while no lead byte or surrogate is pending. Space checks as
// Utf8Destination's: check_space_bmp is pos + 2 < len, check_space_astral pos + 3 < len

@(private="file")
utf16_decode :: proc(st: ^Utf16_State, src: []u8, dst: []u8, last: bool) -> (Decoder_Result, int, int) {
	sp, dp := 0, 0
	if st.pending_bmp {
		if !(dp + 2 < len(dst)) { return .Output_Full, 0, 0 }
		write_bmp_utf8(dst, &dp, st.lead_surrogate)
		st.pending_bmp = false
		st.lead_surrogate = 0
	}
	for {
		if !st.has_lead_byte && st.lead_surrogate == 0 {
			if copy_utf16_from(st.be, src, &sp, dst, &dp) { return .Malformed, sp, dp }
		}
		if sp >= len(src) {
			if last && (st.lead_surrogate != 0 || st.has_lead_byte) {
				// space without intent to write, for the replacement character
				if !(dp + 2 < len(dst)) { return .Output_Full, 0, 0 }
				st.lead_surrogate = 0
				st.has_lead_byte = false
				return .Malformed, sp, dp
			}
			return .Input_Empty, sp, dp
		}
		if !(dp + 3 < len(dst)) { return .Output_Full, sp, dp }
		b := src[sp]
		sp += 1
		if !st.has_lead_byte {
			st.lead_byte = b
			st.has_lead_byte = true
			continue
		}
		st.has_lead_byte = false
		lead := st.lead_byte
		unit := u16(lead) << 8 | u16(b) if st.be else u16(b) << 8 | u16(lead)
		high := unit & 0xFC00
		if high == 0xD800 {
			if st.lead_surrogate != 0 {
				// the previous high surrogate was in error; this one is the new pending one
				st.lead_surrogate = unit
				return .Malformed, sp, dp
			}
			st.lead_surrogate = unit
			continue
		}
		if high == 0xDC00 {
			if st.lead_surrogate == 0 { return .Malformed, sp, dp }
			write_surrogate_pair_utf8(dst, &dp, st.lead_surrogate, unit)
			st.lead_surrogate = 0
			continue
		}
		if st.lead_surrogate != 0 {
			// the previous high surrogate was in error; this unit is a pending BMP character
			st.lead_surrogate = unit
			st.pending_bmp = true
			return .Malformed, sp, dp
		}
		write_bmp_utf8(dst, &dp, unit)
	}
}

// Utf8Destination::copy_utf16_from: whole code units while they convert, a last high
// surrogate left for later (it may pair with the next buffer); true on an unpaired surrogate
@(private="file")
copy_utf16_from :: proc(be: bool, src: []u8, sp: ^int, dst: []u8, dp: ^int) -> (had_error: bool) {
	units := (len(src) - sp^) / 2
	if units == 0 { return false }
	unit_at :: #force_inline proc(src: []u8, base, i: int, be: bool) -> u16 {
		a, b := src[base + 2 * i], src[base + 2 * i + 1]
		return u16(a) << 8 | u16(b) if be else u16(b) << 8 | u16(a)
	}
	base := sp^
	last_unit := unit_at(src, base, units - 1, be)
	if last_unit >= 0xD800 && last_unit < 0xDC00 { units -= 1 }
	read, written, err := convert_utf16_to_utf8(src, base, units, be, dst[dp^:])
	sp^ += read * 2
	dp^ += written
	return err
}

// convert_unaligned_utf16_to_utf8 (handles.rs, its ALU path: rg builds encoding_rs without
// simd-accel)
@(private="file")
convert_utf16_to_utf8 :: proc(src: []u8, base, src_len: int, be: bool, dst: []u8) -> (read, written: int, had_error: bool) {
	if len(dst) < 4 { return 0, 0, false }
	unit_at :: #force_inline proc(src: []u8, base, i: int, be: bool) -> u16 {
		a, b := src[base + 2 * i], src[base + 2 * i + 1]
		return u16(a) << 8 | u16(b) if be else u16(b) << 8 | u16(a)
	}
	src_pos, dst_pos := 0, 0
	dst_len_minus_three := len(dst) - 3
	outer: for {
		// copy_unaligned_basic_latin_to_ascii_alu
		n := min(src_len - src_pos, len(dst) - dst_pos)
		i := 0
		non_ascii: u16
		for {
			if i == n { return src_pos + i, dst_pos + i, false }
			u := unit_at(src, base, src_pos + i, be)
			if u > 0x7F { non_ascii = u; break }
			dst[dst_pos + i] = u8(u)
			i += 1
		}
		src_pos += i
		dst_pos += i
		if dst_pos >= dst_len_minus_three { break outer }
		src_pos += 1
		for {
			m := non_ascii - 0xD800
			if m > 0xDFFF - 0xD800 {
				if non_ascii < 0x800 {
					dst[dst_pos] = u8((non_ascii >> 6) | 0xC0)
					dst[dst_pos + 1] = u8((non_ascii & 0x3F) | 0x80)
					dst_pos += 2
				} else {
					dst[dst_pos] = u8((non_ascii >> 12) | 0xE0)
					dst[dst_pos + 1] = u8(((non_ascii & 0xFC0) >> 6) | 0x80)
					dst[dst_pos + 2] = u8((non_ascii & 0x3F) | 0x80)
					dst_pos += 3
				}
			} else if m <= 0xDBFF - 0xD800 {
				if src_pos >= src_len { return src_pos, dst_pos, true }   // unpaired at the end
				second := unit_at(src, base, src_pos, be)
				if second - 0xDC00 > 0xDFFF - 0xDC00 { return src_pos, dst_pos, true }
				src_pos += 1
				point := (u32(non_ascii) << 10) + u32(second) - (((0xD800 << 10) - 0x10000) + 0xDC00)
				dst[dst_pos] = u8((point >> 18) | 0xF0)
				dst[dst_pos + 1] = u8(((point & 0x3F000) >> 12) | 0x80)
				dst[dst_pos + 2] = u8(((point & 0xFC0) >> 6) | 0x80)
				dst[dst_pos + 3] = u8((point & 0x3F) | 0x80)
				dst_pos += 4
			} else {
				return src_pos, dst_pos, true   // unpaired low surrogate
			}
			if dst_pos >= dst_len_minus_three || src_pos == src_len { break outer }
			u := unit_at(src, base, src_pos, be)
			src_pos += 1
			if u > 0x7F { non_ascii = u; continue }
			dst[dst_pos] = u8(u)
			dst_pos += 1
			continue outer
		}
	}
	return src_pos, dst_pos, false
}

@(private="file")
write_bmp_utf8 :: #force_inline proc(dst: []u8, dp: ^int, bmp: u16) {
	p := dp^
	switch {
	case bmp < 0x80:
		dst[p] = u8(bmp)
		dp^ = p + 1
	case bmp < 0x800:
		dst[p] = u8((bmp >> 6) | 0xC0)
		dst[p + 1] = u8((bmp & 0x3F) | 0x80)
		dp^ = p + 2
	case:
		dst[p] = u8((bmp >> 12) | 0xE0)
		dst[p + 1] = u8(((bmp & 0xFC0) >> 6) | 0x80)
		dst[p + 2] = u8((bmp & 0x3F) | 0x80)
		dp^ = p + 3
	}
}

@(private="file")
write_surrogate_pair_utf8 :: #force_inline proc(dst: []u8, dp: ^int, high, low: u16) {
	point := (u32(high) << 10) + u32(low) - (((0xD800 << 10) - 0x10000) + 0xDC00)
	p := dp^
	dst[p] = u8((point >> 18) | 0xF0)
	dst[p + 1] = u8(((point & 0x3F000) >> 12) | 0x80)
	dst[p + 2] = u8(((point & 0xFC0) >> 6) | 0x80)
	dst[p + 3] = u8((point & 0x3F) | 0x80)
	dp^ = p + 4
}

// ---------------------------------------------------------------------------------------------
// UTF-8 (utf_8.rs): copy_utf8_up_to_invalid_from while no sequence is pending, then the
// WHATWG decoder's state machine one byte at a time; check_space_astral before each byte

@(private="file")
utf8_decode :: proc(st: ^Utf8_State, src: []u8, dst: []u8, last: bool) -> (Decoder_Result, int, int) {
	sp, dp := 0, 0
	for {
		if st.bytes_needed == 0 {
			// Utf8Destination::copy_utf8_up_to_invalid_from
			m := min(len(src) - sp, len(dst) - dp)
			v := utf8_valid_up_to(src[sp:sp + m])
			copy(dst[dp:dp + v], src[sp:sp + v])
			sp += v
			dp += v
		}
		if sp >= len(src) {
			if last && st.bytes_needed != 0 {
				st.code_point = 0
				st.bytes_needed = 0
				st.bytes_seen = 0
				return .Malformed, sp, dp
			}
			return .Input_Empty, sp, dp
		}
		if !(dp + 3 < len(dst)) { return .Output_Full, sp, dp }
		b := src[sp]
		sp += 1
		if st.bytes_needed == 0 {
			switch {
			case b < 0x80:
				dst[dp] = b
				dp += 1
			case b < 0xC2:
				return .Malformed, sp, dp
			case b < 0xE0:
				st.bytes_needed = 1
				st.code_point = u32(b) & 0x1F
			case b < 0xF0:
				if b == 0xE0 { st.lower_boundary = 0xA0 } else if b == 0xED { st.upper_boundary = 0x9F }
				st.bytes_needed = 2
				st.code_point = u32(b) & 0xF
			case b < 0xF5:
				if b == 0xF0 { st.lower_boundary = 0x90 } else if b == 0xF4 { st.upper_boundary = 0x8F }
				st.bytes_needed = 3
				st.code_point = u32(b) & 0x7
			case:
				return .Malformed, sp, dp
			}
			continue
		}
		if !(b >= st.lower_boundary && b <= st.upper_boundary) {
			st.code_point = 0
			st.bytes_needed = 0
			st.bytes_seen = 0
			st.lower_boundary = 0x80
			st.upper_boundary = 0xBF
			return .Malformed, sp - 1, dp    // the byte is unread
		}
		st.lower_boundary = 0x80
		st.upper_boundary = 0xBF
		st.code_point = (st.code_point << 6) | (u32(b) & 0x3F)
		st.bytes_seen += 1
		if st.bytes_seen != st.bytes_needed { continue }
		if st.bytes_needed == 3 {
			write_astral_utf8(dst, &dp, st.code_point)
		} else {
			write_bmp_utf8(dst, &dp, u16(st.code_point))
		}
		st.code_point = 0
		st.bytes_needed = 0
		st.bytes_seen = 0
	}
}

// utf8_valid_up_to: the length of the longest prefix made of complete, valid sequences
utf8_valid_up_to :: proc(b: []u8) -> int {
	i := 0
	for i < len(b) {
		c := b[i]
		if c < 0x80 { i += 1; continue }
		need: int
		lo, hi := u8(0x80), u8(0xBF)
		switch c {
		case 0xC2 ..= 0xDF: need = 1
		case 0xE0:          need, lo = 2, 0xA0
		case 0xED:          need, hi = 2, 0x9F
		case 0xE1 ..= 0xEC, 0xEE ..= 0xEF: need = 2
		case 0xF0:          need, lo = 3, 0x90
		case 0xF4:          need, hi = 3, 0x8F
		case 0xF1 ..= 0xF3: need = 3
		case:               return i
		}
		if i + need >= len(b) { return i }    // incomplete
		if b[i + 1] < lo || b[i + 1] > hi { return i }
		for k in 2 ..= need {
			if b[i + k] < 0x80 || b[i + k] > 0xBF { return i }
		}
		i += need + 1
	}
	return i
}

// ---------------------------------------------------------------------------------------------
// Single-byte (single_byte.rs): ASCII copied while there is room, a non-ASCII byte through
// the table with check_space_bmp (copy_ascii_from_check_space_bmp)

@(private="file")
single_byte_decode :: proc(table: ^[128]u16, src: []u8, dst: []u8) -> (Decoder_Result, int, int) {
	sp, dp := 0, 0
	outermost: for {
		// copy_ascii_from_check_space_bmp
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
			mapped := table[int(non_ascii) - 0x80]
			if mapped == 0 { return .Malformed, sp, dp }
			write_bmp_utf8(dst, &dp, mapped)
			if sp >= len(src) { return .Input_Empty, sp, dp }
			if !(dp + 2 < len(dst)) { return .Output_Full, sp, dp }
			b := src[sp]
			sp += 1
			for {
				if b > 127 { non_ascii = b; continue middle }
				dst[dp] = b
				dp += 1
				if b < 60 {
					// punctuation: stay out of the ASCII copy
					if sp >= len(src) { return .Input_Empty, sp, dp }
					if !(dp + 2 < len(dst)) { return .Output_Full, sp, dp }
					b = src[sp]
					sp += 1
					continue
				}
				continue outermost
			}
		}
	}
}

// x-user-defined (x_user_defined.rs): a byte at a time, check_space_bmp; 0x80-0xFF go to
// U+F780-U+F7FF
@(private="file")
user_defined_decode :: proc(src: []u8, dst: []u8) -> (Decoder_Result, int, int) {
	sp, dp := 0, 0
	for {
		if sp >= len(src) { return .Input_Empty, sp, dp }
		if !(dp + 2 < len(dst)) { return .Output_Full, sp, dp }
		b := src[sp]
		sp += 1
		if b < 0x80 {
			dst[dp] = b
			dp += 1
		} else {
			write_bmp_utf8(dst, &dp, u16(b) + 0xF700)
		}
	}
}

@(private="file")
write_astral_utf8 :: #force_inline proc(dst: []u8, dp: ^int, point: u32) {
	p := dp^
	dst[p] = u8((point >> 18) | 0xF0)
	dst[p + 1] = u8(((point & 0x3F000) >> 12) | 0x80)
	dst[p + 2] = u8(((point & 0xFC0) >> 6) | 0x80)
	dst[p + 3] = u8((point & 0x3F) | 0x80)
	dp^ = p + 4
}
