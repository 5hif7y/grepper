// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
package grepper

import "base:intrinsics"
import "core:strings"
import "core:sys/info"

// -h, --help, -V, --version and --generate: ripgrep 14.1.1's texts (crates/core/flags/doc and
// complete), generated into doc_text.odin by tools/gen_docs.py with grepper's name, home page
// and author in ripgrep's places (docs/PARITY.md D3).

// the revision a build may name: odin build ... -define:GREPPER_REV=abc1234 (rg prints its git
// revision when it was built from a checkout)
GREPPER_REV :: #config(GREPPER_REV, "")

// version.rs's generate_short, without the program name: the version and the revision
version_text :: proc() -> string {
	if GREPPER_REV == "" { return VERSION }
	return strings.concatenate({VERSION, " (rev ", GREPPER_REV, ")"}, context.temp_allocator)
}

// -V
version_short :: proc() -> string {
	return strings.concatenate({"grepper ", version_text(), "\n"}, context.temp_allocator)
}

// --version (version.rs's generate_long): the features built in, the SIMD the build was
// compiled for and the SIMD found at run time (the same three x86-64 levels ripgrep reports;
// NEON on aarch64), then the PCRE2 line
version_long :: proc() -> string {
	b: strings.Builder
	strings.builder_init(&b, context.temp_allocator)
	strings.write_string(&b, "grepper ")
	strings.write_string(&b, version_text())
	strings.write_string(&b, "\n\nfeatures:+pcre2\n")
	sign :: proc(x: bool) -> string { return "+" if x else "-" }
	when ODIN_ARCH == .amd64 {
		strings.write_string(&b, "simd(compile):")
		strings.write_string(&b, strings.concatenate({sign(intrinsics.has_target_feature("sse2")), "SSE2,", sign(intrinsics.has_target_feature("ssse3")), "SSSE3,", sign(intrinsics.has_target_feature("avx2")), "AVX2"}, context.temp_allocator))
		f := info.cpu_features()
		strings.write_string(&b, "\nsimd(runtime):")
		strings.write_string(&b, strings.concatenate({sign(.sse2 in f), "SSE2,", sign(.ssse3 in f), "SSSE3,", sign(.avx2 in f), "AVX2"}, context.temp_allocator))
	} else when ODIN_ARCH == .arm64 {
		strings.write_string(&b, "simd(compile):+NEON\nsimd(runtime):+NEON")
	} else {
		strings.write_string(&b, "simd(compile):\nsimd(runtime):")
	}
	strings.write_string(&b, "\n\n")
	strings.write_string(&b, pcre2_version_text())
	return strings.to_string(b)
}

// a text as ripgrep prints it: the version in its place, and on other systems than Windows
// without the CRs the official Windows release prints after its template lines
doc_text :: proc(text: string) -> string {
	t, _ := strings.replace_all(text, DOC_VERSION_MARK, version_text(), context.temp_allocator)
	when ODIN_OS != .Windows {
		t, _ = strings.replace_all(t, "\r", "", context.temp_allocator)
	}
	return t
}
