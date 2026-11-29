// pcre2_match.c (PCRE2 10.43), part 1: the frames, the match block, the driver that
// stands in for the C's RMATCH/RRETURN gotos, and pcre2_match itself.
// BSD-3-Clause, src/pcre2/LICENCE.
//
// The C keeps backtracking points in a vector of heap frames: RMATCH(ecode, RMn) starts a
// new frame (a copy of the current one from eptr on) and jumps to NEW_FRAME; RRETURN(rc)
// goes back back_frame bytes and jumps to the label L_RMn after the RMATCH that made the
// frame. Here each opcode family is a procedure that returns what to do next (an Action);
// a procedure with RMATCH sites is entered again with the RMn of the site it left from
// (resume), and continues from there. Frames are kept in a vector of Heapframe, with the
// ovectors in a parallel vector; back_frame and last_group_offset count frames, not bytes.
package pcre2

RECURSE_UNSET :: 0xffffffff

PUBLIC_MATCH_OPTIONS :: PCRE2_ANCHORED | PCRE2_ENDANCHORED | PCRE2_NOTBOL | PCRE2_NOTEOL | PCRE2_NOTEMPTY | PCRE2_NOTEMPTY_ATSTART | PCRE2_NO_UTF_CHECK | PCRE2_PARTIAL_HARD | PCRE2_PARTIAL_SOFT | PCRE2_NO_JIT | PCRE2_COPY_MATCHED_SUBJECT | PCRE2_DISABLE_RECURSELOOP_CHECK
UINT32_MAX :: 0xffffffff
UNSET :: ~uint(0) // PCRE2_UNSET

MATCH_MATCH :: 1
MATCH_NOMATCH :: 0
MATCH_ACCEPT :: -999
MATCH_KETRPOS :: -998
MATCH_COMMIT :: -997
MATCH_PRUNE :: -996
MATCH_SKIP :: -995
MATCH_SKIP_ARG :: -994
MATCH_THEN :: -993
MATCH_BACKTRACK_MAX :: MATCH_THEN
MATCH_BACKTRACK_MIN :: MATCH_COMMIT

GF_CAPTURE :: 0x00010000
GF_NOCAPTURE :: 0x00020000
GF_CONDASSERT :: 0x00030000
GF_RECURSE :: 0x00040000
GF_IDMASK :: #force_inline proc "contextless" (a: u32) -> u32 { return a & 0xffff0000 }
GF_DATAMASK :: #force_inline proc "contextless" (a: u32) -> u32 { return a & 0x0000ffff }

REPTYPE_MIN :: 0
REPTYPE_MAX :: 1
REPTYPE_POS :: 2

@(rodata)
rep_min := [?]u32{0, 0, 1, 1, 0, 0, 0, 0, 0, 1, 0}
@(rodata)
rep_max := [?]u32{UINT32_MAX, UINT32_MAX, UINT32_MAX, UINT32_MAX, 1, 1, 0, 0, UINT32_MAX, UINT32_MAX, 1}
@(rodata)
rep_typ := [?]u32{
	REPTYPE_MAX, REPTYPE_MIN, REPTYPE_MAX, REPTYPE_MIN, REPTYPE_MAX, REPTYPE_MIN,
	REPTYPE_MAX, REPTYPE_MIN, REPTYPE_POS, REPTYPE_POS, REPTYPE_POS, REPTYPE_POS,
}

// The RMATCH return ids
RM1 :: 1
RM2 :: 2
RM3 :: 3
RM4 :: 4
RM5 :: 5
RM6 :: 6
RM7 :: 7
RM8 :: 8
RM9 :: 9
RM10 :: 10
RM11 :: 11
RM12 :: 12
RM13 :: 13
RM14 :: 14
RM15 :: 15
RM16 :: 16
RM17 :: 17
RM18 :: 18
RM19 :: 19
RM20 :: 20
RM21 :: 21
RM22 :: 22
RM23 :: 23
RM24 :: 24
RM25 :: 25
RM26 :: 26
RM27 :: 27
RM28 :: 28
RM29 :: 29
RM30 :: 30
RM31 :: 31
RM32 :: 32
RM33 :: 33
RM34 :: 34
RM35 :: 35
RM36 :: 36
RM37 :: 37
RM100 :: 100
RM101 :: 101
RM200 :: 200
RM201 :: 201
RM202 :: 202
RM203 :: 203
RM204 :: 204
RM205 :: 205
RM206 :: 206
RM207 :: 207
RM208 :: 208
RM209 :: 209
RM210 :: 210
RM211 :: 211
RM212 :: 212
RM213 :: 213
RM214 :: 214
RM215 :: 215
RM216 :: 216
RM217 :: 217
RM218 :: 218
RM219 :: 219
RM220 :: 220
RM221 :: 221
RM222 :: 222
RM223 :: 223
RM224 :: 224
RM225 :: 225

// heapframe. Pointers are indices: ecode, temp_sptr into the code; eptr, start_match,
// recurse_last_used into the subject; mark into the code (-1 for NULL)
Heapframe :: struct {
	ecode:             int,
	temp_sptr:         [2]int,
	length:            uint,
	back_frame:        int, // frames to go back on RRETURN
	temp_size:         uint,
	rdepth:            u32,
	group_frame_type:  u32,
	temp_32:           [4]u32,
	return_id:         u8,
	op:                u8,
	occu:              [6]u8,
	// the rest is copied when a new frame is made
	eptr:              int,
	start_match:       int,
	mark:              int,
	recurse_last_used: int,
	current_recurse:   u32,
	capture_last:      u32,
	last_group_offset: int, // a frame index, -1 for PCRE2_UNSET
	offset_top:        uint,
}

// offsetof(heapframe, ovector) on a 64-bit target, for the C's frame_size and heap limit
HEAPFRAME_OVECTOR_OFFSET :: 136
// HEAPFRAME_ALIGNMENT (8) is in consts.odin

// pcre2_real_match_data: the ovector, the results, and the frame vectors kept between
// matches (heapframes_size is the C's byte size, for the heap limit arithmetic)
Match_Data :: struct {
	ovector:         []uint,
	oveccount:       u16,
	rc:              int,
	mark:            int,
	subject_length:  uint,
	leftchar:        uint,
	rightchar:       uint,
	startchar:       uint,
	heapframes_size: uint,
	frames:          [dynamic]Heapframe,
	ovs:             [dynamic]uint,
}

// match_data_create_from_pattern: an ovector of top_bracket + 1 pairs
match_data_create_from_pattern :: proc(re: ^Code, allocator := context.allocator) -> ^Match_Data {
	context.allocator = allocator
	md := new(Match_Data)
	md.oveccount = re.top_bracket + 1
	md.ovector = make([]uint, 2 * int(md.oveccount))
	md.frames = make([dynamic]Heapframe)
	md.ovs = make([dynamic]uint)
	return md
}

match_data_free :: proc(md: ^Match_Data) {
	if md == nil do return
	delete(md.ovector)
	delete(md.frames)
	delete(md.ovs)
	free(md)
}

// match_block
Match_Block :: struct {
	heap_limit:           u32,
	match_limit:          u32,
	match_limit_depth:    u32,
	match_call_count:     u32,
	hitend:               bool,
	hasthen:              bool,
	allowemptypartial:    bool,
	lcc:                  []u8,
	fcc:                  []u8,
	ctypes:               []u8,
	start_offset:         uint,
	end_offset_top:       uint,
	partial:              u16,
	bsr_convention:       u16,
	name_count:           u16,
	name_entry_size:      u16,
	name_table:           []u8, // re.block (the table starts at 0)
	code:                 []u8, // start_code is index 0
	subject:              []u8, // start_subject is index 0
	check_subject:        int,
	end_subject:          int,
	true_end_subject:     int,
	end_match_ptr:        int,
	start_used_ptr:       int,
	last_used_ptr:        int,
	mark:                 int, // in code, -1 for NULL
	nomatch_mark:         int,
	verb_ecode_ptr:       int,
	verb_skip_ptr:        int,
	verb_current_recurse: u32,
	moptions:             u32,
	poptions:             u32,
	skip_arg_count:       u32,
	ignore_skip_arg:      u32,
	nltype:               u32,
	nllen:                u32,
	nl:                   [4]u8,
	callout_flags:        u32, // the callout block's flags (no callout is ever set)
}

// What a matching procedure tells the driver to do next
Action :: enum u8 {
	Next, // dispatch the opcode at the current frame's ecode
	Recurse, // RMATCH: a new frame at start_ecode, return_id already set
	Return, // RRETURN(rrc)
	Done, // return result from match()
}

// The state of one match() call: what the C keeps in its local variables
Match_State :: struct {
	mb:                  ^Match_Block,
	md:                  ^Match_Data,
	code:                []u8,
	subj:                []u8,
	frames:              ^[dynamic]Heapframe,
	ovs:                 ^[dynamic]uint,
	ovlen:               int, // 2 * top_bracket
	F:                   int, // the current frame
	f:                   ^Heapframe,
	ov:                  []uint, // the current frame's ovector
	frame_size:          uint, // the C's frame size in bytes
	top_bracket:         u16,
	start_ecode:         int,
	group_frame_type:    u32,
	assert_accept_frame: int, // -1 for NULL
	branch_end:          int,
	rrc:                 int,
	result:              int,
	utf:                 bool,
	ucp:                 bool,
}

@(private)
set_frame :: #force_inline proc(s: ^Match_State, idx: int) {
	s.F = idx
	s.f = &s.frames[idx]
	s.ov = s.ovs[idx * s.ovlen:][:s.ovlen]
}

// the ovector of frame idx
@(private)
frame_ov :: #force_inline proc(s: ^Match_State, idx: int) -> []uint {
	return s.ovs[idx * s.ovlen:][:s.ovlen]
}

// RMATCH(ecode, rid)
@(private)
rmatch :: #force_inline proc(s: ^Match_State, ecode: int, rid: u8) -> Action {
	s.start_ecode = ecode
	s.f.return_id = rid
	return .Recurse
}

// RRETURN(rc)
@(private)
rreturn :: #force_inline proc(s: ^Match_State, rc: int) -> Action {
	s.rrc = rc
	return .Return
}

// a direct return from match()
@(private)
done :: #force_inline proc(s: ^Match_State, rc: int) -> Action {
	s.result = rc
	return .Done
}

// SCHECK_PARTIAL: true when the match must return PCRE2_ERROR_PARTIAL
@(private)
scheck_partial :: #force_inline proc(s: ^Match_State) -> bool {
	mb := s.mb
	if mb.partial != 0 && (s.f.eptr > mb.start_used_ptr || mb.allowemptypartial) {
		mb.hitend = true
		if mb.partial > 1 do return true
	}
	return false
}

// CHECK_PARTIAL
@(private)
check_partial :: #force_inline proc(s: ^Match_State) -> bool {
	if s.f.eptr >= s.mb.end_subject do return scheck_partial(s)
	return false
}

// IS_NEWLINE with NLBLOCK = mb and PSEND = mb.end_subject
is_newline_mb :: #force_inline proc(mb: ^Match_Block, p: int, utf: bool) -> bool {
	s := mb.subject
	if mb.nltype != NLTYPE_FIXED {
		return p < mb.end_subject && is_newline(s, p, mb.nltype, mb.end_subject, &mb.nllen, utf)
	}
	return p <= mb.end_subject - int(mb.nllen) && s[p] == mb.nl[0] && (mb.nllen == 1 || s[p + 1] == mb.nl[1])
}

// WAS_NEWLINE with PSSTART = 0 (start_subject)
was_newline_mb :: #force_inline proc(mb: ^Match_Block, p: int, utf: bool) -> bool {
	s := mb.subject
	if mb.nltype != NLTYPE_FIXED {
		return p > 0 && was_newline(s, p, mb.nltype, 0, &mb.nllen, utf)
	}
	n := int(mb.nllen)
	return p >= n && s[p - n] == mb.nl[0] && (mb.nllen == 1 || s[p - n + 1] == mb.nl[1])
}

// MATCH_RECURSE: a new frame after the current one, the copyable fields copied, with the
// C's heap-limit arithmetic; 0 or an error code
@(private)
push_frame :: proc(s: ^Match_State) -> int {
	md := s.md
	mb := s.mb
	N := s.F + 1
	fs := s.frame_size
	if uint(N + 1) * fs >= md.heapframes_size {
		newsize: uint
		usedsize := uint(N) * fs
		if md.heapframes_size >= ~uint(0) / 2 {
			if md.heapframes_size == ~uint(0) - 1 do return PCRE2_ERROR_NOMEMORY
			newsize = ~uint(0) - 1
		} else {
			newsize = md.heapframes_size * 2
		}
		if newsize / 1024 >= uint(mb.heap_limit) {
			old_size := md.heapframes_size / 1024
			if uint(mb.heap_limit) <= old_size do return PCRE2_ERROR_HEAPLIMIT
			max_delta := 1024 * (uint(mb.heap_limit) - old_size)
			over_bytes := md.heapframes_size % 1024
			if over_bytes != 0 do max_delta -= 1024 - over_bytes
			newsize = md.heapframes_size + max_delta
		}
		if newsize - usedsize < fs do return PCRE2_ERROR_HEAPLIMIT
		md.heapframes_size = newsize
	}
	if N >= len(s.frames) {
		// doubled, as the C doubles its frame vector: Odin's resize sets the capacity to the
		// new length (odin-findings 8), so growing a frame at a time copies the whole vector
		// on every push, quadratic in the depth
		n := max(2 * len(s.frames), N + 1)
		reserve(s.frames, n)
		reserve(s.ovs, n * s.ovlen)
		resize(s.frames, n)
		resize(s.ovs, n * s.ovlen)
	}
	src := &s.frames[s.F]
	dst := &s.frames[N]
	dst.eptr = src.eptr
	dst.start_match = src.start_match
	dst.mark = src.mark
	dst.recurse_last_used = src.recurse_last_used
	dst.current_recurse = src.current_recurse
	dst.capture_last = src.capture_last
	dst.last_group_offset = src.last_group_offset
	dst.offset_top = src.offset_top
	copy(s.ovs[N * s.ovlen:][:s.ovlen], s.ovs[s.F * s.ovlen:][:s.ovlen])
	dst.rdepth = src.rdepth + 1
	set_frame(s, N)
	return 0
}

// match(): one match attempt at start_eptr. MATCH_MATCH, MATCH_NOMATCH, a negative MATCH_xxx
// for PRUNE, SKIP and the like, or a negative PCRE2_ERROR_xxx
match :: proc(start_eptr: int, start_ecode: int, top_bracket: u16, frame_size: uint, md: ^Match_Data, mb: ^Match_Block) -> int {
	s: Match_State
	s.mb = mb
	s.md = md
	s.code = mb.code
	s.subj = mb.subject
	s.frames = &md.frames
	s.ovs = &md.ovs
	s.ovlen = 2 * int(top_bracket)
	s.frame_size = frame_size
	s.top_bracket = top_bracket
	s.assert_accept_frame = -1
	s.branch_end = -1
	s.utf = mb.poptions & PCRE2_UTF != 0
	s.ucp = mb.poptions & PCRE2_UCP != 0

	set_frame(&s, 0)

	f := s.f
	f.rdepth = 0
	f.capture_last = 0
	f.current_recurse = RECURSE_UNSET
	f.start_match = start_eptr
	f.eptr = start_eptr
	f.mark = -1
	f.offset_top = 0
	f.last_group_offset = -1
	s.group_frame_type = 0
	s.start_ecode = start_ecode

	act := Action.Next
	resume: u8 = 0
	new_frame := true
	for {
		if act == .Recurse {
			if err := push_frame(&s); err != 0 do return err
			new_frame = true
		}
		if new_frame {
			// NEW_FRAME
			new_frame = false
			f = s.f
			f.group_frame_type = s.group_frame_type
			f.ecode = s.start_ecode
			f.back_frame = 1
			if s.group_frame_type != 0 {
				f.last_group_offset = s.F
				if GF_IDMASK(s.group_frame_type) == GF_RECURSE do f.current_recurse = GF_DATAMASK(s.group_frame_type)
				s.group_frame_type = 0
			}
			count := mb.match_call_count
			mb.match_call_count += 1
			if count >= mb.match_limit do return PCRE2_ERROR_MATCHLIMIT
			if f.rdepth >= mb.match_limit_depth do return PCRE2_ERROR_DEPTHLIMIT
			resume = 0
		} else if act == .Return {
			// RETURN_SWITCH
			f = s.f
			if f.eptr > mb.last_used_ptr do mb.last_used_ptr = f.eptr
			if f.rdepth == 0 do return s.rrc
			set_frame(&s, s.F - f.back_frame)
			mb.callout_flags |= PCRE2_CALLOUT_BACKTRACK
			resume = s.f.return_id
		} else if act == .Done {
			return s.result
		} else {
			resume = 0
		}

		f = s.f
		if resume == 0 do f.op = s.code[f.ecode]
		act = dispatch(&s, f.op, resume)
	}
}

// pcre2_match: matches the compiled pattern against subject from start_offset; the number
// of pairs set in md.ovector (0 when it is too small), or PCRE2_ERROR_NOMATCH, or an error
pcre2_match :: proc(re: ^Code, subject: []u8, start_offset: uint, options_in: u32, md: ^Match_Data, mcontext_in: ^Match_Context) -> int {
	rc: int
	options := options_in
	start_bits: []u8
	anchored, firstline, startline: bool
	has_first_cu := false
	has_req_cu := false
	memchr_found_first_cu := -1
	memchr_found_first_cu2 := -1
	first_cu, first_cu2, req_cu, req_cu2: u8
	bumpalong_limit: int
	end_subject, true_end_subject: int
	start_match: int
	req_cu_ptr: int
	start_partial, match_partial: int
	utf, ucp, allow_invalid: bool
	fragment_options: u32 = 0
	frame_size: uint
	heapframes_size: uint
	mb_actual: Match_Block
	mb := &mb_actual
	length := uint(len(subject))

	if options & ~u32(PUBLIC_MATCH_OPTIONS) != 0 do return PCRE2_ERROR_BADOPTION // the C's PUBLIC_MATCH_OPTIONS

	start_match = int(start_offset)
	req_cu_ptr = start_match - 1
	true_end_subject = int(length)
	end_subject = true_end_subject
	if start_offset > length do return PCRE2_ERROR_BADOFFSET

	// (*NOTEMPTY) and (*NOTEMPTY_ATSTART) as match options
	if re.flags & PCRE2_NOTEMPTY_SET != 0 do options |= PCRE2_NOTEMPTY
	if re.flags & PCRE2_NE_ATST_SET != 0 do options |= PCRE2_NOTEMPTY_ATSTART

	utf = re.overall_options & PCRE2_UTF != 0
	allow_invalid = re.overall_options & PCRE2_MATCH_INVALID_UTF != 0
	ucp = re.overall_options & PCRE2_UCP != 0

	mb.partial = options & PCRE2_PARTIAL_HARD != 0 ? 2 : options & PCRE2_PARTIAL_SOFT != 0 ? 1 : 0
	if mb.partial != 0 && (re.overall_options | options) & PCRE2_ENDANCHORED != 0 do return PCRE2_ERROR_BADOPTION

	default_mctx := default_match_context()
	mcontext := mcontext_in
	if mcontext == nil do mcontext = &default_mctx
	if mcontext.offset_limit != UNSET && re.overall_options & PCRE2_USE_OFFSET_LIMIT == 0 do return PCRE2_ERROR_BADOFFSETLIMIT

	md.startchar = 0
	mb.subject = subject
	mb.check_subject = 0

	// the UTF check: with MATCH_INVALID_UTF, the subject is matched in valid fragments
	if utf && (options & PCRE2_NO_UTF_CHECK == 0 || allow_invalid) {
		skipped_bad_start := false
		if allow_invalid {
			for start_match < end_subject && NOT_FIRSTCU(u32(subject[start_match])) {
				start_match += 1
				skipped_bad_start = true
			}
		} else if start_match < end_subject && NOT_FIRSTCU(u32(subject[start_match])) {
			if start_offset > 0 do return PCRE2_ERROR_BADUTFOFFSET
			return PCRE2_ERROR_UTF8_ERR20
		}

		mb.check_subject = start_match
		if !skipped_bad_start {
			for i := u32(re.max_lookbehind); i > 0 && mb.check_subject > 0; i -= 1 {
				mb.check_subject -= 1
				for mb.check_subject > 0 && subject[mb.check_subject] & 0xc0 == 0x80 do mb.check_subject -= 1
			}
		}

		for {
			md.rc = valid_utf(subject, mb.check_subject, length - uint(mb.check_subject), &md.startchar)
			if md.rc == 0 do break
			md.startchar += uint(mb.check_subject)
			if !allow_invalid || md.rc > 0 do return md.rc
			end_subject = int(md.startchar)
			if end_subject < start_match {
				mb.check_subject = end_subject + 1
				for mb.check_subject < start_match && NOT_FIRSTCU(u32(subject[mb.check_subject])) do mb.check_subject += 1
				end_subject = true_end_subject
			} else {
				fragment_options = PCRE2_NOTEOL
				break
			}
		}
	}

	anchored = (re.overall_options | options) & PCRE2_ANCHORED != 0
	firstline = !anchored && re.overall_options & PCRE2_FIRSTLINE != 0
	startline = re.flags & PCRE2_STARTLINE != 0
	bumpalong_limit = mcontext.offset_limit == UNSET ? true_end_subject : int(mcontext.offset_limit)

	mb.callout_flags = 0
	mb.start_offset = start_offset
	mb.end_subject = end_subject
	mb.true_end_subject = true_end_subject
	mb.hasthen = re.flags & PCRE2_HASTHEN != 0
	mb.allowemptypartial = re.max_lookbehind > 0 || re.flags & PCRE2_MATCH_EMPTY != 0
	mb.poptions = re.overall_options
	mb.ignore_skip_arg = 0
	mb.mark = -1
	mb.nomatch_mark = -1
	mb.name_table = re.block
	mb.name_count = re.name_count
	mb.name_entry_size = re.name_entry_size
	mb.code = re.code
	mb.bsr_convention = re.bsr_convention
	mb.nltype = NLTYPE_FIXED
	switch u32(re.newline_convention) {
	case PCRE2_NEWLINE_CR:
		mb.nllen = 1
		mb.nl[0] = CHAR_CR
	case PCRE2_NEWLINE_LF:
		mb.nllen = 1
		mb.nl[0] = CHAR_NL
	case PCRE2_NEWLINE_NUL:
		mb.nllen = 1
		mb.nl[0] = CHAR_NUL
	case PCRE2_NEWLINE_CRLF:
		mb.nllen = 2
		mb.nl[0] = CHAR_CR
		mb.nl[1] = CHAR_NL
	case PCRE2_NEWLINE_ANY:
		mb.nltype = NLTYPE_ANY
	case PCRE2_NEWLINE_ANYCRLF:
		mb.nltype = NLTYPE_ANYCRLF
	case:
		return PCRE2_ERROR_INTERNAL
	}

	frame_size = (HEAPFRAME_OVECTOR_OFFSET + uint(re.top_bracket) * 2 * size_of(uint) + HEAPFRAME_ALIGNMENT - 1) & ~uint(HEAPFRAME_ALIGNMENT - 1)

	mb.heap_limit = mcontext.heap_limit < re.limit_heap ? mcontext.heap_limit : re.limit_heap
	mb.match_limit = mcontext.match_limit < re.limit_match ? mcontext.match_limit : re.limit_match
	mb.match_limit_depth = mcontext.depth_limit < re.limit_depth ? mcontext.depth_limit : re.limit_depth

	heapframes_size = frame_size * 10
	if heapframes_size < START_FRAMES_SIZE do heapframes_size = START_FRAMES_SIZE
	if heapframes_size / 1024 > uint(mb.heap_limit) {
		max_size := 1024 * uint(mb.heap_limit)
		if max_size < frame_size do return PCRE2_ERROR_HEAPLIMIT
		heapframes_size = max_size
	}
	if md.heapframes_size < heapframes_size do md.heapframes_size = heapframes_size

	// the first frame's ovector is set to PCRE2_UNSET once per call (the C's memset of 0xff),
	// not for each start position
	ovlen := 2 * int(re.top_bracket)
	if len(md.frames) < 1 do resize(&md.frames, 1)
	if len(md.ovs) < ovlen do resize(&md.ovs, ovlen)
	for &v in md.ovs[:ovlen] do v = UNSET

	mb.lcc = re.tables[lcc_offset:]
	mb.fcc = re.tables[fcc_offset:]
	mb.ctypes = re.tables[ctypes_offset:]

	if re.flags & PCRE2_FIRSTSET != 0 {
		has_first_cu = true
		first_cu = u8(re.first_codeunit)
		first_cu2 = first_cu
		if re.flags & PCRE2_FIRSTCASELESS != 0 {
			first_cu2 = mb.fcc[first_cu]
			if first_cu > 127 && ucp && !utf do first_cu2 = u8(ucd_othercase(u32(first_cu)))
		}
	} else if !startline && re.flags & PCRE2_FIRSTMAPSET != 0 {
		start_bits = re.start_bitmap[:]
	}

	if re.flags & PCRE2_LASTSET != 0 {
		has_req_cu = true
		req_cu = u8(re.last_codeunit)
		req_cu2 = req_cu
		if re.flags & PCRE2_LASTCASELESS != 0 {
			req_cu2 = mb.fcc[req_cu]
			if req_cu > 127 && ucp && !utf do req_cu2 = u8(ucd_othercase(u32(req_cu)))
		}
	}

	fragment_restart: for {
		start_partial = -1
		match_partial = -1
		mb.hitend = false
		memchr_found_first_cu = -1
		memchr_found_first_cu2 = -1

		endloop: for {
			new_start_match: int

			if re.overall_options & PCRE2_NO_START_OPTIMIZE == 0 {
				if firstline {
					t := start_match
					if utf {
						for t < end_subject && !is_newline_mb(mb, t, utf) {
							t += 1
							for t < end_subject && subject[t] & 0xc0 == 0x80 do t += 1
						}
					} else {
						for t < end_subject && !is_newline_mb(mb, t, utf) do t += 1
					}
					end_subject = t
				}

				if anchored {
					if has_first_cu || start_bits != nil {
						ok := start_match < end_subject
						if ok {
							c := subject[start_match]
							ok = has_first_cu && (c == first_cu || c == first_cu2)
							if !ok && start_bits != nil do ok = start_bits[c / 8] & (1 << (c & 7)) != 0
						}
						if !ok {
							rc = MATCH_NOMATCH
							break endloop
						}
					}
				} else {
					if has_first_cu {
						if first_cu != first_cu2 {
							pp1 := -1
							pp2 := -1
							if memchr_found_first_cu < 0 || start_match > memchr_found_first_cu {
								pp1 = memchr(subject, start_match, end_subject, first_cu)
								memchr_found_first_cu = pp1 < 0 ? end_subject : pp1
							} else {
								pp1 = memchr_found_first_cu == end_subject ? -1 : memchr_found_first_cu
							}
							if memchr_found_first_cu2 < 0 || start_match > memchr_found_first_cu2 {
								pp2 = memchr(subject, start_match, end_subject, first_cu2)
								memchr_found_first_cu2 = pp2 < 0 ? end_subject : pp2
							} else {
								pp2 = memchr_found_first_cu2 == end_subject ? -1 : memchr_found_first_cu2
							}
							if pp1 < 0 {
								start_match = pp2 < 0 ? end_subject : pp2
							} else {
								start_match = (pp2 < 0 || pp1 < pp2) ? pp1 : pp2
							}
						} else {
							start_match = memchr(subject, start_match, end_subject, first_cu)
							if start_match < 0 do start_match = end_subject
						}
						if mb.partial == 0 && start_match >= mb.end_subject {
							rc = MATCH_NOMATCH
							break endloop
						}
					} else if startline {
						if start_match > int(start_offset) {
							if utf {
								for start_match < end_subject && !was_newline_mb(mb, start_match, utf) {
									start_match += 1
									for start_match < end_subject && subject[start_match] & 0xc0 == 0x80 do start_match += 1
								}
							} else {
								for start_match < end_subject && !was_newline_mb(mb, start_match, utf) do start_match += 1
							}
							if subject[start_match - 1] == CHAR_CR && (mb.nltype == NLTYPE_ANY || mb.nltype == NLTYPE_ANYCRLF) &&
							   start_match < end_subject && subject[start_match] == CHAR_NL {
								start_match += 1
							}
						}
					} else if start_bits != nil {
						for start_match < end_subject {
							c := subject[start_match]
							if start_bits[c / 8] & (1 << (c & 7)) != 0 do break
							start_match += 1
						}
						if mb.partial == 0 && start_match >= mb.end_subject {
							rc = MATCH_NOMATCH
							break endloop
						}
					}
				}

				end_subject = mb.end_subject

				if mb.partial == 0 {
					if end_subject - start_match < int(re.minlength) {
						rc = MATCH_NOMATCH
						break endloop
					}
					p := start_match + (has_first_cu ? 1 : 0)
					if has_req_cu && p > req_cu_ptr {
						check_length := uint(end_subject - start_match)
						if check_length < REQ_CU_MAX || (!anchored && check_length < REQ_CU_MAX * 1000) {
							if req_cu != req_cu2 {
								pp := p
								p = memchr(subject, pp, end_subject, req_cu)
								if p < 0 {
									p = memchr(subject, pp, end_subject, req_cu2)
									if p < 0 do p = end_subject
								}
							} else {
								p = memchr(subject, p, end_subject, req_cu)
								if p < 0 do p = end_subject
							}
							if p >= end_subject {
								rc = MATCH_NOMATCH
								break endloop
							}
							req_cu_ptr = p
						}
					}
				}
			}

			if start_match > bumpalong_limit {
				rc = MATCH_NOMATCH
				break endloop
			}

			mb.callout_flags |= PCRE2_CALLOUT_STARTMATCH
			mb.start_used_ptr = start_match
			mb.last_used_ptr = start_match
			mb.moptions = options | fragment_options
			mb.match_call_count = 0
			mb.end_offset_top = 0
			mb.skip_arg_count = 0

			rc = match(start_match, 0, re.top_bracket, frame_size, md, mb)

			if mb.hitend && start_partial < 0 {
				start_partial = mb.start_used_ptr
				match_partial = start_match
			}

			switch rc {
			case MATCH_SKIP_ARG:
				new_start_match = start_match
				mb.ignore_skip_arg = mb.skip_arg_count
			case MATCH_SKIP, MATCH_NOMATCH, MATCH_PRUNE, MATCH_THEN:
				if rc == MATCH_SKIP && mb.verb_skip_ptr > start_match {
					new_start_match = mb.verb_skip_ptr
					break
				}
				mb.ignore_skip_arg = 0
				new_start_match = start_match + 1
				if utf {
					for new_start_match < end_subject && subject[new_start_match] & 0xc0 == 0x80 do new_start_match += 1
				}
			case MATCH_COMMIT:
				rc = MATCH_NOMATCH
				break endloop
			case:
				break endloop
			}

			rc = MATCH_NOMATCH

			if firstline && is_newline_mb(mb, start_match, utf) do break endloop

			start_match = new_start_match
			if anchored || start_match > end_subject do break endloop

			if start_match > int(start_offset) && subject[start_match - 1] == CHAR_CR && start_match < end_subject &&
			   subject[start_match] == CHAR_NL && re.flags & PCRE2_HASCRORLF == 0 &&
			   (mb.nltype == NLTYPE_ANY || mb.nltype == NLTYPE_ANYCRLF || mb.nllen == 2) {
				start_match += 1
			}

			mb.mark = -1
		}

		// ENDLOOP: with invalid UTF, try the next valid fragment
		if utf && end_subject != true_end_subject && (rc == MATCH_NOMATCH || rc == PCRE2_ERROR_PARTIAL) {
			for {
				start_match = end_subject + 1
				for start_match < true_end_subject && NOT_FIRSTCU(u32(subject[start_match])) do start_match += 1
				if start_match >= true_end_subject {
					rc = MATCH_NOMATCH
					match_partial = -1
					break
				}
				mb.check_subject = start_match
				rc = valid_utf(subject, start_match, length - uint(start_match), &md.startchar)
				if rc == 0 {
					end_subject = true_end_subject
					mb.end_subject = end_subject
					fragment_options = PCRE2_NOTBOL
					continue fragment_restart
				} else if rc < 0 {
					end_subject = start_match + int(md.startchar)
					mb.end_subject = end_subject
					if end_subject > start_match {
						fragment_options = PCRE2_NOTBOL | PCRE2_NOTEOL
						continue fragment_restart
					}
				}
			}
		}
		break
	}

	md.mark = mb.mark

	if rc == MATCH_MATCH {
		md.rc = int(mb.end_offset_top) >= 2 * int(md.oveccount) ? 0 : int(mb.end_offset_top) / 2 + 1
		md.subject_length = length
		md.startchar = uint(start_match)
		md.leftchar = uint(mb.start_used_ptr)
		md.rightchar = uint(mb.last_used_ptr > mb.end_match_ptr ? mb.last_used_ptr : mb.end_match_ptr)
		return md.rc
	}

	md.mark = mb.nomatch_mark
	if rc != MATCH_NOMATCH && rc != PCRE2_ERROR_PARTIAL {
		md.rc = rc
	} else if match_partial >= 0 {
		md.subject_length = length
		md.ovector[0] = uint(match_partial)
		md.ovector[1] = uint(end_subject)
		md.startchar = uint(match_partial)
		md.leftchar = uint(start_partial)
		md.rightchar = uint(end_subject)
		md.rc = PCRE2_ERROR_PARTIAL
	} else {
		md.rc = PCRE2_ERROR_NOMATCH
	}
	return md.rc
}

// memchr over s[from:to]: the index of the first c, or -1. A scalar loop for now; the
// SIMD search goes in NVOL (D1)
memchr :: proc(s: []u8, from, to: int, c: u8) -> int {
	for i in from ..< to {
		if s[i] == c do return i
	}
	return -1
}
