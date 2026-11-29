// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
package grepper

import "core:fmt"
import "core:os"
import "core:strings"
import "core:unicode/utf8"

// ripgrep's HiArgs (crates/core/flags/hiargs.rs): the low-level flags resolved against the
// environment (is stdout a terminal, is stdin readable, which paths exist) into what the
// searcher, the printers and the walker use.

Binary_Detection_Kind :: enum { None, Quit, Convert }

Binary_Detection :: struct {
	kind: Binary_Detection_Kind,
	byte: u8,
}

Hi_Args :: struct {
	mode:                 Mode,
	patterns:             [dynamic]string,
	paths:                [dynamic]string,
	has_implicit_path:    bool,
	is_one_file:          bool,
	binary_explicit:      Binary_Detection,
	binary_implicit:      Binary_Detection,
	boundary:             Boundary_Mode,
	buffer:               Buffer_Mode,
	byte_offset:          bool,
	case_mode:            Case_Mode,
	color:                bool,
	colors:               Color_Specs,
	column:               bool,
	before_context:       int,
	after_context:        int,
	passthru:             bool,
	context_separator:    Maybe(string),
	crlf:                 bool,
	field_context_separator: string,
	field_match_separator: string,
	file_separator:       Maybe(string),
	fixed_strings:        bool,
	heading:              bool,
	hidden:               bool,
	include_zero:         bool,
	invert_match:         bool,
	is_terminal_stdout:   bool,
	line_number:          bool,
	max_columns:          Maybe(u64),
	max_columns_preview:  bool,
	max_count:            Maybe(u64),
	max_bytes:            Maybe(u64),   // --max-bytes
	mmap:                 bool,
	encoding:             Encoding_Mode,   // -E: auto (BOM sniffing), a label, or none
	encoding_value:       Encoding,        // the label's, with .Some
	engine:               Engine_Choice,
	decomp:               ^Decompression_Matcher,   // -z: the rules whose tools resolve
	multiline:            bool,
	no_ignore_dot:        bool,
	no_ignore_exclude:    bool,
	no_ignore_vcs:        bool,
	no_require_git:       bool,
	null_data:            bool,
	only_matching:        bool,
	path_separator:       Maybe(u8),
	path_terminator:      Maybe(u8),
	quiet:                bool,
	quit_after_match:     bool,
	replace:              Maybe(string),
	stats:                bool,
	stop_on_nonmatch:     bool,
	threads:              int,
	trim:                 bool,
	vimgrep:              bool,
	with_filename:        bool,
	no_messages:          bool,
	no_ignore_messages:   bool,
	no_ignore_parent:     bool,
	no_ignore_global:     bool,
	no_ignore_files:      bool,
	ignore_file:          [dynamic]string,
	ignore_file_case_insensitive: bool,
	overrides:            ^Gitignore,
	search_zip:           bool,
	regex_size_limit:     int,          // grep-regex's size_limit: --regex-size-limit, or 100 MiB
	pre:                  string,       // --pre as given
	pre_bin:              string,       // resolved in main once the matcher is built (search_worker)
	pre_globs:            ^Gitignore,   // --pre-glob: an Override rooted at the current directory
	types:                Types,
	max_depth:            Maybe(int),
	max_filesize:         Maybe(u64),
	follow:               bool,
	one_file_system:      bool,
	sort:                 Maybe(Sort_Mode),
	no_unicode:           bool,
	multiline_dotall:     bool,
}

// What grepper does not do yet: an error, never a silently different search.
unsupported :: proc(low: ^Low_Args) -> string {
	if low.encoding == .Some && !encoding_supported(low.encoding_value) { return "-E with a CJK encoding" }
	return ""
}

hi_from_low :: proc(low: ^Low_Args) -> (h: Hi_Args, err: string) {
	if what := unsupported(low); what != "" {
		return h, strings.concatenate({what, " is not supported by grepper yet (see docs/PARITY.md)"})
	}
	// -v --count-matches is -v --count; -o --count is --count-matches
	if low.mode.kind == .Search {
		if low.mode.search == .Count_Matches && low.invert_match {
			low.mode.search = .Count
		} else if low.mode.search == .Count && low.only_matching {
			low.mode.search = .Count_Matches
		}
	}
	h.mode = low.mode
	h.is_terminal_stdout = os.is_tty(os.stdout)
	stdin_consumed := false

	// with --in or --in0 the paths are collected as ripgrep 16.0.0 does (Paths::from_low_args
	// over InputSource); without them as 14.1.1 does, whose messages differ
	has_in := false
	for i in low.inputs { if i.kind != .Positional { has_in = true } }
	// rg 16 reads no path at all outside search and --files (--type-list, --generate)
	if low.mode.kind != .Search && low.mode.kind != .Files { has_in = false }

	// patterns: the first positional, unless -e or -f gave some (deduplicated, in order)
	if low.mode.kind == .Search {
		if len(low.patterns) == 0 {
			if len(low.positional) == 0 {
				return h, "ripgrep requires at least one pattern to execute a search"
			}
			append(&h.patterns, low.positional[0])
			ordered_remove(&low.positional, 0)
			for i, k in low.inputs {
				if i.kind == .Positional { ordered_remove(&low.inputs, k); break }
			}
		} else {
			seen := make(map[string]bool)
			add :: proc(h: ^Hi_Args, seen: ^map[string]bool, p: string) {
				if p in seen^ { return }
				seen[p] = true
				append(&h.patterns, p)
			}
			for src in low.patterns {
				if !src.is_file {
					add(&h, &seen, src.value)
					continue
				}
				data: []u8
				where_: string
				if src.value == "-" {
					if stdin_consumed {
						return h, "error reading -f/--file from stdin: stdin has already been consumed"
					}
					d, e := os.read_entire_file(os.stdin, context.allocator)
					if e != nil { return h, strings.concatenate({"<stdin>:", os_error_message(e)}) }
					data = d
					where_ = "<stdin>"
					stdin_consumed = true
				} else {
					d, e := os.read_entire_file(src.value, context.allocator)
					if e != nil {
						return h, strings.concatenate({src.value, ": ", os_error_message(e)})
					}
					data = d
					where_ = src.value
				}
				_ = where_
				// bstr's for_byte_line: records split on \n, a trailing \r\n or \n dropped
				rest := string(data)
				for len(rest) > 0 {
					line := rest
					if i := strings.index_byte(rest, '\n'); i >= 0 {
						line, rest = rest[:i], rest[i + 1:]
					} else {
						rest = ""
					}
					if strings.has_suffix(line, "\r") { line = line[:len(line) - 1] }
					add(&h, &seen, line)
				}
			}
		}
	}

	// paths: the rest of the positionals; none means stdin when it is readable, else ./
	if has_in {
		if e := paths_from_inputs(&h, low, &stdin_consumed); e != "" { return h, e }
	} else {
		for p in low.positional {
			if stdin_consumed && p == "-" {
				return h, "error: attempted to read patterns from stdin while also searching stdin"
			}
			append(&h.paths, p)
		}
	}
	log_debug("grepper::flags::hiargs", fmt.tprintf("number of paths given to search: %d", len(h.paths)))
	if len(h.paths) > 0 {
		h.is_one_file = len(h.paths) == 1 && (h.paths[0] == "-" || !os.is_dir(h.paths[0]))
		log_debug("grepper::flags::hiargs", fmt.tprintf("is_one_file? %v", h.is_one_file))
	} else if has_in && all_inputs_from_flags(low) {
		return h, "when --in or --in0 are used, ripgrep requires at least one path"
	} else {
		readable := is_readable_stdin()
		use_cwd := !readable || stdin_consumed || low.mode.kind != .Search
		log_debug("grepper::flags::hiargs", fmt.tprintf("using heuristics to determine whether to read from stdin or search ./ (is_readable_stdin=%v, stdin_consumed=%v, mode=%s)", readable, stdin_consumed, debug_mode(low.mode)))
		h.has_implicit_path = true
		if use_cwd {
			log_debug("grepper::flags::hiargs", "heuristic chose to search ./")
			append(&h.paths, "./")
			h.is_one_file = false
		} else {
			log_debug("grepper::flags::hiargs", "heuristic chose to search stdin")
			append(&h.paths, "-")
			h.is_one_file = true
		}
	}

	// binary detection: convert for explicit files, quit for walked ones (convert with
	// --binary); none with -a or --null-data
	none := low.binary == .As_Text || low.null_data
	if !none {
		h.binary_explicit = {.Convert, 0}
		h.binary_implicit = {.Convert, 0} if low.binary == .Search_And_Suppress else {.Quit, 0}
	}

	specs: [dynamic]User_Color_Spec
	append(&specs, ..default_color_specs())
	append(&specs, ..low.colors[:])
	h.colors = color_specs_new(specs[:])

	h.color = low.color == .Always || low.color == .Ansi || (low.color == .Auto && h.is_terminal_stdout)
	h.column = low.column.? or_else low.vimgrep
	if hd, ok := low.heading.?; ok {
		h.heading = hd && !low.vimgrep
	} else {
		h.heading = !low.vimgrep && h.is_terminal_stdout
	}
	if low.null { h.path_terminator = u8(0) }
	h.quiet = low.quiet
	h.quit_after_match = !low.stats && low.quiet
	// take_hyperlink_config (hiargs.rs line 147, before the threads)
	hyperlink_config_init(low.hyperlink_format, low.hostname_bin)
	// types, globs and pre_globs (hiargs.rs, before the threads)
	// file types: the defaults, then each --type-add/--type-clear/-t/-T in order
	tb: Types_Builder
	types_builder_add_defaults(&tb)
	for c in low.type_changes {
		switch c.kind {
		case .Clear: types_builder_clear(&tb, c.value)
		case .Add:
			if e, bad := types_builder_add_def(&tb, c.value).?; bad { return h, e }
		case .Select: types_builder_select(&tb, c.value, false)
		case .Negate: types_builder_select(&tb, c.value, true)
		}
	}
	types, terr := types_builder_build(&tb)
	if e, bad := terr.?; bad { return h, e }
	h.types = types
	if log_debug_on() {
		ms := make([]^Glob_Matcher, len(h.types.globs), context.temp_allocator)
		for &m, i in h.types.globs { ms[i] = &m }
		globset_log(ms)
	}

	// --glob and --iglob: gitignore lines rooted at the current directory, the verdicts
	// inverted (Override); --glob-case-insensitive for all, --iglob always
	if len(low.globs) > 0 || len(low.iglobs) > 0 {
		cwd, _ := os.get_working_directory(context.allocator)
		g := gitignore_new(cwd)
		g.strict_classes = true
		g.case_insensitive = low.glob_case_insensitive
		for glob in low.globs {
			if e, bad := gitignore_add_line(g, glob).?; bad { return h, e }
		}
		g.case_insensitive = true
		for glob in low.iglobs {
			if e, bad := gitignore_add_line(g, glob).?; bad { return h, e }
		}
		gitignore_log_built(g)
		h.overrides = g
	}
	// preprocessor_globs: the same Override builder, its own globs
	h.pre = low.pre
	h.regex_size_limit = 100 * (1 << 20)
	if n, has := low.regex_size_limit.?; has { h.regex_size_limit = int(min(n, u64(max(int)))) }
	if len(low.pre_glob) > 0 {
		cwd, _ := os.get_working_directory(context.allocator)
		g := gitignore_new(cwd)
		g.strict_classes = true
		for glob in low.pre_glob {
			if e, bad := gitignore_add_line(g, glob).?; bad { return h, e }
		}
		gitignore_log_built(g)
		h.pre_globs = g
	}
	env_threads: Maybe(int)
	if low.threads == nil {
		e: string
		env_threads, e = threads_from_env()
		if e != "" { return h, e }
	}
	if low.sort != nil || h.is_one_file {
		h.threads = 1
	} else if n, ok := low.threads.?; ok {
		h.threads = n
	} else if n, ok := env_threads.?; ok {
		log_trace("grepper::flags::hiargs", fmt.tprintf("using thread count %d from GREP_THREADS environment variable", n))
		h.threads = n
	} else {
		h.threads = min(max(1, os.get_processor_core_count()), 12)
	}
	log_debug("grepper::flags::hiargs", fmt.tprintf("using %d thread(s)", h.threads))
	h.with_filename = low.with_filename.? or_else (low.vimgrep || !h.is_one_file)

	h.before_context, h.after_context = context_get(low.ctx)
	h.passthru = low.ctx.passthru
	if low.mode.kind == .Search && low.mode.search == .Standard {
		if h.heading {
			h.file_separator = ""
		} else if !h.passthru && (h.before_context > 0 || h.after_context > 0) {
			h.file_separator = low.context_separator
		}
	}

	if ln, ok := low.line_number.?; ok {
		h.line_number = ln
	} else if low.quiet || low.mode.kind != .Search {
		h.line_number = false
	} else {
		switch low.mode.search {
		case .Files_With_Matches, .Files_Without_Match, .Count, .Count_Matches:
			h.line_number = false
		case .JSON:
			h.line_number = true
		case .Standard:
			only_stdin := len(h.paths) == 1 && h.paths[0] == "-"
			h.line_number = (h.is_terminal_stdout && !only_stdin) || h.column || low.vimgrep
		}
	}

	// the lazy DFAs' cache capacity (grep-regex's dfa_size_limit, 1000 MiB by default)
	if n, has := low.dfa_size_limit.?; has { dfa_cache_capacity = int(min(n, u64(max(int)))) }
	// memory maps for up to 10 paths that are all files (the searcher then sees one slice)
	switch low.mmap {
	case .Auto:
		all_files := len(h.paths) <= 10
		for p in h.paths {
			if p == "-" || !os.is_file(p) { all_files = false }
		}
		h.mmap = all_files
	case .Always_Try: h.mmap = true
	case .Never: h.mmap = false
	}

	h.boundary = low.boundary
	h.buffer = low.buffer
	h.byte_offset = low.byte_offset
	h.case_mode = low.case_mode
	h.context_separator = low.context_separator
	h.crlf = low.crlf
	h.field_context_separator = low.field_context_separator
	h.field_match_separator = low.field_match_separator
	h.fixed_strings = low.fixed_strings
	h.hidden = low.hidden
	h.include_zero = low.include_zero
	h.invert_match = low.invert_match
	h.max_columns = low.max_columns
	h.max_columns_preview = low.max_columns_preview
	h.encoding = low.encoding
	h.encoding_value = low.encoding_value
	h.engine = low.engine
	h.search_zip = low.search_zip
	h.max_count = low.max_count
	h.max_bytes = low.max_bytes
	h.multiline = low.multiline
	h.no_ignore_dot = low.no_ignore_dot
	h.no_ignore_exclude = low.no_ignore_exclude
	h.no_ignore_vcs = low.no_ignore_vcs
	h.no_require_git = low.no_require_git
	h.null_data = low.null_data
	h.only_matching = low.only_matching
	h.path_separator = low.path_separator
	h.replace = low.replace
	// statistics: --stats, and always for --json (its summary message)
	h.stats = low.mode.kind == .Search && (low.stats || low.mode.search == .JSON)
	h.stop_on_nonmatch = low.stop_on_nonmatch
	h.trim = low.trim
	h.vimgrep = low.vimgrep
	h.no_messages = low.no_messages
	h.no_ignore_messages = low.no_ignore_messages
	h.no_ignore_parent = low.no_ignore_parent
	h.no_ignore_global = low.no_ignore_global
	h.no_ignore_files = low.no_ignore_files
	h.ignore_file = low.ignore_file
	h.ignore_file_case_insensitive = low.ignore_file_case_insensitive
	h.max_depth = low.max_depth
	h.max_filesize = low.max_filesize
	h.follow = low.follow
	h.one_file_system = low.one_file_system
	h.sort = low.sort
	h.no_unicode = low.no_unicode
	h.multiline_dotall = low.multiline_dotall

	return h, ""
}

matches_possible :: proc(h: ^Hi_Args) -> bool {
	// zero patterns match nothing, unless inverted (fix over 14.1.1, ripgrep 15.0.0's #1332)
	if len(h.patterns) == 0 && !h.invert_match { return false }
	if n, ok := h.max_count.?; ok && n == 0 { return false }
	return true
}

// Mode's Debug: Search(Standard), Files, Types, Generate(Man) and so on
debug_mode :: proc(m: Mode) -> string {
	switch m.kind {
	case .Search:
		names := [Search_Mode]string{.Standard = "Standard", .Files_With_Matches = "FilesWithMatches", .Files_Without_Match = "FilesWithoutMatch", .Count = "Count", .Count_Matches = "CountMatches", .JSON = "JSON"}
		return strings.concatenate({"Search(", names[m.search], ")"}, context.temp_allocator)
	case .Files: return "Files"
	case .Types: return "Types"
	case .Generate:
		names := [Generate_Mode]string{.Man = "Man", .Complete_Bash = "CompleteBash", .Complete_Zsh = "CompleteZsh", .Complete_Fish = "CompleteFish", .Complete_PowerShell = "CompletePowerShell"}
		return strings.concatenate({"Generate(", names[m.generate], ")"}, context.temp_allocator)
	}
	return ""
}

// threads_from_env: GREP_THREADS as a usize (str::parse: an optional +, then digits), none when
// unset or 0; anything else is an error naming the value
threads_from_env :: proc() -> (n: Maybe(int), err: string) {
	raw, found := env_lookup("GREP_THREADS")
	if !found { return nil, "" }
	b: strings.Builder
	write_lossy(&b, raw)
	lossy := strings.to_string(b)
	fail :: proc(lossy, why: string) -> (Maybe(int), string) {
		return nil, strings.concatenate({"invalid GREP_THREADS value: ", debug_str(lossy), ": ", why})
	}
	t := lossy
	if strings.has_prefix(t, "+") { t = t[1:] }
	if len(lossy) == 0 { return fail(lossy, "cannot parse integer from empty string") }
	if len(t) == 0 { return fail(lossy, "invalid digit found in string") }
	v: u64 = 0
	for c in transmute([]u8)t {
		if c < '0' || c > '9' { return fail(lossy, "invalid digit found in string") }
		d := u64(c - '0')
		if v > (max(u64) - d) / 10 { return fail(lossy, "number too large to fit in target type") }
		v = v * 10 + d
	}
	if v == 0 { return nil, "" }
	if v > u64(max(int)) { return fail(lossy, "number too large to fit in target type") }
	return int(v), ""
}

// ripgrep 16.0.0's check: every input (the pattern taken out) came from --in or --in0
@(private="file")
all_inputs_from_flags :: proc(low: ^Low_Args) -> bool {
	if len(low.inputs) == 0 { return false }
	for i in low.inputs { if i.kind == .Positional { return false } }
	return true
}

// Paths::from_low_args (ripgrep 16.0.0) over the inputs in order: a positional is a path; an
// --in file holds one path per line (\n or \r\n, no NUL), an --in0 file NUL-terminated paths;
// - as a file or as a line is stdin, which can be read once
@(private="file")
paths_from_inputs :: proc(h: ^Hi_Args, low: ^Low_Args, stdin_consumed: ^bool) -> string {
	if stdin_consumed^ {
		for i in low.inputs {
			if i.value == "-" { return "error: attempted to read patterns or input file paths from stdin while also searching stdin" }
		}
	}
	for input in low.inputs {
		if input.kind == .Positional {
			if stdin_consumed^ && input.value == "-" {
				return "error: attempted to read from stdin: stdin has already been consumed"
			}
			if input.value == "-" { stdin_consumed^ = true }
			append(&h.paths, input.value)
			continue
		}
		data: []u8
		if input.value == "-" {
			if stdin_consumed^ {
				return strings.concatenate({"error: attempted to read ", input_flag(input), " from stdin: stdin has already been consumed"})
			}
			stdin_consumed^ = true
			d, e := os.read_entire_file(os.stdin, context.allocator)
			if e != nil { return strings.concatenate({input_display(input), ": ", os_error_message(e)}) }
			data = d
		} else {
			d, e := os.read_entire_file(input.value, context.allocator)
			if e != nil { return strings.concatenate({input_display(input), ": ", os_error_message(e)}) }
			data = d
		}
		rest := string(data)
		term: u8 = '\n' if input.kind == .Line_Terminated else 0
		for len(rest) > 0 {
			rec := rest
			if i := strings.index_byte(rest, term); i >= 0 {
				rec, rest = rest[:i], rest[i + 1:]
			} else {
				rest = ""
			}
			if input.kind == .Line_Terminated {
				// for_byte_line: \r\n too
				if strings.has_suffix(rec, "\r") { rec = rec[:len(rec) - 1] }
				if strings.index_byte(rec, 0) >= 0 {
					return strings.concatenate({input_display(input), ": file contains a NUL byte, did you intend to use --in0 instead of --in?"})
				}
			}
			if rec == "-" {
				if stdin_consumed^ {
					return strings.concatenate({"error: attempted to read `-` line in ", input_flag(input), " from stdin: stdin has already been consumed"})
				}
				stdin_consumed^ = true
			}
			// ByteSlice::to_path: the bytes as they are on Unix, valid UTF-8 on Windows
			when ODIN_OS == .Windows {
				if e := utf8_error_display(transmute([]u8)rec); e != "" { return strings.concatenate({input_display(input), ": ", e}) }
			}
			append(&h.paths, strings.clone(rec))
		}
	}
	return ""
}

// bstr's Utf8Error Display, or "" for valid UTF-8
@(private="file")
utf8_error_display :: proc(b: []u8) -> string {
	for i := 0; i < len(b); {
		r, size := utf8.decode_rune(b[i:])
		if r == utf8.RUNE_ERROR && size <= 1 {
			n := utf8_decode_lossy_len(b[i:])
			if i + n >= len(b) && utf8_is_incomplete(b[i:]) {
				return fmt.tprintf("incomplete UTF-8 byte sequence from index %d", i)
			}
			return fmt.tprintf("invalid UTF-8 sequence of %d bytes from index %d", max(n, 1), i)
		}
		i += size
	}
	return ""
}

// whether b starts with the prefix of a valid encoding that the end cuts short
@(private="file")
utf8_is_incomplete :: proc(b: []u8) -> bool {
	if len(b) == 0 { return false }
	need := 0
	switch {
	case b[0] >= 0xc2 && b[0] <= 0xdf: need = 2
	case b[0] >= 0xe0 && b[0] <= 0xef: need = 3
	case b[0] >= 0xf0 && b[0] <= 0xf4: need = 4
	case: return false
	}
	if len(b) >= need { return false }
	for x in b[1:] { if x & 0xc0 != 0x80 { return false } }
	return true
}
