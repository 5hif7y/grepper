// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
#+build !windows
package grepper

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/linux"
import "core:sys/posix"

Dir_Entry :: struct {
	name:      string,
	is_dir:    bool,
	is_file:   bool,
	is_link:   bool,
	is_hidden: bool,   // always false: on Unix only the leading '.' hides
	size:      u64,
	size_ok:   bool,   // false: not read (the walk stats the file when it needs the size)
	ino:       u64,    // d_ino, for the comparison with stdout's file
}

// A directory's entries from opendir/readdir alone, as walkdir reads them: the name and the
// type readdir gives (d_type), with no stat per entry; only when the file system leaves the
// type unknown is the entry lstat'ed. Odin's os.read_directory stats every entry, which made
// a walk of /usr/share (26,398 files) take 352 ms where rg -j1 takes 72.
list_dir :: proc(dir: string, allocator := context.allocator) -> (out: [dynamic]Dir_Entry, ok: bool) {
	cdir := strings.clone_to_cstring(dir, context.temp_allocator)
	d := posix.opendir(cdir)
	if d == nil { return out, false }
	defer posix.closedir(d)
	out = make([dynamic]Dir_Entry, allocator)
	for {
		e := posix.readdir(d)
		if e == nil { break }
		name := string(cstring(raw_data(e.d_name[:])))
		if name == "." || name == ".." { continue }
		ent := Dir_Entry{name = strings.clone(name, allocator), ino = u64(e.d_ino)}
		t := e.d_type
		if t == .UNKNOWN {
			path := strings.clone_to_cstring(path_join_tmp(dir, name), context.temp_allocator)
			st: posix.stat_t
			if posix.lstat(path, &st) == .OK {
				switch {
				case posix.S_ISDIR(st.st_mode): t = .DIR
				case posix.S_ISREG(st.st_mode): t = .REG
				case posix.S_ISLNK(st.st_mode): t = .LNK
				}
				ent.size, ent.size_ok = u64(max(st.st_size, 0)), true
			}
		}
		ent.is_dir, ent.is_file, ent.is_link = t == .DIR, t == .REG, t == .LNK
		append(&out, ent)
	}
	return out, true
}

@(private = "file")
path_join_tmp :: proc(dir, name: string) -> string {
	if len(dir) > 0 && dir[len(dir) - 1] == '/' { return strings.concatenate({dir, name}, context.temp_allocator) }
	return strings.concatenate({dir, "/", name}, context.temp_allocator)
}

// haystack.rs's filter message for a walked entry that is neither a file nor a directory (a
// symlink not followed, a FIFO, a socket): std's Debug of its FileType and Metadata, the
// metadata as statx gives it without following links. "" when it cannot be read.
haystack_filter_debug :: proc(path: string) -> string {
	when ODIN_OS != .Linux {
		return ""
	} else {
		cpath := strings.clone_to_cstring(path, context.temp_allocator)
		st: linux.Statx
		if linux.statx(linux.AT_FDCWD, cpath, {.SYMLINK_NOFOLLOW}, {.TYPE, .MODE, .NLINK, .UID, .GID, .ATIME, .MTIME, .CTIME, .INO, .SIZE, .BLOCKS, .BTIME}, &st) != .NONE { return "" }
		mode := transmute(u32)st.mode
		fmt_type := mode & 0o170000
		// (built without fmt, which reads a brace as an option)
		tf :: proc(x: bool) -> string { return "true" if x else "false" }
		ft := strings.concatenate({"FileType { is_file: ", tf(fmt_type == 0o100000), ", is_dir: ", tf(fmt_type == 0o040000), ", is_symlink: ", tf(fmt_type == 0o120000), ", .. }"}, context.temp_allocator)
		// the mode as `ls -l` shows it
		kind: u8
		switch fmt_type {
		case 0o010000: kind = 'p'
		case 0o020000: kind = 'c'
		case 0o040000: kind = 'd'
		case 0o060000: kind = 'b'
		case 0o100000: kind = '-'
		case 0o120000: kind = 'l'
		case 0o140000: kind = 's'
		case: kind = '?'
		}
		ls: [10]u8
		ls[0] = kind
		bits := "rwxrwxrwx"
		for i in 0 ..< 9 { ls[1 + i] = bits[i] if mode & (1 << u32(8 - i)) != 0 else '-' }
		if mode & 0o4000 != 0 { ls[3] = 's' if ls[3] == 'x' else 'S' }
		if mode & 0o2000 != 0 { ls[6] = 's' if ls[6] == 'x' else 'S' }
		if mode & 0o1000 != 0 { ls[9] = 't' if ls[9] == 'x' else 'T' }
		b: strings.Builder
		strings.builder_init(&b, context.temp_allocator)
		strings.write_string(&b, "file type: Some(")
		strings.write_string(&b, ft)
		strings.write_string(&b, "), metadata: Ok(Metadata { file_type: ")
		strings.write_string(&b, ft)
		strings.write_string(&b, ", permissions: Permissions(FilePermissions { mode: 0o")
		strings.write_string(&b, fmt.tprintf("%06o", mode))
		strings.write_string(&b, " (")
		strings.write_string(&b, string(ls[:]))
		strings.write_string(&b, ") }), len: ")
		strings.write_string(&b, fmt.tprintf("%d", st.size))
		ts :: proc(b: ^strings.Builder, name: string, t: linux.Statx_Timestamp) {
			strings.write_string(b, ", ")
			strings.write_string(b, name)
			strings.write_string(b, ": SystemTime { tv_sec: ")
			strings.write_string(b, fmt.tprintf("%d", t.sec))
			strings.write_string(b, ", tv_nsec: ")
			strings.write_string(b, fmt.tprintf("%d", t.nsec))
			strings.write_string(b, " }")
		}
		ts(&b, "modified", st.mtime)
		ts(&b, "accessed", st.atime)
		if .BTIME in st.mask { ts(&b, "created", st.btime) }
		strings.write_string(&b, ", .. })")
		return strings.to_string(b)
	}
}

// DirEntry::metadata of a symlink not followed (lstat): the link's own size
link_size :: proc(path: string, e: Dir_Entry) -> (u64, bool) {
	st: posix.stat_t
	if posix.lstat(strings.clone_to_cstring(path, context.temp_allocator), &st) != .OK { return 0, false }
	return u64(max(st.st_size, 0)), true
}

// the error std::fs::metadata reports: errno's, which os.Error keeps
stat_error_message :: proc(path: string, err: os.Error) -> string { return os_error_message(err) }
