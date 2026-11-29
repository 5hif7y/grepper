// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
//
// The Odin side of the PCRE2 oracle (../oracle.c): the same requests on stdin, answered by
// grepper's port (src/pcre2), so tests/pcre2_compare.py can diff the two line by line.
// Build: odin build tools/pcre2_oracle/dump -out:build/pcre2_dump.exe
package pcre2_dump

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import pcre2 "../../../src/pcre2"

unhex :: proc(s: string) -> []u8 {
	if s == "-" do return nil
	out := make([]u8, len(s) / 2)
	for i in 0 ..< len(out) {
		v, _ := strconv.parse_uint(s[2 * i:2 * i + 2], 16)
		out[i] = u8(v)
	}
	return out
}

puthex :: proc(b: ^strings.Builder, p: []u8) {
	if len(p) == 0 {
		strings.write_string(b, "-")
		return
	}
	for c in p do fmt.sbprintf(b, "%02x", c)
}

compile :: proc(tok: []string, b: ^strings.Builder) -> ^pcre2.Code {
	options, _ := strconv.parse_uint(tok[1], 16)
	extra, _ := strconv.parse_uint(tok[2], 16)
	pat := unhex(tok[3])
	ctx := pcre2.default_compile_context()
	ctx.extra_options = u32(extra)
	if u32(options) & 0x80000000 != 0 do ctx.newline_convention = pcre2.PCRE2_NEWLINE_ANYCRLF
	opts := u32(options) & ~u32(0x80000000)
	re, err, off := pcre2.compile(pat, opts, &ctx)
	if re == nil {
		fmt.sbprintf(b, "E %d %d ", err, off)
		puthex(b, transmute([]u8)pcre2.get_error_message(err))
		strings.write_string(b, "\n")
	}
	return re
}

show :: proc(re: ^pcre2.Code, b: ^strings.Builder) {
	fmt.sbprintf(b, "K %x %x %x %x %x %x %x %x %x %d %d %d %d %d %d %d %d ",
		re.compile_options, re.overall_options, re.extra_options, re.flags, re.limit_heap, re.limit_match,
		re.limit_depth, re.first_codeunit, re.last_codeunit, re.bsr_convention, re.newline_convention,
		re.max_lookbehind, re.minlength, re.top_bracket, re.top_backref, re.name_entry_size, re.name_count)
	puthex(b, re.start_bitmap[:])
	strings.write_string(b, " ")
	names := int(re.name_entry_size) * int(re.name_count)
	puthex(b, re.block[:names])
	strings.write_string(b, " ")
	used := int(re.blocksize) - pcre2.SIZEOF_REAL_CODE - names
	puthex(b, re.block[names:names + used])
	strings.write_string(b, "\n")
}

// M: the interpreter's answer (the jit field is ignored: there is no JIT)
match :: proc(re: ^pcre2.Code, tok: []string, b: ^strings.Builder) {
	subj := unhex(tok[4])
	start, _ := strconv.parse_uint(tok[5], 10)
	mopts, _ := strconv.parse_uint(tok[6], 16)
	md := pcre2.match_data_create_from_pattern(re)
	defer pcre2.match_data_free(md)
	rc := pcre2.pcre2_match(re, subj, uint(start), u32(mopts), md, nil)
	if rc == pcre2.PCRE2_ERROR_NOMATCH {
		strings.write_string(b, "N\n")
	} else if rc < 0 {
		fmt.sbprintf(b, "X %d ", rc)
		puthex(b, transmute([]u8)pcre2.get_error_message(rc))
		strings.write_string(b, "\n")
	} else {
		fmt.sbprintf(b, "R %d", rc)
		for i in 0 ..< int(md.oveccount) {
			if md.ovector[2 * i] == pcre2.UNSET {
				strings.write_string(b, " -1 -1")
			} else {
				fmt.sbprintf(b, " %d %d", md.ovector[2 * i], md.ovector[2 * i + 1])
			}
		}
		strings.write_string(b, "\n")
	}
}

main :: proc() {
	// the whole batch of requests at once (the driver closes stdin)
	data, rerr := os.read_entire_file_from_file(os.stdin, context.allocator)
	if rerr != nil do os.exit(2)
	b := strings.builder_make()
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		tok := strings.fields(strings.trim_right(line, "\r"))
		if len(tok) == 0 do continue
		strings.builder_reset(&b)
		if tok[0] == "C" && len(tok) == 4 {
			re := compile(tok, &b)
			if re != nil {
				show(re, &b)
				pcre2.code_free(re)
			}
		} else if tok[0] == "M" && len(tok) == 8 {
			re := compile(tok, &b)
			if re != nil {
				match(re, tok, &b)
				pcre2.code_free(re)
			}
		} else {
			strings.write_string(&b, "? bad request\n")
		}
		os.write_string(os.stdout, strings.to_string(b))
	}
}
