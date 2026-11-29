// pcre2_extuni.c and pcre2_script_run.c (PCRE2 10.43). BSD-3-Clause, src/pcre2/LICENCE.
package pcre2

// extuni: the end of an extended grapheme cluster that starts with character c, whose
// following code unit is at s[eptr_in]
extuni :: proc(c_in: u32, s: []u8, eptr_in: int, start_subject: int, end_subject: int, utf: bool, xcount: ^int) -> int {
	c := c_in
	eptr := eptr_in
	lgb := ucd_graphbreak(c)
	for eptr < end_subject {
		rgb: u32
		len := 1
		if !utf {
			c = u32(s[eptr])
		} else {
			c, len = GETCHARLEN(s, eptr)
		}
		rgb = ucd_graphbreak(c)
		if ucp_gbtable[lgb] & (1 << rgb) == 0 do break

		// Not breaking between Regional Indicators is allowed only if there are an even
		// number of preceding RIs
		if lgb == ucp_gbRegional_Indicator && rgb == ucp_gbRegional_Indicator {
			ricount := 0
			bptr := eptr - 1
			if utf {
				for s[bptr] & 0xc0 == 0x80 do bptr -= 1 // BACKCHAR
			}
			for bptr > start_subject {
				bptr -= 1
				if utf {
					for s[bptr] & 0xc0 == 0x80 do bptr -= 1
					c = GETCHAR(s, bptr)
				} else {
					c = u32(s[bptr])
				}
				if ucd_graphbreak(c) != ucp_gbRegional_Indicator do break
				ricount += 1
			}
			if ricount & 1 != 0 do break // Grapheme break required
		}

		// Extend or ZWJ after Extended_Pictographic keeps the left property
		if (rgb != ucp_gbExtend && rgb != ucp_gbZWJ) || lgb != ucp_gbExtended_Pictographic do lgb = rgb

		eptr += len
		if xcount != nil do xcount^ += 1
	}
	return eptr
}

@(private) SCRIPT_UNSET :: 0
@(private) SCRIPT_MAP :: 1
@(private) SCRIPT_HANPENDING :: 2
@(private) SCRIPT_HANHIRAKATA :: 3
@(private) SCRIPT_HANBOPOMOFO :: 4
@(private) SCRIPT_HANHANGUL :: 5

UCD_MAPSIZE :: ucp_Unknown / 32 + 1
FULL_MAPSIZE :: ucp_Script_Count / 32 + 1

// MAPBIT as the C has it: the masked bit, not a boolean
@(private)
mapbit_v :: #force_inline proc "contextless" (m: []u32, n: u32) -> u32 { return m[n / 32] & (1 << (n % 32)) }

// script_run: whether s[ptr_in:endptr] is a script run
script_run :: proc(s: []u8, ptr_in: int, endptr: int, utf: bool) -> bool {
	ptr := ptr_in
	require_state: u32 = SCRIPT_UNSET
	require_map: [FULL_MAPSIZE]u32
	m: [FULL_MAPSIZE]u32
	require_digitset: u32 = 0
	c: u32

	if ptr >= endptr do return true
	c = GETCHARINCTEST(s, &ptr, utf)
	if ptr >= endptr do return true

	for {
		ucd := get_ucd(c)
		script := u32(ucd.script)

		if script == ucp_Unknown do return false

		if ucd_scriptx_prop(ucd) != 0 || (script != ucp_Inherited && script != ucp_Common) {
			ok: bool
			sx := int(ucd_scriptx_prop(ucd))
			for i in 0 ..< UCD_MAPSIZE do m[i] = ucd_script_sets[sx + i]
			for i in UCD_MAPSIZE ..< FULL_MAPSIZE do m[i] = 0
			if script != ucp_Common && script != ucp_Inherited do m[script / 32] |= 1 << (script % 32)

			switch require_state {
			case SCRIPT_UNSET:
				switch script {
				case ucp_Han:
					require_state = SCRIPT_HANPENDING
				case ucp_Hiragana, ucp_Katakana:
					require_state = SCRIPT_HANHIRAKATA
				case ucp_Bopomofo:
					require_state = SCRIPT_HANBOPOMOFO
				case ucp_Hangul:
					require_state = SCRIPT_HANHANGUL
				case:
					require_map = m
					require_state = SCRIPT_MAP
				}

			case SCRIPT_HANPENDING:
				if script != ucp_Han {
					FOUND_BOPOMOFO :: 1
					FOUND_HIRAGANA :: 2
					FOUND_KATAKANA :: 4
					FOUND_HANGUL :: 8
					chspecial: u32 = 0
					if mapbit_v(m[:], ucp_Bopomofo) != 0 do chspecial |= FOUND_BOPOMOFO
					if mapbit_v(m[:], ucp_Hiragana) != 0 do chspecial |= FOUND_HIRAGANA
					if mapbit_v(m[:], ucp_Katakana) != 0 do chspecial |= FOUND_KATAKANA
					if mapbit_v(m[:], ucp_Hangul) != 0 do chspecial |= FOUND_HANGUL
					if chspecial == 0 do return false
					if chspecial == FOUND_BOPOMOFO {
						require_state = SCRIPT_HANBOPOMOFO
					} else if chspecial == (FOUND_HIRAGANA | FOUND_KATAKANA) {
						require_state = SCRIPT_HANHIRAKATA
					}
				}

			case SCRIPT_HANHIRAKATA:
				if mapbit_v(m[:], ucp_Han) + mapbit_v(m[:], ucp_Hiragana) + mapbit_v(m[:], ucp_Katakana) == 0 do return false

			case SCRIPT_HANBOPOMOFO:
				if mapbit_v(m[:], ucp_Han) + mapbit_v(m[:], ucp_Bopomofo) == 0 do return false

			case SCRIPT_HANHANGUL:
				if mapbit_v(m[:], ucp_Han) + mapbit_v(m[:], ucp_Hangul) == 0 do return false

			case SCRIPT_MAP:
				ok = false
				for i in 0 ..< FULL_MAPSIZE {
					if require_map[i] & m[i] != 0 {
						ok = true
						break
					}
				}
				if !ok do return false
				switch script {
				case ucp_Han:
					require_state = SCRIPT_HANPENDING
				case ucp_Hiragana, ucp_Katakana:
					require_state = SCRIPT_HANHIRAKATA
				case ucp_Bopomofo:
					require_state = SCRIPT_HANBOPOMOFO
				case ucp_Hangul:
					require_state = SCRIPT_HANHANGUL
				case:
					for i in 0 ..< FULL_MAPSIZE do require_map[i] &= m[i]
				}
			}
		}

		// all decimal digits must be from the same set of 10
		if u32(ucd.chartype) == ucp_Nd {
			digitset: u32
			if c <= ucd_digit_sets[1] {
				digitset = 1
			} else {
				mid: u32
				bot: u32 = 1
				top := ucd_digit_sets[0]
				for {
					if top <= bot + 1 {
						digitset = top
						break
					}
					mid = (top + bot) / 2
					if c <= ucd_digit_sets[mid] do top = mid
					else do bot = mid
				}
			}
			if require_digitset == 0 {
				require_digitset = digitset
			} else if digitset != require_digitset {
				return false
			}
		}

		if ptr >= endptr do return true
		c = GETCHARINCTEST(s, &ptr, utf)
	}
}
