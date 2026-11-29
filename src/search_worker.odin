// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
package grepper

import "core:fmt"
import "core:os"
import "core:strings"

// ripgrep's SearchWorker (crates/core/search.rs): one file (or stdin) searched with the
// binary detection its origin calls for (explicit: convert; walked: quit), through the
// printer the mode calls for.

Haystack :: struct {
	path:     string,
	explicit: bool,
	is_stdin: bool,
}

Printer_Kind :: enum { Standard, Summary, JSON }

Worker :: struct {
	h:        ^Hi_Args,
	m:        Matcher,
	searcher: Searcher,
	read_buf: [dynamic]u8,     // the line buffer of read searches, kept across files
	decode_buf: []u8,          // the decoder's 8 KiB (Searcher::decode_buffer)
	stdin_buf:  []u8,          // StdinLock's 8 KiB
	kind:     Printer_Kind,
	std:      Standard_Printer,
	sum:      Summary_Printer,
	json:     JSON_Printer,
	stats:    Stats,
}

worker_out :: proc(w: ^Worker) -> ^Out {
	switch w.kind {
	case .Standard: return &w.std.out
	case .Summary: return &w.sum.out
	case .JSON: return &w.json.out
	}
	return nil
}

worker_new :: proc(h: ^Hi_Args, m: ^Matcher) -> (w: Worker) {
	w.h = h
	w.m = matcher_clone(m^)
	w.searcher = Searcher{
		line_term = 0 if h.null_data else '\n',
		crlf = h.crlf,
		invert_match = h.invert_match,
		line_number = h.line_number,
		multi_line = h.multiline,
		passthru = h.passthru,
		stop_on_nonmatch = h.stop_on_nonmatch,
		mmap = h.mmap,
		bom_sniffing = h.encoding != .Disabled,
		max_bytes = h.max_bytes,
	}
	if h.encoding == .Some { w.searcher.encoding = h.encoding_value }
	w.decode_buf = make([]u8, DECODE_BUFFER_SIZE)
	w.stdin_buf = make([]u8, STDIN_BUF_SIZE)
	if !h.passthru {
		w.searcher.before_context = h.before_context
		w.searcher.after_context = h.after_context
		w.searcher.max_matches = h.max_count
	}
	summary_kind: Summary_Kind
	is_summary := true
	if h.quiet {
		summary_kind = .Quiet_Without_Match if h.mode.search == .Files_Without_Match else .Quiet_With_Match
	} else {
		switch h.mode.search {
		case .Files_With_Matches: summary_kind = .Path_With_Match
		case .Files_Without_Match: summary_kind = .Path_Without_Match
		case .Count: summary_kind = .Count
		case .Count_Matches: summary_kind = .Count_Matches
		case .Standard: is_summary = false
		case .JSON:
			w.kind = .JSON
			w.json.max_matches = h.max_count
			return
		}
	}
	if is_summary {
		w.kind = .Summary
		w.sum.config = Summary_Config{
			kind = summary_kind,
			colors = h.colors,
			exclude_zero = !h.include_zero,
			max_matches = h.max_count,
			path = h.with_filename,
			path_terminator = h.path_terminator,
			separator_field = ":",
			separator_path = h.path_separator,
			stats = h.stats,
		}
		w.sum.out.color = h.color
	} else {
		w.kind = .Standard
		w.std.config = Standard_Config{
			colors = h.colors,
			heading = h.heading,
			path = h.with_filename,
			only_matching = h.only_matching,
			per_match = h.vimgrep,
			per_match_one_line = true,
			replacement = h.replace,
			max_columns = h.max_columns,
			max_columns_preview = h.max_columns_preview,
			max_matches = h.max_count,
			column = h.column,
			byte_offset = h.byte_offset,
			trim_ascii = h.trim,
			separator_context = h.context_separator,
			separator_field_match = h.field_match_separator,
			separator_field_context = h.field_context_separator,
			separator_path = h.path_separator,
			path_terminator = h.path_terminator,
			stats = h.stats,
		}
		// with one thread the printer writes the file separator; with several, the buffer
		// writer does (it alone knows what was printed)
		if h.threads == 1 { w.std.config.separator_search = h.file_separator }
		w.std.out.color = h.color
	}
	return
}

// Searcher::search_reader: every read through the decoder; multi line mode reads it all
// (fill_multi_line_buffer_from_file and _from_reader both read through it)
// (generic: false for a file read whole in multi line mode, which search_file_maybe_path
// does itself, with its own log lines)
search_reader :: proc(w: ^Worker, src_in: Byte_Source, sink: ^Sink, generic := true) -> os.Error {
	src := src_in
	if mb, ok := w.searcher.max_bytes.?; ok {
		src.limited = true
		src.remaining = i64(min(mb, u64(max(i64))))
		if generic && log_trace_on() { log_trace("grep_searcher::searcher", fmt.tprintf("generic reader: only analyzing the first %d bytes", mb)) }
	}
	dec: Decode_Reader
	decode_reader_init(&dec, src, w.searcher.encoding, w.searcher.bom_sniffing, w.decode_buf)
	if multi_line_with_matcher(&w.searcher, &w.m) {
		if generic { log_trace("grep_searcher::searcher", "generic reader: reading everything to heap for multiline") }
		data := decode_read_all(&dec) or_return
		defer delete(data)
		if generic { log_trace("grep_searcher::searcher", "generic reader: searching via multiline strategy") }
		multi_line_search(&w.searcher, &w.m, data[:], sink)
		return nil
	}
	lb := Line_Buffer{handle = src.file, dec = &dec, binary = w.searcher.binary, lineterm = w.searcher.line_term}
	lb.buf = w.read_buf
	resize(&lb.buf, DEFAULT_BUFFER_CAPACITY)
	log_trace("grep_searcher::searcher", "generic reader: searching via roll buffer strategy")
	err := read_by_line(&w.searcher, &w.m, &lb, sink)
	w.read_buf = lb.buf
	return err
}

// the search of one haystack; has_match decides the exit code
worker_search :: proc(w: ^Worker, hay: Haystack) -> (has_match: bool, err: Maybe(string)) {
	w.searcher.binary = w.h.binary_explicit if hay.explicit else w.h.binary_implicit
	if log_trace_on() {
		names := [Binary_Detection_Kind]string{.None = "None", .Quit = "Quit", .Convert = "Convert"}
		bin := "BinaryDetection(None)"
		if w.searcher.binary.kind != .None { bin = fmt.tprintf("BinaryDetection(%s(%d))", names[w.searcher.binary.kind], w.searcher.binary.byte) }
		log_trace("grepper::search", strings.concatenate({hay.path, ": binary detection: ", bin}, context.temp_allocator))
	}
	std_sink: Standard_Sink
	sum_sink: Summary_Sink
	json_sink: JSON_Sink
	sink: Sink
	switch w.kind {
	case .Standard:
		std_sink = standard_sink_with_path(&w.std, &w.m, hay.path)
		sink = &std_sink
	case .Summary:
		sum_sink = summary_sink_with_path(&w.sum, &w.m, hay.path)
		sink = &sum_sink
	case .JSON:
		json_sink = json_sink_with_path(&w.json, &w.m, hay.path)
		sink = &json_sink
	}
	w.m.pcre_err = ""
	serr: Maybe(string)
	if hay.is_stdin {
		if e := search_reader(w, Byte_Source{file = hay_stdin(), stdin_buf = w.stdin_buf}, &sink); e != nil {
			serr = os_error_message(e)
		}
	} else if w.h.pre_bin != "" && should_preprocess(w.h, hay.path) {
		serr = search_preprocessor(w, hay.path, &sink)
	} else if w.h.decomp == nil {
		serr = search_file(w, hay.path, &sink)
	} else if c := decompression_command(w.h.decomp, hay.path); c != nil {
		serr = search_decompress(w, c, hay.path, &sink)
	} else {
		serr = search_decompress_by_magic(w, hay.path, &sink)
	}
	// a match error stopped the search: it is the haystack's error, before any from closing
	// a command (the search's error comes first), and nothing is counted
	if w.m.pcre_err != "" {
		msg := w.m.pcre_err
		w.m.pcre_err = ""
		return false, msg
	}
	if msg, bad := serr.?; bad { return false, msg }
	switch w.kind {
	case .Standard:
		stats_add(&w.stats, std_sink.stats)
		return standard_has_match(&std_sink), nil
	case .Summary:
		stats_add(&w.stats, sum_sink.stats)
		return summary_has_match(&sum_sink), nil
	case .JSON:
		stats_add(&w.stats, json_sink.stats)
		return json_has_match(&json_sink), nil
	}
	return false, nil
}

// search_file_maybe_path: a memory map when ripgrep would map (and the file maps); otherwise
// reads, 64 KiB at a time, or the whole file for multi line mode
search_file :: proc(w: ^Worker, path: string, sink: ^Sink) -> Maybe(string) {
	f, e := hay_open(path)
	if e != nil { return os_error_message(e) }
	defer hay_close(f)
	T :: "grep_searcher::searcher"
	if w.searcher.mmap {
		if mp, ok := map_file(f); ok {
			defer unmap_file(&mp)
			if mb, has := w.searcher.max_bytes.?; has {
				n := int(min(mb, u64(len(mp.data))))
				if log_trace_on() { log_trace(T, fmt.tprintf("Some(%s): only analyzing the first %d bytes (maximum: %d)", debug_path(path), n, mb)) }
				mp.data = mp.data[:n]
			}
			if log_trace_on() { log_trace(T, strings.concatenate({"Some(", debug_path(path), "): searching via memory map"}, context.temp_allocator)) }
			if slice_needs_transcoding(w.searcher.encoding, w.searcher.bom_sniffing, mp.data) {
				// search_slice hands the slice to search_reader
				log_trace(T, "slice reader: needs transcoding, using generic reader")
				if re := search_reader(w, Byte_Source{data = mp.data, is_slice = true}, sink); re != nil {
					return os_error_message(re)
				}
			} else if multi_line_with_matcher(&w.searcher, &w.m) {
				log_trace(T, "slice reader: searching via multiline strategy")
				multi_line_search(&w.searcher, &w.m, mp.data, sink)
			} else {
				log_trace(T, "slice reader: searching via slice-by-line strategy")
				slice_by_line(&w.searcher, &w.m, mp.data, sink)
			}
			return nil
		}
	}
	multi := multi_line_with_matcher(&w.searcher, &w.m)
	if log_trace_on() {
		p := debug_path(path)
		if multi {
			// (the typo is ripgrep's)
			log_trace(T, strings.concatenate({"Some(", p, "): reading entire file on to heap for mulitline"}, context.temp_allocator))
			if mb, has := w.searcher.max_bytes.?; has { log_trace(T, fmt.tprintf("multiline reader: only analyzing the first %d bytes", mb)) }
			log_trace(T, strings.concatenate({"Some(", p, "): searching via multiline strategy"}, context.temp_allocator))
		} else {
			log_trace(T, strings.concatenate({"Some(", p, "): searching using generic reader"}, context.temp_allocator))
		}
	}
	if re := search_reader(w, Byte_Source{file = f}, sink, !multi); re != nil {
		return os_error_message(re)
	}
	return nil
}

// should_preprocess: every file, or with --pre-glob those its globs do not ignore (an
// Override, so a file no positive glob matches is not preprocessed)
should_preprocess :: proc(h: ^Hi_Args, path: string) -> bool {
	if h.pre_globs == nil { return true }
	v, _ := override_matched(h.pre_globs, path, false)
	return v != .Ignore
}

// search_preprocessor: the preprocessor run with the path as its argument and the file as its
// stdin, its stdout searched. A failed start and a failed search say so, with the command as
// Debug shows it; close's own error (after a search that stopped early) is shown as it is
search_preprocessor :: proc(w: ^Worker, path: string, sink: ^Sink) -> Maybe(string) {
	f, e := hay_open(path)
	if e != nil { return os_error_message(e) }
	defer hay_close(f)
	argv := []string{w.h.pre_bin, path}
	r: Command_Reader
	if err := command_reader_start(&r, argv, f); err != "" {
		return strings.concatenate({"preprocessor command could not start: '", command_debug(argv), "': ", err}, context.temp_allocator)
	}
	defer command_reader_destroy(&r)
	serr := search_reader(w, Byte_Source{cmd = &r}, sink)
	closed := command_reader_close(&r)
	if serr != nil {
		msg := r.failure if serr == os.General_Error.Invalid_Command && r.failure != "" else os_error_message(serr)
		return strings.concatenate({"preprocessor command failed: '", command_debug(argv), "': ", msg}, context.temp_allocator)
	}
	if !closed { return r.failure }
	return nil
}

// search_decompress: the rule's command, or the file itself when the command does not spawn
search_decompress :: proc(w: ^Worker, c: ^Decompression_Command, path: string, sink: ^Sink) -> Maybe(string) {
	r: Command_Reader
	if command_reader_start(&r, decompression_argv(c, path)) == "" { return search_command(w, &r, sink) }
	f, e := hay_open(path)
	if e != nil { return os_error_message(e) }
	defer hay_close(f)
	if re := search_reader(w, Byte_Source{file = f}, sink); re != nil { return os_error_message(re) }
	return nil
}

// the search through a command, then close: the search's error first, then close's
@(private="file")
search_command :: proc(w: ^Worker, r: ^Command_Reader, sink: ^Sink) -> Maybe(string) {
	defer command_reader_destroy(r)
	err := search_reader(w, Byte_Source{cmd = r}, sink)
	closed := command_reader_close(r)
	if err != nil {
		if err == os.General_Error.Invalid_Command && r.failure != "" { return r.failure }
		return os_error_message(err)
	}
	if !closed { return r.failure }
	return nil
}

// search_decompress_by_magic (ripgrep 16.0.0, #3342): the first 8 bytes (one read) pick a
// rule by magic number; with none, or when its command does not spawn, the file is read as it
// is, those bytes first
search_decompress_by_magic :: proc(w: ^Worker, path: string, sink: ^Sink) -> Maybe(string) {
	if !decompression_has_magic_rules(w.h.decomp) { return search_file(w, path, sink) }
	f, e := hay_open(path)
	if e != nil { return magic_error(path, e) }
	src := Byte_Source{file = f}
	n, re := hay_read(f, src.header[:])
	if re != nil && re != .EOF {
		hay_close(f)
		return magic_error(path, re)
	}
	src.header_len = n
	if c := decompression_command_by_magic(w.h.decomp, src.header[:n]); c != nil {
		r: Command_Reader
		if command_reader_start(&r, decompression_argv(c, path)) == "" {
			hay_close(f)
			return search_command(w, &r, sink)
		}
	}
	defer hay_close(f)
	if err := search_reader(w, src, sink); err != nil { return os_error_message(err) }
	return nil
}

@(private="file")
magic_error :: proc(path: string, e: os.Error) -> string {
	return strings.concatenate({"decompression reader could not be built for '", path, "': ", os_error_message(e)}, context.temp_allocator)
}

// a message close to Rust's io::Error display for what Odin's os reports
os_error_message :: proc(e: os.Error) -> string {
	#partial switch v in e {
	case os.General_Error:
		#partial switch v {
		case .Not_Exist: return "The system cannot find the file specified. (os error 2)" when ODIN_OS == .Windows else "No such file or directory (os error 2)"
		}
	}
	return os.error_string(e)
}
