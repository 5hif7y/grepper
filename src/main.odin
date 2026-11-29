// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
//
// grepper: a recursive line-oriented search tool, a port of ripgrep to Odin.
package grepper

import "core:fmt"
import "core:os"
import "core:strings"
import pcre2 "pcre2"

VERSION :: "0.0.1"

main :: proc() {
	stdout_init()
	os.exit(run(program_args()[1:]))
}

// output written by main.rs with `?`: a broken pipe exits 0 (main's graceful termination),
// any other write error is printed and exits 2
write_or_fail :: proc(b: []u8, code: int) -> int {
	if e := write_stdout(b); e != "" {
		eprint_error(e)
		return 2
	}
	return code
}

eprint_error :: proc(msg: string) {
	b: strings.Builder
	strings.builder_init(&b, context.temp_allocator)
	write_lossy(&b, msg)
	fmt.eprintfln("grepper: %s", strings.to_string(b))
}

// ripgrep's config file: RIPGREP_CONFIG_PATH, one argument per line, blank lines and lines
// starting with `#` skipped, each line trimmed
config_args :: proc() -> (args: [dynamic]string) {
	path := os.get_env("RIPGREP_CONFIG_PATH", context.allocator)
	if path == "" { return }
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		eprint_error(strings.concatenate({"failed to read the file specified in RIPGREP_CONFIG_PATH: ", path, ": ", os_error_message(err)}))
		return
	}
	rest := string(data)
	for len(rest) > 0 {
		line := rest
		if i := strings.index_byte(rest, '\n'); i >= 0 {
			line, rest = rest[:i], rest[i + 1:]
		} else {
			rest = ""
		}
		line = strings.trim_space(line)
		if len(line) == 0 || line[0] == '#' { continue }
		append(&args, line)
	}
	if log_debug_on() {
		items := make([]string, len(args), context.temp_allocator)
		for a, i in args { items[i] = debug_path(a) }
		log_debug("grepper::flags::config", strings.concatenate({path, ": arguments loaded from config file: ", debug_list(items)}, context.temp_allocator))
	}
	return
}

// parse.rs's set_log_levels: --trace, else --debug, else nothing (ripgrep's Warn level, which
// nothing in grepper logs at)
set_log_levels :: proc(low: ^Low_Args) {
	switch low.logging {
	case .Trace: log_level = .Trace
	case .Debug: log_level = .Debug
	case .None: log_level = .Off
	}
}

// exit codes as ripgrep: 0 a match, 1 none, 2 an error
run :: proc(args: []string) -> int {
	low := low_args_default()
	if e := parse_low(args, &low); e != "" {
		eprint_error(e)
		return 2
	}
	set_log_levels(&low)
	switch low.special {
	case .None:
	case .Help_Short:
		return write_or_fail(transmute([]u8)doc_text(DOC_HELP_SHORT), 0)
	case .Help_Long:
		return write_or_fail(transmute([]u8)doc_text(DOC_HELP_LONG), 0)
	case .Version_Short:
		return write_or_fail(transmute([]u8)version_short(), 0)
	case .Version_Long:
		return write_or_fail(transmute([]u8)version_long(), 0)
	case .Version_PCRE2:
		return write_or_fail(transmute([]u8)pcre2_version_text(), 0)
	}
	if low.no_config {
		log_debug("grepper::flags::parse", "not reading config files because --no-config is present")
	} else if extra := config_args(); len(extra) == 0 {
		log_debug("grepper::flags::parse", "no extra arguments found from configuration file")
	} else {
		all: [dynamic]string
		append(&all, ..extra[:])
		append(&all, ..args)
		low = low_args_default()
		if e := parse_low(all[:], &low); e != "" {
			eprint_error(e)
			return 2
		}
		set_log_levels(&low)
	}
	h, herr := hi_from_low(&low)
	if herr != "" {
		eprint_error(herr)
		return 2
	}
	if h.mode.kind == .Search { skip_stdout = stdout_ident() }
	matched := false
	switch h.mode.kind {
	case .Search:
		if !matches_possible(&h) { break }
		// main.rs's search builds the walk (--ignore-file, the global gitignore) before the
		// matcher; search_parallel after it and the search worker
		cfg: ^Ignore_Shared
		if h.threads == 1 { cfg = walk_config(&h) }
		m, merr := matcher_for_engine(&h)
		if msg, bad := merr.?; bad {
			eprint_error(msg)
			return 2
		}
		// SearchWorkerBuilder: the decompression rules are built for every search (their
		// lookups logged); grepper keeps them only with -z
		if h.search_zip {
			h.decomp = new(Decompression_Matcher)
			h.decomp^ = decompression_matcher_new()
		} else if log_debug_on() {
			_ = decompression_matcher_new()
		}
		if cfg == nil { cfg = walk_config(&h) }
		// search_worker's preprocessor: grep-cli's resolve_binary
		if h.pre != "" {
			bin, rerr := resolve_binary(h.pre)
			if rerr != "" {
				eprint_error(rerr)
				return 2
			}
			h.pre_bin = bin
		}
		matched = run_walk(&h, &m, false, cfg)
	case .Files:
		matched = run_walk(&h, nil, true)
		if files_write_err != "" {
			eprint_error(files_write_err)
			return 2
		}
	case .Types:
		// --type-list: every type with its globs, sorted; exit 1 if there are none
		o: Out
		for d in h.types.defs {
			out_str(&o, d.name)
			out_str(&o, ": ")
			for g, i in d.globs {
				if i > 0 { out_str(&o, ", ") }
				out_str(&o, g)
			}
			out_str(&o, "\n")
		}
		return write_or_fail(o.buf[:], 0 if len(h.types.defs) > 0 else 1)
	case .Generate:
		// main.rs's generate: the man page or a shell's completions
		texts := [Generate_Mode]string{.Man = DOC_MAN, .Complete_Bash = DOC_COMPLETE_BASH, .Complete_Zsh = DOC_COMPLETE_ZSH, .Complete_Fish = DOC_COMPLETE_FISH, .Complete_PowerShell = DOC_COMPLETE_POWERSHELL}
		return write_or_fail(transmute([]u8)doc_text(texts[h.mode.generate]), 0)
	}
	if matched && (h.quiet || !messages_errored) { return 0 }
	if messages_errored { return 2 }
	return 1
}

// HiArgs::matcher: the engine chosen. The default engine's errors get suggest_pcre2's hint;
// --engine auto tries PCRE2 when the default engine refuses the regex (a look-around, a
// backreference, the size limit), and reports both errors when PCRE2 refuses it too
matcher_for_engine :: proc(h: ^Hi_Args) -> (m: Matcher, err: Maybe(string)) {
	switch h.engine {
	case .Default:
		m, err = build_matcher(h)
		if msg, bad := err.?; bad { return m, suggest_pcre2(msg) }
		return
	case .PCRE2:
		return build_matcher_pcre2(h)
	case .Auto:
		rust_err: string
		m, err = build_matcher(h)
		if msg, bad := err.?; bad { rust_err = msg } else { return }
		log_debug("grepper::flags::hiargs", strings.concatenate({"error building Rust regex in hybrid mode:\n", rust_err}, context.temp_allocator))
		pm, perr := build_matcher_pcre2(h)
		pcre_err, pbad := perr.?
		if !pbad { return pm, nil }
		divider := strings.repeat("~", 79)
		return m, strings.concatenate({
			"regex could not be compiled with either the default regex engine or with PCRE2.\n\n",
			"default regex engine error:\n", divider, "\n", rust_err, "\n", divider, "\n\n",
			"PCRE2 regex engine error:\n", pcre_err,
		})
	}
	return
}

// grep-regex's RegexMatcherBuilder::build_many: plain literals as an alternation of
// literals, the rest parsed and translated; then the line terminator stripped (outside
// multi line mode), NUL banned under binary detection, -x or -w wrapped around. Plain
// literals with nothing around them go to NVOL's literal searchers; everything else to the
// PikeVM.
build_matcher :: proc(h: ^Hi_Args) -> (m: Matcher, err: Maybe(string)) {
	hir: ^Hir
	if len(h.patterns) == 0 {
		// Zero patterns (`-f` of an empty file) are the empty set, which matches nothing, so
		// `-v` matches every line. ripgrep joins zero patterns into the empty regex, which
		// matches everything; 16.0.0 avoids that only when the patterns are fixed strings
		// (not under -i or -S).
		return matcher_pike(hir_fail(), nil), nil
	}
	if rg_is_fixed_strings(h) {
		// as grep-regex: an alternation of the literals, which the meta strategy turns into
		// a literal search only when its prefixes allow (Pre::from_prefixes). A shortcut to
		// the literal matcher here searched each needle in turn once Teddy refused the set
		// (more than 64): 500 words took over 300 s on 524 MiB, where rg takes 1.4 s
		alts: [dynamic]^Hir
		for p in h.patterns { append(&alts, hir_literal(transmute([]u8)p)) }
		log_debug("grep_regex::config", fmt.tprintf("assembling HIR from %d fixed string literals", len(alts)))
		hir = hir_alternation(alts[:])
	} else {
		b: strings.Builder
		for p, i in h.patterns {
			if i > 0 { strings.write_byte(&b, '|') }
			strings.write_string(&b, "(?:")
			strings.write_string(&b, rg_escape(p) if h.fixed_strings else p)
			strings.write_byte(&b, ')')
		}
		pattern := strings.to_string(b)
		ast, perr := regex_parse(pattern)
		if perr != nil {
			return m, ast_error_string(perr.?)
		}
		t := Translator{
			pattern = pattern,
			utf8 = false,
			line_terminator = '\n',
		}
		if rg_is_case_insensitive(h, ast) { t.flags.case_insensitive = true }
		t.flags.multi_line = true
		if h.multiline && h.multiline_dotall { t.flags.dot_matches_new_line = true }
		if h.crlf { t.flags.crlf = true }
		if h.no_unicode { t.flags.unicode = false }
		terr: Trans_Error
		hir, terr = translate(&t, ast)
		if terr != nil {
			return m, hir_error_string(terr.?)
		}
		if h.binary_explicit.kind != .None || h.binary_implicit.kind != .None {
			if e, bad := ban_check(hir, 0).?; bad {
				return m, suggest_text(suggest_multiline(e))
			}
		}
		if !h.multiline {
			terms: []u8 = {'\r', '\n'} if h.crlf else ({0} if h.null_data else {'\n'})
			for term in terms {
				serr: Maybe(string)
				hir, serr = strip_from_match(hir, term)
				if e, bad := serr.?; bad { return m, suggest_text(suggest_multiline(e)) }
			}
		}
	}
	switch h.boundary {
	case .Line: hir = into_whole_line(hir, h.crlf)
	case .Word: hir = into_word(hir, !h.no_unicode)
	case .None:
	}
	nfa_size_limit = h.regex_size_limit
	m = matcher_from_hir(hir)
	nfa_size_limit = -1
	if m.size_exceeded {
		// grep-regex's Error::regex for a BuildError with a size limit
		return m, fmt.tprintf("compiled regex exceeds size limit of %d", h.regex_size_limit)
	}
	if log_trace_on() {
		log_trace("grep_regex::matcher", strings.concatenate({"final regex: ", debug_str(hir_to_string(hir))}, context.temp_allocator))
	}
	// ripgrep gives the matcher no line terminator in multi line mode, and so no fast line
	// regex either
	if h.multiline {
		m.line_term = false
		log_trace("grep_regex::literal", "skipping inner literal extraction, no line terminator is set")
	} else {
		matcher_add_fast_line(&m, hir)
	}
	return m, nil
}

// regex_syntax::escape: every meta character preceded by a backslash
rg_escape :: proc(p: string) -> string {
	b: strings.Builder
	for r in p {
		if is_regex_meta_character(r) { strings.write_byte(&b, '\\') }
		strings.write_rune(&b, r)
	}
	return strings.to_string(b)
}

// Config::is_fixed_strings: every pattern a literal (-F, or no meta character) without the
// line terminator, and no case folding
rg_is_fixed_strings :: proc(h: ^Hi_Args) -> bool {
	if h.case_mode != .Sensitive { return false }
	term: u8 = 0 if h.null_data else '\n'
	has_term :: proc(p: string, term: u8, crlf: bool) -> bool {
		for c in transmute([]u8)p {
			if c == term || (crlf && (c == '\r' || c == '\n')) { return true }
		}
		return false
	}
	for p in h.patterns {
		if !h.fixed_strings {
			for r in p { if is_regex_meta_character(r) { return false } }
		}
		if !h.multiline && has_term(p, term, h.crlf) { return false }
	}
	return true
}

// hiargs.rs's suggest_pcre2 (ripgrep 14.1.1 is built with PCRE2): a hint after errors about
// backreferences and look-around
suggest_pcre2 :: proc(msg: string) -> string {
	if !strings.contains(msg, "backreferences") && !strings.contains(msg, "look-around") { return msg }
	return strings.concatenate({msg, "\n\nConsider enabling PCRE2 with the --pcre2 flag, which can handle backreferences\nand look-around."})
}

// generate_pcre2: grepper's PCRE2 is a port of the interpreter, with no JIT
pcre2_version_text :: proc() -> string {
	return fmt.tprintf("PCRE2 %d.%d is available (JIT is unavailable)\n", pcre2.PCRE2_MAJOR, pcre2.PCRE2_MINOR)
}
