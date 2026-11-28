// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
package grepper

import "core:slice"
import "core:thread"

// --regex-size-limit (grep-regex's size_limit, 100 MiB by default): regex-automata 0.4.7's
// meta engine builds its forward NFA (captures) and its reverse NFA (no captures, reversed)
// under nfa_size_limit, and the Thompson builder fails as soon as its memory_usage passes it:
// states.len() * size_of::<State>() plus each Sparse state's transitions (8 bytes each) and
// each Union's alternatives (4 bytes each). grepper's own NFA has another shape, so this file
// replays thompson::Compiler state for state (compiler.rs, literal_trie.rs, and the UTF-8
// compiler with its Utf8BoundedMap and Utf8SuffixMap, map.rs) and keeps only what the size
// check sees. The memory only grows, so exceeding the limit at the end is exceeding it at some
// point; the replay stops early once it is past.

// size_of::<builder::State>() on 64-bit targets: 32 bytes (a Vec and the tag), in the official
// Windows build of 14.1.1 and in the Linux build alike; measured on both with the threshold at
// which rg starts refusing (tests/size_limit.py: 24 would leave every limit 8 bytes per state
// short)
NFA_BUILDER_STATE_SIZE :: 32

@(private="file") TRANSITION_SIZE :: 8
@(private="file") STATE_ID_SIZE :: 4

@(private="file")
Sz_Trans :: struct { start, end: u8, next: i32 }

@(private="file")
Bounded_Entry :: struct { version: u16, off, n: i32, val: i32 }   // the key: key_pool[off:off + n]

@(private="file")
Suffix_Entry :: struct { version: u16, from: i32, start, end: u8, val: i32 }

@(private="file")
Sz_Node :: struct {
	trans:    [dynamic]Sz_Trans,
	has_last: bool,
	last:     Utf8_Range,
}

@(private="file")
Sz :: struct {
	union_state:    [dynamic]bool,   // a Union or UnionReverse: patching it adds an alternative
	memory_states:  int,
	limit:          int,
	exceeded:       bool,
	reverse:        bool,
	captures:       bool,
	bounded:        []Bounded_Entry, // Utf8BoundedMap (10,000), allocated at its first clear
	bounded_ver:    u16,
	suffix:         []Suffix_Entry,  // Utf8SuffixMap (1,000)
	suffix_ver:     u16,
	uncompiled:     [dynamic]Sz_Node,  // the first nu are the Utf8Compiler's stack; the rest keep
	nu:             int,               // their arrays for reuse
	target:         i32,
	key_pool:       [dynamic]Sz_Trans, // every key stored in bounded, never freed during a compile
	seqs:           map[rawptr][]Utf8_Sequence, // each class's UTF-8 sequences, computed once
	// the upper bound (see nfa_pair_exceeds_size_limit): each Unicode class costs what it
	// costs with every cache lookup missing, computed once per class (no_reuse) and added in
	// bulk (extra_states, beyond the two ids the class hands out)
	upper:          bool,
	no_reuse:       bool,
	extra_states:   int,
	class_cost:     map[rawptr][2]int,
}

@(private="file")
Sz_Ref :: struct { start, end: i32 }

@(private="file")
sz_check :: proc(z: ^Sz) {
	if (len(z.union_state) + z.extra_states) * NFA_BUILDER_STATE_SIZE + z.memory_states > z.limit { z.exceeded = true }
}

@(private="file")
sz_add :: proc(z: ^Sz, is_union := false, mem := 0) -> i32 {
	id := i32(len(z.union_state))
	append(&z.union_state, is_union)
	z.memory_states += mem
	sz_check(z)
	return id
}

@(private="file")
sz_patch :: proc(z: ^Sz, from, to: i32) {
	if z.union_state[from] {
		z.memory_states += STATE_ID_SIZE
		sz_check(z)
	}
}

// whether compiling h, forward with capture states or reversed without, takes the Thompson
// builder past limit bytes
nfa_exceeds_size_limit :: proc(h: ^Hir, limit: int, reverse: bool, upper := false) -> bool {
	z := Sz{limit = limit, reverse = reverse, captures = !reverse, upper = upper}
	defer {
		delete(z.union_state)
		delete(z.bounded)
		delete(z.suffix)
		for n in z.uncompiled { delete(n.trans) }
		delete(z.uncompiled)
		delete(z.key_pool)
		for _, v in z.seqs { delete(v) }
		delete(z.seqs)
		delete(z.class_cost)
	}
	sz_compile(&z, h)
	return z.exceeded
}

// Core::new's two NFAs, forward and reverse: either past the limit fails the build. First an
// upper bound: a Unicode class compiled with every cache lookup missing costs the same wherever
// it sits (the UTF-8 compiler's pops and pushes follow the byte ranges, not the state ids), so
// it is computed once per class; caches only ever save states, so a bound within the limit
// settles it. Only past it is the exact replay run, the two directions on two threads. The
// exact replay alone cost \w{200} 10-19 ms of start-up (157-165 ms, rg 147); the bound, a
// copy of each class's cost.
nfa_pair_exceeds_size_limit :: proc(h: ^Hir, limit: int) -> bool {
	fwd_over := nfa_exceeds_size_limit(h, limit, false, upper = true)
	rev_over := nfa_exceeds_size_limit(h, limit, true, upper = true)
	if !fwd_over && !rev_over { return false }
	Job :: struct { h: ^Hir, limit: int, exceeded: bool }
	job := Job{h = h, limit = limit}
	t: ^thread.Thread
	if rev_over {
		t = thread.create_and_start_with_poly_data(&job, proc(j: ^Job) {
			j.exceeded = nfa_exceeds_size_limit(j.h, j.limit, true)
		})
	}
	fwd := fwd_over && nfa_exceeds_size_limit(h, limit, false)
	if t != nil {
		thread.join(t)
		thread.destroy(t)
	}
	return fwd || job.exceeded
}

// Compiler::compile for one pattern
@(private="file")
sz_compile :: proc(z: ^Sz, h: ^Hir) {
	all_anchored := look_set_contains(h.props.look_set_suffix, .End) if z.reverse else look_set_contains(h.props.look_set_prefix, .Start)
	prefix: Sz_Ref
	if all_anchored {
		e := sz_add(z)
		prefix = {e, e}
	} else {
		// c_at_least(&Hir::dot(AnyByte), false, 0): a class of one range, minimum length 1
		u := sz_add(z, true)
		end := sz_add(z)
		s := sz_add(z, false, TRANSITION_SIZE)
		sz_patch(z, u, s)
		sz_patch(z, end, u)
		prefix = {u, u}
	}
	if z.exceeded { return }
	one := sz_cap(z, h)
	m := sz_add(z)
	sz_patch(z, one.end, m)
	sz_patch(z, prefix.end, one.start)
}

@(private="file")
sz_cap :: proc(z: ^Sz, h: ^Hir) -> Sz_Ref {
	if !z.captures { return sz_c(z, h) }
	start := sz_add(z)
	inner := sz_c(z, h)
	end := sz_add(z)
	sz_patch(z, start, inner.start)
	sz_patch(z, inner.end, end)
	return {start, end}
}

@(private="file")
sz_c :: proc(z: ^Sz, h: ^Hir) -> Sz_Ref {
	if z.exceeded { return {0, 0} }
	switch h.kind {
	case .Empty:
		e := sz_add(z)
		return {e, e}
	case .Literal:
		r := Sz_Ref{-1, -1}
		for k in 0 ..< len(h.lit) {
			id := sz_add(z)
			if r.start < 0 { r.start = id } else { sz_patch(z, r.end, id) }
			r.end = id
		}
		if r.start < 0 {
			e := sz_add(z)
			return {e, e}
		}
		return r
	case .Class:
		return sz_class(z, h.class)
	case .Look:
		id := sz_add(z)
		return {id, id}
	case .Repetition:
		return sz_repetition(z, h)
	case .Capture:
		return sz_cap(z, h.sub)
	case .Concat:
		if len(h.subs) == 0 {
			e := sz_add(z)
			return {e, e}
		}
		n := len(h.subs)
		at :: proc(z: ^Sz, h: ^Hir, k: int) -> ^Hir { return h.subs[len(h.subs) - 1 - k] if z.reverse else h.subs[k] }
		r := sz_c(z, at(z, h, 0))
		for k in 1 ..< n {
			x := sz_c(z, at(z, h, k))
			sz_patch(z, r.end, x.start)
			r.end = x.end
		}
		return r
	case .Alternation:
		return sz_alt_slice(z, h.subs[:])
	}
	return {}
}

// c_alt_slice: an alternation of two literals or more, every branch a literal, is a trie
@(private="file")
sz_alt_slice :: proc(z: ^Sz, subs: []^Hir) -> Sz_Ref {
	literal_count := 0
	for s in subs { if s.kind == .Literal { literal_count += 1 } }
	if literal_count <= 1 || literal_count < len(subs) { return sz_alt_iter(z, subs) }
	return sz_literal_trie(z, subs)
}

@(private="file")
sz_alt_iter :: proc(z: ^Sz, subs: []^Hir) -> Sz_Ref {
	if len(subs) == 0 {
		f := sz_add(z)
		return {f, f}
	}
	first := sz_c(z, subs[0])
	if len(subs) == 1 { return first }
	second := sz_c(z, subs[1])
	u := sz_add(z, true)
	end := sz_add(z)
	sz_patch(z, u, first.start); sz_patch(z, first.end, end)
	sz_patch(z, u, second.start); sz_patch(z, second.end, end)
	for s in subs[2:] {
		x := sz_c(z, s)
		sz_patch(z, u, x.start)
		sz_patch(z, x.end, end)
	}
	return {u, end}
}

@(private="file")
sz_repetition :: proc(z: ^Sz, h: ^Hir) -> Sz_Ref {
	mx, bounded := h.max.?
	switch {
	case h.min == 0 && bounded && mx == 1:
		u := sz_add(z, true)
		x := sz_c(z, h.sub)
		e := sz_add(z)
		sz_patch(z, u, x.start); sz_patch(z, u, e); sz_patch(z, x.end, e)
		return {u, e}
	case !bounded:
		return sz_at_least(z, h.sub, h.min)
	case h.min == mx:
		return sz_exactly(z, h.sub, h.min)
	}
	// c_bounded
	prefix := sz_exactly(z, h.sub, h.min)
	empty := sz_add(z)
	prev_end := prefix.end
	for _ in h.min ..< mx {
		if z.exceeded { break }
		u := sz_add(z, true)
		x := sz_c(z, h.sub)
		sz_patch(z, prev_end, u); sz_patch(z, u, x.start); sz_patch(z, u, empty)
		prev_end = x.end
	}
	sz_patch(z, prev_end, empty)
	return {prefix.start, empty}
}

@(private="file")
sz_exactly :: proc(z: ^Sz, sub: ^Hir, n: u32) -> Sz_Ref {
	if n == 0 {
		e := sz_add(z)
		return {e, e}
	}
	r := sz_c(z, sub)
	for _ in 1 ..< n {
		if z.exceeded { break }
		x := sz_c(z, sub)
		sz_patch(z, r.end, x.start)
		r.end = x.end
	}
	return r
}

@(private="file")
sz_at_least :: proc(z: ^Sz, sub: ^Hir, n: u32) -> Sz_Ref {
	if n == 0 {
		if l, ok := sub.props.minimum_len.?; ok && l > 0 {
			u := sz_add(z, true)
			x := sz_c(z, sub)
			sz_patch(z, u, x.start); sz_patch(z, x.end, u)
			return {u, u}
		}
		x := sz_c(z, sub)
		plus := sz_add(z, true)
		sz_patch(z, x.end, plus); sz_patch(z, plus, x.start)
		q := sz_add(z, true)
		e := sz_add(z)
		sz_patch(z, q, x.start); sz_patch(z, q, e); sz_patch(z, plus, e)
		return {q, e}
	} else if n == 1 {
		x := sz_c(z, sub)
		u := sz_add(z, true)
		sz_patch(z, x.end, u); sz_patch(z, u, x.start)
		return {x.start, u}
	}
	prefix := sz_exactly(z, sub, n - 1)
	last := sz_c(z, sub)
	u := sz_add(z, true)
	sz_patch(z, prefix.end, last.start); sz_patch(z, last.end, u); sz_patch(z, u, last.start)
	return {prefix.start, u}
}

// c_byte_class and c_unicode_class
@(private="file")
sz_class :: proc(z: ^Sz, cls: Hir_Class) -> Sz_Ref {
	if !cls.unicode || class_is_ascii(cls) {
		end := sz_add(z)
		return {sz_add(z, false, len(cls.ranges) * TRANSITION_SIZE), end}
	}
	if z.upper {
		key := rawptr(raw_data(cls.ranges))
		cost, ok := z.class_cost[key]
		if !ok {
			scratch := Sz{limit = max(int), reverse = z.reverse, no_reuse = true}
			sz_class(&scratch, cls)
			cost = {len(scratch.union_state), scratch.memory_states}
			delete(scratch.union_state)
			delete(scratch.bounded)
			delete(scratch.suffix)
			for n in scratch.uncompiled { delete(n.trans) }
			delete(scratch.uncompiled)
			delete(scratch.key_pool)
			for _, v in scratch.seqs { delete(v) }
			delete(scratch.seqs)
			z.class_cost[key] = cost
		}
		// the two ids handed out: a Union start (reverse) or a Sparse one, and an Empty end;
		// nothing outside patches from the start, and the Union's own alternatives are in cost
		start := sz_add(z)
		end := sz_add(z)
		z.extra_states += cost[0] - 2
		z.memory_states += cost[1]
		sz_check(z)
		return {start, end}
	}
	if z.reverse { return sz_class_reverse_with_suffix(z, cls) }
	// Utf8Compiler::new: the target, then the map cleared and the root node pushed
	z.target = sz_add(z)
	bounded_clear(z)
	z.nu = 0
	push_node(z, false, {})
	for &q in class_seqs(z, cls) {
		if z.exceeded { return {0, 0} }
		utf8c_add(z, q.ranges[:q.n])
	}
	// finish
	utf8c_compile_from(z, 0)
	z.nu -= 1
	start := utf8c_compile(z, z.uncompiled[0].trans[:])
	return {start, z.target}
}

// the class's sequences, Utf8Sequences over each range in order
@(private="file")
class_seqs :: proc(z: ^Sz, cls: Hir_Class) -> []Utf8_Sequence {
	key := rawptr(raw_data(cls.ranges))
	if q, ok := z.seqs[key]; ok { return q }
	out: [dynamic]Utf8_Sequence
	for r in cls.ranges { utf8_sequences(r.lo, r.hi, &out) }
	z.seqs[key] = out[:]
	return out[:]
}

@(private="file")
push_node :: proc(z: ^Sz, has_last: bool, last: Utf8_Range) {
	if z.nu == len(z.uncompiled) { append(&z.uncompiled, Sz_Node{}) }
	n := &z.uncompiled[z.nu]
	clear(&n.trans)
	n.has_last, n.last = has_last, last
	z.nu += 1
}

@(private="file")
utf8c_add :: proc(z: ^Sz, ranges: []Utf8_Range) {
	prefix_len := 0
	for r, i in ranges {
		if i >= z.nu { break }
		node := &z.uncompiled[i]
		if !node.has_last || node.last != r { break }
		prefix_len += 1
	}
	utf8c_compile_from(z, prefix_len)
	// add_suffix
	last := &z.uncompiled[z.nu - 1]
	last.has_last = true
	last.last = ranges[prefix_len]
	for r in ranges[prefix_len + 1:] { push_node(z, true, r) }
}

@(private="file")
set_last_transition :: proc(n: ^Sz_Node, next: i32) {
	if n.has_last {
		append(&n.trans, Sz_Trans{n.last.lo, n.last.hi, next})
		n.has_last = false
	}
}

@(private="file")
utf8c_compile_from :: proc(z: ^Sz, from: int) {
	next := z.target
	for from + 1 < z.nu {
		z.nu -= 1
		node := &z.uncompiled[z.nu]
		set_last_transition(node, next)
		next = utf8c_compile(z, node.trans[:])
	}
	set_last_transition(&z.uncompiled[z.nu - 1], next)
}

FNV_PRIME :: u64(1099511628211)
FNV_INIT :: u64(14695981039346656037)

// Utf8Compiler::compile: a node already compiled (the same transitions, found in its hash's
// slot of the current version) is reused, otherwise a Sparse state is added
@(private="file")
utf8c_compile :: proc(z: ^Sz, node: []Sz_Trans) -> i32 {
	h := FNV_INIT
	for t in node {
		h = (h ~ u64(t.start)) * FNV_PRIME
		h = (h ~ u64(t.end)) * FNV_PRIME
		h = (h ~ u64(u32(t.next))) * FNV_PRIME
	}
	slot := int(h % u64(len(z.bounded)))
	e := &z.bounded[slot]
	if !z.no_reuse && e.version == z.bounded_ver && int(e.n) == len(node) && slice.equal(z.key_pool[e.off:e.off + e.n], node) {
		return e.val
	}
	id := sz_add(z, false, len(node) * TRANSITION_SIZE)
	off := i32(len(z.key_pool))
	append(&z.key_pool, ..node)
	e^ = Bounded_Entry{version = z.bounded_ver, off = off, n = i32(len(node)), val = id}
	return id
}

@(private="file")
bounded_clear :: proc(z: ^Sz) {
	if z.bounded == nil {
		z.bounded = make([]Bounded_Entry, 10_000)
		return
	}
	z.bounded_ver += 1
	if z.bounded_ver == 0 {
		for &e in z.bounded { e = {} }
	}
}

// c_unicode_class_reverse_with_suffix (shrink off, as the meta engine compiles)
@(private="file")
sz_class_reverse_with_suffix :: proc(z: ^Sz, cls: Hir_Class) -> Sz_Ref {
	if z.suffix == nil {
		z.suffix = make([]Suffix_Entry, 1000)
	} else {
		z.suffix_ver += 1
		if z.suffix_ver == 0 { for &e in z.suffix { e = {} } }
	}
	u := sz_add(z, true)
	alt_end := sz_add(z)
	for &q in class_seqs(z, cls) {
		if z.exceeded { return {u, alt_end} }
		end := alt_end
		for br in q.ranges[:q.n] {
			h := FNV_INIT
			h = (h ~ u64(u32(end))) * FNV_PRIME
			h = (h ~ u64(br.lo)) * FNV_PRIME
			h = (h ~ u64(br.hi)) * FNV_PRIME
			slot := int(h % u64(len(z.suffix)))
			e := &z.suffix[slot]
			if !z.no_reuse && e.version == z.suffix_ver && e.from == end && e.start == br.lo && e.end == br.hi {
				end = e.val
				continue
			}
			id := sz_add(z)
			sz_patch(z, id, end)
			e^ = Suffix_Entry{version = z.suffix_ver, from = end, start = br.lo, end = br.hi, val = id}
			end = id
		}
		sz_patch(z, u, end)
	}
	return {u, alt_end}
}

// LiteralTrie (forward, or reverse adding each literal from its end): the states and their
// transitions in chunks split by matches, compiled with an explicit stack
@(private="file")
Trie_T :: struct { byte: u8, next: int }

@(private="file")
Trie_State :: struct {
	trans:  [dynamic]Trie_T,
	chunks: [dynamic][2]int,
}

@(private="file")
sz_literal_trie :: proc(z: ^Sz, subs: []^Hir) -> Sz_Ref {
	states: [dynamic]Trie_State
	defer {
		for s in states { delete(s.trans); delete(s.chunks) }
		delete(states)
	}
	append(&states, Trie_State{})
	active_start :: proc(s: ^Trie_State) -> int { return s.chunks[len(s.chunks) - 1][1] if len(s.chunks) > 0 else 0 }
	for sub in subs {
		prev := 0
		for k in 0 ..< len(sub.lit) {
			b := sub.lit[len(sub.lit) - 1 - k] if z.reverse else sub.lit[k]
			st := &states[prev]
			as := active_start(st)
			active := st.trans[as:]
			i, found := slice.binary_search_by(active, b, proc(t: Trie_T, b: u8) -> slice.Ordering { return slice.cmp(t.byte, b) })
			if found {
				prev = active[i].next
				continue
			}
			next := len(states)
			append(&states, Trie_State{})
			st = &states[prev]
			inject_at(&st.trans, as + i, Trie_T{b, next})
			prev = next
		}
		// add_match
		st := &states[prev]
		if !(len(st.trans) == 0 && len(st.chunks) > 0) {
			append(&st.chunks, [2]int{active_start(st), len(st.trans)})
		}
	}
	// compile
	Frame :: struct {
		state:  int,
		chunk:  int,      // the chunk being walked (index into chunks, then the active one)
		t:      int,      // the next transition within it
		union_: int,      // the alternatives gathered (counts, the builder needs no ids)
		sparse: int,      // the transitions gathered for the current chunk
	}
	chunk_bounds :: proc(s: ^Trie_State, c: int) -> (lo, hi: int, ok: bool) {
		if c < len(s.chunks) { return s.chunks[c][0], s.chunks[c][1], true }
		if c == len(s.chunks) { return active_start(s), len(s.trans), true }
		return 0, 0, false
	}
	end := sz_add(z)
	stack: [dynamic]Frame
	defer delete(stack)
	f := Frame{state = 0}
	for {
		if z.exceeded { return {0, end} }
		s := &states[f.state]
		lo, hi, _ := chunk_bounds(s, f.chunk)
		if lo + f.t < hi {
			t := s.trans[lo + f.t]
			f.t += 1
			f.sparse += 1
			if len(states[t.next].trans) > 0 {
				append(&stack, f)
				f = Frame{state = t.next}
			}
			continue
		}
		if f.sparse > 0 {
			sz_add(z, false, f.sparse * TRANSITION_SIZE if f.sparse > 1 else 0)
			f.sparse = 0
			f.union_ += 1
		}
		if _, _, more := chunk_bounds(s, f.chunk + 1); more {
			f.union_ += 1
			f.chunk += 1
			f.t = 0
			continue
		}
		start := sz_add(z, true, f.union_ * STATE_ID_SIZE)
		if len(stack) == 0 { return {start, end} }
		f = pop(&stack)
	}
}
