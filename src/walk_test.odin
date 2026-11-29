// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
package grepper

import "core:math/rand"
import "core:testing"

// docs/DEBT.md M1: path_less reads the components in place; it must order paths exactly as
// comparing the arrays of path_components did (the comparison --sortr path used before)
@(private="file")
path_less_arrays :: proc(a, b: string) -> bool {
	ac := path_components(a, context.temp_allocator)
	bc := path_components(b, context.temp_allocator)
	for i in 0 ..< min(len(ac), len(bc)) {
		if ac[i] != bc[i] { return ac[i] < bc[i] }
	}
	return len(ac) < len(bc)
}

@(private="file")
random_path :: proc(r: ^rand.Generator, buf: []u8) -> string {
	// separators of both kinds, dots, and a few letters, so runs, leading "." and ".." and
	// prefixes of one another all come up
	ALPHABET := "//\\\\..ab"
	n := rand.int_max(len(buf), r^)
	for i in 0 ..< n { buf[i] = ALPHABET[rand.int_max(len(ALPHABET), r^)] }
	return string(buf[:n])
}

@(test)
test_path_less_matches_components :: proc(t: ^testing.T) {
	r := rand.create(20261129)
	g := rand.default_random_generator(&r)
	ba, bb: [10]u8
	for _ in 0 ..< 200_000 {
		a := random_path(&g, ba[:])
		b := random_path(&g, bb[:])
		want := path_less_arrays(a, b)
		got := path_less(a, b)
		if got != want {
			testing.expectf(t, false, "path_less(%q, %q) = %v, components say %v", a, b, got, want)
			return
		}
		// the components themselves, in order
		it := Component_Iter{p = a, first = true}
		for c in path_components(a, context.temp_allocator) {
			got_c, ok := component_next(&it)
			if !ok || got_c != c {
				testing.expectf(t, false, "components of %q: %q, want %q", a, got_c, c)
				return
			}
		}
		if extra, more := component_next(&it); more {
			testing.expectf(t, false, "components of %q: extra %q", a, extra)
			return
		}
		free_all(context.temp_allocator)
	}
}
