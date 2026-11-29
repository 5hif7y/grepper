// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
#+build windows
package grepper

import win32 "core:sys/windows"

// same-file's Handle on Windows: the volume's serial number and the file's index
File_Ident :: struct {
	volume: u32,
	index:  u64,
}

@(private = "file")
ident_of :: proc(h: win32.HANDLE) -> (id: File_Ident, is_dir: bool, ok: bool) {
	info: win32.BY_HANDLE_FILE_INFORMATION
	if !win32.GetFileInformationByHandle(h, &info) { return }
	id = File_Ident{info.dwVolumeSerialNumber, u64(info.nFileIndexHigh) << 32 | u64(info.nFileIndexLow)}
	return id, info.dwFileAttributes & win32.FILE_ATTRIBUTE_DIRECTORY != 0, true
}

// the ignore crate's stdout_handle: stdout's identity when it is a regular file. Fix over
// 14.1.1 (ripgrep 16.0.0's #3617, 138deed): std reports a pipe as a regular file on Windows,
// so a piped stdout made the walk open every file a second time to compare it; only a disk
// file (GetFileType) is kept now
stdout_ident :: proc() -> Maybe(File_Ident) {
	h := win32.GetStdHandle(win32.STD_OUTPUT_HANDLE)
	if h == nil || h == win32.INVALID_HANDLE_VALUE { return nil }
	if win32.GetFileType(h) != win32.FILE_TYPE_DISK { return nil }
	id, is_dir, ok := ident_of(h)
	if !ok || is_dir { return nil }
	return id
}

// path_equals: whether the entry is the file stdout writes to, from the path opened as
// same-file opens it (read access, FILE_FLAG_BACKUP_SEMANTICS so directories open too).
// "" or the open's error.
path_equals :: proc(path: string, ino: u64, h: File_Ident) -> (equal: bool, err: string) {
	wpath := win32.utf8_to_wstring(path, context.temp_allocator)
	f := win32.CreateFileW(wpath, win32.GENERIC_READ, win32.FILE_SHARE_READ | win32.FILE_SHARE_WRITE | win32.FILE_SHARE_DELETE,
	                       nil, win32.OPEN_EXISTING, win32.FILE_FLAG_BACKUP_SEMANTICS, nil)
	if f == win32.INVALID_HANDLE_VALUE { return false, win_error_message(win32.GetLastError()) }
	defer win32.CloseHandle(f)
	id, _, ok := ident_of(f)
	if !ok { return false, win_error_message(win32.GetLastError()) }
	return id == h, ""
}
