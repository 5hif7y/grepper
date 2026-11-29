// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
package grepper

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:sync/chan"
import "core:thread"
import "core:time"
import "core:unicode/utf8"

// The walk and the searches over it (ripgrep's main.rs search / search_parallel / files /
// files_parallel): the directories are walked (gitignore rules, hidden entries, symlinks
// not followed) by one thread or, in parallel, by several, and each thread searches the
// files it finds (a Consumer). With several threads each file's output goes to its own
// buffer, written whole under a lock, as ripgrep's BufferWriter (which also writes the file
// separator between non-empty buffers when there are several threads).

Shared :: struct {
	h:         ^Hi_Args,
	m:         ^Matcher,
	jobs:      chan.Chan(Haystack),
	out_lock:  sync.Mutex,
	printed:   bool,        // the buffer writer's: something was written
	matched:   bool,
	searched:  bool,
	quit:      bool,        // -q: a match ends the search
	stats:     Stats,
	files_mode: bool,
}

// rg: prefixed messages, which also make the exit code 2
messages_errored: bool

err_message :: proc(sh: ^Shared, parts: ..string) {
	sync.lock(&sh.out_lock)
	defer sync.unlock(&sh.out_lock)
	messages_errored = true
	if sh.h.no_messages { return }
	b: strings.Builder
	strings.write_string(&b, "grepper: ")
	for p in parts { write_lossy(&b, p) }
	strings.write_byte(&b, '\n')
	os.write(os.stderr, b.buf[:])
	strings.builder_destroy(&b)
}

// String::from_utf8_lossy, as every ripgrep message is a String (paths through Path::display):
// each maximal invalid prefix becomes one U+FFFD
write_lossy :: proc(b: ^strings.Builder, s: string) {
	for i := 0; i < len(s); {
		r, size := utf8.decode_rune(s[i:])
		if r == utf8.RUNE_ERROR && size <= 1 {
			strings.write_string(b, "�")
			i += max(1, utf8_decode_lossy_len(transmute([]u8)s[i:]))
			continue
		}
		strings.write_string(b, s[i:i + size])
		i += size
	}
}

// stdout's reader is gone (a broken pipe): set once by any thread, after which nothing more
// is written and the run stops, quietly, as ripgrep's "graceful termination"
stdout_closed: bool

// a write to stdout: "" when written (or dropped, once stdout_closed), else the error's
// message (temporary memory). A broken pipe returns "" and sets stdout_closed
write_stdout :: proc(b: []u8) -> (err: string) {
	if len(b) == 0 || sync.atomic_load(&stdout_closed) { return }
	closed: bool
	closed, err = stdout_raw_write(b)
	if closed { sync.atomic_store(&stdout_closed, true) }
	return
}

is_stdout_closed :: #force_inline proc() -> bool { return sync.atomic_load(&stdout_closed) }

// a write error of --files, which ends the run (files and files_parallel return it to main)
files_write_err: string

// What one thread does with the haystacks it gets: search them (a Worker, its own matcher
// and printer) or, with --files, print their paths. As in ripgrep, the thread that walks a
// directory searches the files it finds; only a walk that cannot run in parallel (-L,
// --one-file-system) with several threads hands them over a channel. Handing every file to
// another thread cost /usr/share (26,398 files) with -j1 23,631 context switches and
// 1111 ms of CPU where rg -j1 takes 1 and 269.
Consumer :: struct {
	sh:    ^Shared,
	files: bool,
	w:     Worker,
	o:     Out,      // --files: the paths printed, written in blocks
}

consumer_init :: proc(c: ^Consumer, sh: ^Shared, files_mode: bool) {
	c.sh = sh
	c.files = files_mode
	if files_mode {
		c.o.color = sh.h.color
		return
	}
	c.w = worker_new(sh.h, sh.m)
	out := worker_out(&c.w)
	reserve(&out.buf, OUT_STREAM_AT)
	// one searching thread: nothing else writes stdout while a file is searched
	out.stream = sh.h.threads == 1
}

consume :: proc(c: ^Consumer, hay: Haystack) {
	sh := c.sh
	if c.files {
		sync.lock(&sh.out_lock)
		sh.matched = true
		quit := sh.h.quit_after_match
		sync.unlock(&sh.out_lock)
		if quit { sync.atomic_store(&sh.quit, true); return }
		term := sh.h.path_terminator.? or_else '\n'
		// PathPrinter: the path inside its hyperlink
		hp := Hyperlink_Path{src = hay.path}
		link := hyperlink_begin(&c.o, &hp, nil, nil)
		out_spec(&c.o, sh.h.colors.path, printer_path(hay.path, sh.h.path_separator))
		hyperlink_end(&c.o, link)
		out_write(&c.o, []u8{term})
		free_all(context.temp_allocator)
		if len(c.o.buf) >= OUT_STREAM_AT { files_flush(c) }
		return
	}
	if sync.atomic_load(&sh.quit) { return }
	sync.atomic_store(&sh.searched, true)
	out := worker_out(&c.w)
	out_clear(out)
	has_match, err := worker_search(&c.w, hay)
	if out.failed {
		// one searching thread writes stdout as it searches: the write error is the search's
		// error (grep-searcher returns the writer's), so nothing of the haystack is counted.
		// A broken pipe ends the run (search's `break`), any other error is the haystack's
		// message (its `continue`)
		has_match, err = false, nil
		if is_stdout_closed() {
			sync.atomic_store(&sh.quit, true)
		} else {
			err_message(sh, hay.path, ": ", out.write_err)
		}
		delete(out.write_err)
		out.write_err = ""
		c.w.stats = {}
	}
	if msg, bad := err.?; bad {
		err_message(sh, hay.path, ": ", msg)
	}
	werr: string
	sync.lock(&sh.out_lock)
	if has_match { sh.matched = true }
	if len(out.buf) > 0 && !out.failed {
		if sep, has := sh.h.file_separator.?; has && sh.h.threads > 1 && sh.printed {
			werr = write_stdout(transmute([]u8)sep)
			if werr == "" { werr = write_stdout([]u8{'\n'}) }
		}
		if werr == "" { werr = write_stdout(out.buf[:]) }
		sh.printed = true
	}
	if sh.matched && sh.h.quit_after_match { sync.atomic_store(&sh.quit, true) }
	// search_parallel's print error: a broken pipe quits the walk; any other is the
	// haystack's message, and the walk goes on
	if is_stdout_closed() { sync.atomic_store(&sh.quit, true) }
	stats_add(&sh.stats, c.w.stats)
	c.w.stats = {}
	sync.unlock(&sh.out_lock)
	if werr != "" { err_message(sh, hay.path, ": ", werr) }
	free_all(context.temp_allocator)
}

// --files' paths to stdout. As files and files_parallel: a broken pipe ends the listing, any
// other write error ends the run with that error (main prints it, exit 2)
files_flush :: proc(c: ^Consumer) {
	sh := c.sh
	sync.lock(&sh.out_lock)
	if files_write_err == "" {
		if e := write_stdout(c.o.buf[:]); e != "" { files_write_err = strings.clone(e) }
	}
	if is_stdout_closed() || files_write_err != "" { sync.atomic_store(&sh.quit, true) }
	sync.unlock(&sh.out_lock)
	clear(&c.o.buf)
}

consumer_done :: proc(c: ^Consumer) {
	if c.files && len(c.o.buf) > 0 { files_flush(c) }
}

// the channel's end, for a walk on one thread feeding several searchers
consumer_thread :: proc(sh: ^Shared) {
	c: Consumer
	consumer_init(&c, sh, sh.files_mode)
	for {
		hay, ok := chan.recv(sh.jobs)
		if !ok { break }
		consume(&c, hay)
	}
	consumer_done(&c)
}

// the path to print for an entry under a walked directory
join :: proc(dir, name: string) -> string {
	if dir == "" { return strings.clone(name) }
	if strings.has_suffix(dir, "/") || strings.has_suffix(dir, "\\") {
		return strings.concatenate({dir, name})
	}
	return strings.concatenate({dir, SEP, name})
}
// the haystack's printed path: "./" dropped from walked paths under the implicit root
haystack_path :: proc(sh: ^Shared, path: string) -> string {
	if sh.h.has_implicit_path && strings.has_prefix(path, "./") { return path[2:] }
	return path
}

// The walk proper (the ignore crate's Walk over walkdir): depth-first, each directory's
// entries in the order the OS lists them (by name with --sort path), every entry below the
// root checked against the ignore matcher of its directory.
Walker :: struct {
	sh:      ^Shared,
	cfg:     ^Ignore_Shared,
	root_ig: ^Ignore_Node,
	emit:    proc(w: ^Walker, hay: Haystack),
	sorted:  [dynamic]Haystack,   // --sort/--sortr by time or reverse path: collected first
	collect: bool,
	ancestors: [dynamic]string,   // with -L: the directories being walked, for loop detection
	parents_cache: map[string]^Ignore_Node,   // the previous directory root's ancestors
	queue:   ^Dir_Queue,          // a parallel walk: subdirectories are queued, not recursed
	cons:    ^Consumer,           // this thread's searcher; nil: haystacks go to sh.jobs
}

// The ignore crate's WalkParallel, in its effect: several threads take directories from a
// shared stack, list and filter them, queue their subdirectories and send their files to the
// searchers. The walk ends when the stack is empty and no thread holds a directory. As in
// ripgrep, the order files come out in is then not fixed; -j1, --sort, and (here) -L and
// --one-file-system, whose loop and device checks follow one path at a time, walk alone.
Dir_Job :: struct {
	ig:    ^Ignore_Node,
	dir:   string,
	depth: int,
	file:  bool,       // a file to search, not a directory
	hay:   Haystack,   // the file's haystack: a root path given (explicit, or stdin) or walked
	owned: bool,       // hay.path's memory is the job's (a walked path), freed once searched
}

Dir_Queue :: struct {
	mu:          sync.Mutex,
	cond:        sync.Cond,
	jobs:        [dynamic]Dir_Job,
	outstanding: int,     // queued, plus taken and not finished
	// threads in cond_wait: a push signals only when one waits. Odin's cond_signal makes a
	// futex syscall every time, and with every file pushed that was ~6,700 futex calls on
	// /usr/include against rg's ~115
	waiting:     int,
}

dq_push :: proc(q: ^Dir_Queue, job: Dir_Job) {
	sync.lock(&q.mu)
	append(&q.jobs, job)
	q.outstanding += 1
	wake := q.waiting > 0
	sync.unlock(&q.mu)
	// a waiter counted itself under the lock and read the condition's state before
	// releasing it, so this signal cannot fall between its check and its sleep
	if wake { sync.cond_signal(&q.cond) }
}

// the next directory, or none once the walk is over
dq_pop :: proc(q: ^Dir_Queue) -> (job: Dir_Job, ok: bool) {
	sync.lock(&q.mu)
	defer sync.unlock(&q.mu)
	for len(q.jobs) == 0 {
		if q.outstanding == 0 { return }
		q.waiting += 1
		sync.cond_wait(&q.cond, &q.mu)
		q.waiting -= 1
	}
	return pop(&q.jobs), true
}

dq_finish :: proc(q: ^Dir_Queue) {
	sync.lock(&q.mu)
	q.outstanding -= 1
	last := q.outstanding == 0
	sync.unlock(&q.mu)
	if last { sync.cond_broadcast(&q.cond) }
}

walk_thread :: proc(w: ^Walker) {
	c: Consumer
	consumer_init(&c, w.sh, w.sh.files_mode)
	w.cons = &c
	defer consumer_done(&c)
	for {
		job, ok := dq_pop(w.queue)
		if !ok { break }
		if job.file {
			consume(w.cons, job.hay)
			if job.owned { delete(job.dir) }
			free_all(context.temp_allocator)
			dq_finish(w.queue)
			continue
		}
		// job.dir is not freed: the directory's Ignore_Node keeps it as its dir, and the
		// subdirectories queued under that node strip their paths against it after this
		// call returns (the nodes themselves are never freed either)
		walk_dir(w, job.ig, job.dir, job.depth)
		free_all(context.temp_allocator)
		dq_finish(w.queue)
	}
}

walker_emit :: proc(w: ^Walker, hay: Haystack) {
	if w.collect {
		append(&w.sorted, hay)
	} else if w.cons != nil {
		consume(w.cons, hay)
	} else if w.queue != nil {
		// a parallel walk's root files (and stdin), from the main thread, which searches
		// nothing itself: they wait on the stack with the directories
		dq_push(w.queue, Dir_Job{file = true, hay = hay})
	} else {
		chan.send(w.sh.jobs, hay)
	}
}

ignore_message :: proc(msg: string) {
	if global_hi != nil && (global_hi.no_ignore_messages || global_hi.no_messages) { return }
	b: strings.Builder
	strings.write_string(&b, "grepper: ")
	strings.write_string(&b, msg)
	strings.write_byte(&b, '\n')
	os.write(os.stderr, b.buf[:])
	strings.builder_destroy(&b)
}

global_hi: ^Hi_Args

// WalkBuilder::skip_stdout: in search mode, the file stdout is redirected to (if it is one),
// which the walk does not search; a path given on the command line is still searched
skip_stdout: Maybe(File_Ident)

walk_dir :: proc(w: ^Walker, ig: ^Ignore_Node, dir: string, depth: int) {
	sh := w.sh
	h := sh.h
	if sync.atomic_load(&sh.quit) { return }
	if md, ok := h.max_depth.?; ok && depth >= md { return }
	entries, ok := list_dir(dir)
	if !ok {
		err_message(sh, haystack_path(sh, dir), ": ", os_error_message(os.General_Error.Not_Exist))
		return
	}
	defer {
		for e in entries { delete(e.name) }
		delete(entries)
	}
	present: Ignore_Files
	for e in entries {
		switch e.name {
		case ".git": present += {.Git}
		case ".jj": present += {.Jj}
		case ".gitignore": present += {.Gitignore}
		case ".ignore": present += {.Ignore}
		case ".rgignore": present += {.Rgignore}
		}
	}
	node := ignore_add_child(ig, dir, present)
	if s, has := h.sort.?; has && s.kind == .Path && !s.reverse {
		slice.sort_by(entries[:], proc(a, b: Dir_Entry) -> bool { return a.name < b.name })
	}
	for e in entries {
		if sync.atomic_load(&sh.quit) { return }
		// the matching's scratch (stripped paths, candidates) lives in the temporary
		// allocator; nothing in it outlives one entry
		free_all(context.temp_allocator)
		if len(e.name) == 0 { continue }
		path := join(dir, e.name)
		is_dir, is_file := e.is_dir, e.is_file
		size := e.size
		// a symlink not followed is neither a file nor a directory: it goes through the ignore
		// rules, the stdout check and --max-filesize as any entry (ripgrep's walk yields it),
		// then the haystack filter drops it
		if e.is_link && !h.follow {
			is_dir, is_file = false, false
			if h.max_filesize != nil {
				// DirEntry::metadata without following: the link's own size
				if ls, ok := link_size(path, e); ok { size = ls }
			}
		} else if e.is_link {
			fi, err := os.stat(path, context.temp_allocator)
			if err != nil {
				// walkdir's error for a link it cannot follow, with the path ripgrep adds in
				// front (the one-thread form at any thread count, as for roots: PARITY B6)
				p := haystack_path(sh, path)
				err_message(sh, p, ": IO error for operation on ", p, ": ", os_error_message(err))
				delete(path)
				continue
			}
			is_dir, is_file = fi.type == .Directory, fi.type == .Regular
			size = u64(max(fi.size, 0))
		}
		hidden := e.name[0] == '.' || e.is_hidden
		im := ignore_matched_entry(node, path, is_dir, hidden)
		// should_skip_entry's debug lines
		if log_debug_on() && im.verdict != .None {
			log_debug("ignore::walk", strings.concatenate({"ignoring " if im.verdict == .Ignore else "whitelisting ", haystack_path(sh, path), ": ", ignore_match_debug(node, im)}, context.temp_allocator))
		}
		if im.verdict == .Ignore {
			delete(path)
			continue
		}
		if so, has := skip_stdout.?; has {
			// the entry's inode only when it is the entry itself (a followed link is the
			// target's)
			equal, perr := path_equals(path, 0 if e.is_link else e.ino, so)
			if perr != "" {
				err_message(sh, haystack_path(sh, path), ": ", perr)
				delete(path)
				continue
			}
			if equal {
				delete(path)
				continue
			}
		}
		if !is_dir && !e.size_ok && !e.is_link && h.max_filesize != nil {
			// a lister that gives no size (readdir): stat only when --max-filesize needs it
			if fi, err := os.stat(path, context.temp_allocator); err == nil { size = u64(max(fi.size, 0)) }
		}
		if !is_dir {
			if mf, has := h.max_filesize.?; has && size > mf {
				log_debug("ignore::walk", fmt.tprintf("ignoring %s: %d bytes", haystack_path(sh, path), size))
				delete(path)
				continue
			}
		}
		if is_dir {
			if h.follow && is_loop(w, path) {
				err_message(sh, "File system loop found: ", haystack_path(sh, path), " points to an ancestor ", loop_ancestor)
				delete(path)
				continue
			}
			if h.one_file_system && !same_file_system(w, path) {
				delete(path)
				continue
			}
			if w.queue != nil {
				dq_push(w.queue, Dir_Job{ig = node, dir = path, depth = depth + 1})
				continue
			}
			if h.follow { append(&w.ancestors, canonical(path)) }
			walk_dir(w, node, path, depth + 1)
			if h.follow { pop(&w.ancestors) }
			delete(path)
		} else if is_file {
			if w.queue != nil {
				// as in WalkParallel every entry goes on the stack, so that the files of one
				// large directory spread over the threads (/usr/share/man/man3 holds 9,790
				// of /usr/share's 26,398 files)
				dq_push(w.queue, Dir_Job{dir = path, file = true, owned = true, hay = Haystack{path = haystack_path(sh, path)}})
				continue
			}
			w.emit(w, Haystack{path = haystack_path(sh, path)})
			// searched by now, unless it was collected or sent to another thread
			if w.cons != nil && !w.collect { delete(path) }
		} else {
			// HaystackBuilder::build: an entry that is not a file is not searched, and one that
			// is not a directory either (a link to one counts as one) is logged
			if log_debug_on() && !(e.is_link && os.is_dir(path)) {
				if msg := haystack_filter_debug(path); msg != "" {
					log_debug("grepper::haystack", strings.concatenate({"ignoring ", haystack_path(sh, path), ": failed to pass haystack filter: ", msg}, context.temp_allocator))
				}
			}
			delete(path)
		}
	}
}

loop_ancestor: string

canonical :: proc(p: string) -> string {
	abs, err := os.get_absolute_path(p, context.allocator)
	if err != nil { return p }
	// a followed link resolves to its target; Odin's absolute path does not resolve links,
	// so the link's target is read when there is one
	if t, terr := os.read_link(abs, context.allocator); terr == nil && t != "" {
		if ta, e := os.get_absolute_path(t, context.allocator); e == nil { return ta }
		return t
	}
	return abs
}

is_loop :: proc(w: ^Walker, path: string) -> bool {
	c := canonical(path)
	for a in w.ancestors {
		if a == c {
			loop_ancestor = a
			return true
		}
	}
	return false
}

root_device: u64

same_file_system :: proc(w: ^Walker, path: string) -> bool {
	return device_of(path) == root_device
}

// the walk over every root path; haystacks go to the workers (or to w.sorted first)
walk_roots :: proc(w: ^Walker) {
	sh := w.sh
	h := sh.h
	for path in h.paths {
		if sync.atomic_load(&sh.quit) { break }
		if path == "-" {
			w.emit(w, Haystack{path = "<stdin>", explicit = true, is_stdin = true})
			continue
		}
		fi, err := os.stat(path, context.allocator)
		if err != nil {
			// walkdir's error for the root, with the path ripgrep adds in front
			err_message(sh, path, ": IO error for operation on ", path, ": ", stat_error_message(path, err))
			clear(&w.parents_cache)      // ripgrep drops the previous root's chain here
			continue
		}
		if fi.type == .Directory {
			ig := ignore_add_parents(w.root_ig, path, &w.parents_cache)
			if h.one_file_system { root_device = device_of(path) }
			if h.follow {
				clear(&w.ancestors)
				append(&w.ancestors, canonical(path))
			}
			if w.queue != nil {
				dq_push(w.queue, Dir_Job{ig = ig, dir = strings.clone(path), depth = 0})
			} else {
				walk_dir(w, ig, path, 0)
			}
		} else {
			clear(&w.parents_cache)
			w.emit(w, Haystack{path = path, explicit = true})
		}
		os.file_info_delete(fi, context.allocator)
	}
}

// --sort/--sortr other than ascending paths: every haystack collected, then sorted stably
sort_haystacks :: proc(hays: []Haystack, s: Sort_Mode) {
	Keyed :: struct { hay: Haystack, t: i64, ok: bool }
	keyed := make([]Keyed, len(hays), context.temp_allocator)
	for hy, i in hays {
		keyed[i].hay = hy
		if s.kind == .Path { continue }
		fi, err := os.stat(hy.path, context.temp_allocator)
		if err != nil { continue }
		switch s.kind {
		case .Last_Modified: keyed[i].t = time.to_unix_nanoseconds(fi.modification_time)
		case .Last_Accessed: keyed[i].t = time.to_unix_nanoseconds(fi.access_time)
		case .Created: keyed[i].t = time.to_unix_nanoseconds(fi.creation_time)
		case .Path:
		}
		keyed[i].ok = true
	}
	if s.kind == .Path {
		// reverse path order (Path's component-wise comparison)
		slice.stable_sort_by(keyed, proc(a, b: Keyed) -> bool { return path_less(b.hay.path, a.hay.path) })
	} else if s.reverse {
		slice.stable_sort_by(keyed, proc(a, b: Keyed) -> bool {
			if a.ok && b.ok { return a.t > b.t }
			return !a.ok && b.ok      // errors first when reversed
		})
	} else {
		slice.stable_sort_by(keyed, proc(a, b: Keyed) -> bool {
			if a.ok && b.ok { return a.t < b.t }
			return a.ok && !b.ok      // errors last
		})
	}
	for k, i in keyed { hays[i] = k.hay }
}

// std::path::Path's ordering: component by component, the components of path_components
// read in place. Building both arrays on every comparison kept them all in the temporary
// allocator until the first file was consumed: --sortr path over 41,224 files peaked at
// 838 MB, rg 21 MB
path_less :: proc(a, b: string) -> bool {
	ai := Component_Iter{p = a, first = true}
	bi := Component_Iter{p = b, first = true}
	for {
		ac, aok := component_next(&ai)
		bc, bok := component_next(&bi)
		if !aok || !bok { return !aok && bok }
		if ac != bc { return ac < bc }
	}
}

// path_components one at a time: the first separator run is a component (its first byte),
// later runs separate; "." is dropped unless it is the first component
Component_Iter :: struct {
	p:     string,
	i:     int,
	first: bool,
	n:     int,
}

component_next :: proc(it: ^Component_Iter) -> (c: string, ok: bool) {
	p := it.p
	for it.i < len(p) {
		if p[it.i] == '/' || p[it.i] == '\\' {
			start := it.i
			for it.i < len(p) && (p[it.i] == '/' || p[it.i] == '\\') { it.i += 1 }
			if it.first {
				it.first = false
				it.n += 1
				return p[start:start + 1], true
			}
			continue
		}
		j := it.i
		for j < len(p) && p[j] != '/' && p[j] != '\\' { j += 1 }
		c = p[it.i:j]
		was_first := it.first
		it.first = false
		it.i = j
		if c != "." || (was_first && it.n == 0) {
			it.n += 1
			return c, true
		}
	}
	return "", false
}

walk_config :: proc(h: ^Hi_Args) -> ^Ignore_Shared {
	c := new(Ignore_Shared)
	c.opts = Ignore_Opts{
		hidden = !h.hidden,
		ignore = !h.no_ignore_dot,
		parents = !h.no_ignore_parent,
		git_global = !h.no_ignore_vcs && !h.no_ignore_global,
		git_ignore = !h.no_ignore_vcs,
		git_exclude = !h.no_ignore_vcs && !h.no_ignore_exclude,
		require_git = !h.no_require_git,
		ignore_case_insensitive = h.ignore_file_case_insensitive,
	}
	// the names live in static storage: a slice literal here would point into this
	// procedure's stack frame, gone once the walk reads it (a latent bug: the walk saw garbage
	// for .rgignore once walk_config moved before the matcher)
	@(static, rodata) CUSTOM_NAMES := [1]string{".rgignore"}
	if !h.no_ignore_dot { c.opts.custom_names = CUSTOM_NAMES[:] }
	c.messages = ignore_message
	c.overrides = h.overrides
	c.types = &h.types
	if !h.no_ignore_files {
		// rooted at the working directory (fix over 14.1.1, ripgrep 15.0.0's #3179)
		cwd, _ := os.get_working_directory(context.allocator)
		for p in h.ignore_file {
			g := gitignore_new(cwd)
			read, errs := gitignore_add_file(g, p)
			if !read {
				ignore_message(strings.concatenate({p, ": ", os_error_message(os.General_Error.Not_Exist)}))
			}
			for e in errs { ignore_message(strings.concatenate({p, ": ", e})) }
			gitignore_log_built(g)
			append(&c.explicit, g)
		}
	}
	load_global_gitignore(c)
	return c
}

// search (or list, with --files) every path: files directly, directories walked; returns
// whether anything matched
run_walk :: proc(h: ^Hi_Args, m: ^Matcher, files_mode: bool, cfg_in: ^Ignore_Shared = nil) -> bool {
	started := time.tick_now()
	global_hi = h
	sh := Shared{h = h, m = m, files_mode = files_mode}
	cfg := cfg_in if cfg_in != nil else walk_config(h)
	w := Walker{sh = &sh, cfg = cfg, root_ig = ignore_root(cfg), emit = walker_emit}
	if s, has := h.sort.?; has && !(s.kind == .Path && !s.reverse) {
		w.collect = true
	}
	parallel := h.threads > 1 && !w.collect && h.sort == nil && !h.follow && !h.one_file_system
	// a walk on one thread with several searchers: the files go over a channel (-L and
	// --one-file-system; --sort forces one thread)
	channel := h.threads > 1 && !parallel
	workers: []^thread.Thread
	main_cons: Consumer
	if channel {
		ch, _ := chan.create_buffered(chan.Chan(Haystack), 1024, context.allocator)
		sh.jobs = ch
		n := 1 if files_mode else h.threads
		workers = make([]^thread.Thread, n)
		for i in 0 ..< n {
			// each worker with its own context: its own temporary allocator
			workers[i] = thread.create_and_start_with_poly_data(&sh, consumer_thread)
		}
	} else if !parallel {
		consumer_init(&main_cons, &sh, files_mode)
		w.cons = &main_cons
	}
	if parallel {
		// the roots are queued in order, then walked by h.threads threads
		q := new(Dir_Queue)
		w.queue = q
		walk_roots(&w)
		walkers := make([]^thread.Thread, h.threads)
		copies := make([]Walker, h.threads)
		for i in 0 ..< h.threads {
			copies[i] = w
			copies[i].parents_cache = {}
			walkers[i] = thread.create_and_start_with_poly_data(&copies[i], walk_thread)
		}
		for t in walkers {
			thread.join(t)
			thread.destroy(t)
		}
	} else {
		walk_roots(&w)
	}
	if w.collect {
		sort_haystacks(w.sorted[:], h.sort.?)
		for hay in w.sorted {
			if sync.atomic_load(&sh.quit) { break }
			if channel { chan.send(sh.jobs, hay) } else { consume(&main_cons, hay) }
		}
	}
	if channel {
		chan.close(sh.jobs)
		for t in workers {
			thread.join(t)
			thread.destroy(t)
		}
	} else if !parallel {
		consumer_done(&main_cons)
	}
	if h.has_implicit_path && !sh.searched && !files_mode {
		err_message(&sh, "No files were searched, which means ripgrep probably applied a filter you didn't expect.\nRunning with --debug will show why files are being skipped.")
	}
	// the stats' write errors are ignored, as print_stats' callers do
	if h.stats && !files_mode {
		o: Out
		print_stats(&o, h.mode.search, sh.stats, time.tick_since(started))
		// with several threads the buffer writer adds the file separator before it
		if sep, has := h.file_separator.?; has && h.threads > 1 && sh.printed && len(o.buf) > 0 {
			write_stdout(transmute([]u8)sep)
			write_stdout([]u8{'\n'})
		}
		write_stdout(o.buf[:])
	}
	return sh.matched
}

device_of :: proc(p: string) -> u64 {
	fi, err := os.stat(p, context.temp_allocator)
	if err != nil { return 0 }
	return fi.device
}
// main.rs's print_stats: a JSON summary message, or the text block
print_stats :: proc(o: ^Out, mode: Search_Mode, st: Stats, elapsed: time.Duration) {
	if mode == .JSON {
		out_str(o, `{"data":{"elapsed_total":{"human":"`)
		write_seconds(o, i64(elapsed))
		out_str(o, `s","nanos":`)
		out_decimal(o, u64(i64(elapsed) % 1_000_000_000))
		out_str(o, `,"secs":`)
		out_decimal(o, u64(i64(elapsed) / 1_000_000_000))
		out_str(o, `},"stats":{"bytes_printed":`)
		out_decimal(o, st.bytes_printed)
		out_str(o, `,"bytes_searched":`)
		out_decimal(o, st.bytes_searched)
		out_str(o, `,"elapsed":{"human":"`)
		write_seconds(o, st.elapsed_ns)
		out_str(o, `s","nanos":`)
		out_decimal(o, u64(st.elapsed_ns % 1_000_000_000))
		out_str(o, `,"secs":`)
		out_decimal(o, u64(st.elapsed_ns / 1_000_000_000))
		out_str(o, `},"matched_lines":`)
		out_decimal(o, st.matched_lines)
		out_str(o, `,"matches":`)
		out_decimal(o, st.matches)
		out_str(o, `,"searches":`)
		out_decimal(o, st.searches)
		out_str(o, `,"searches_with_match":`)
		out_decimal(o, st.searches_with_match)
		out_str(o, "}},\"type\":\"summary\"}\n")
		return
	}
	line :: proc(o: ^Out, n: u64, what: string) {
		out_decimal(o, n)
		out_str(o, what)
	}
	out_str(o, "\n")
	line(o, st.matches, " matches\n")
	line(o, st.matched_lines, " matched lines\n")
	line(o, st.searches_with_match, " files contained matches\n")
	line(o, st.searches, " files searched\n")
	line(o, st.bytes_printed, " bytes printed\n")
	line(o, st.bytes_searched, " bytes searched\n")
	write_seconds(o, st.elapsed_ns)
	out_str(o, " seconds spent searching\n")
	write_seconds(o, i64(elapsed))
	out_str(o, " seconds\n")
}
