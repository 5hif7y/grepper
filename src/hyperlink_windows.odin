// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
#+build windows
package grepper

import "core:strings"
import win32 "core:sys/windows"

foreign import kernel32 "system:Kernel32.lib"

@(default_calling_convention = "system")
foreign kernel32 {
	GetComputerNameExW :: proc(NameType: i32, lpBuffer: [^]u16, nSize: ^u32) -> win32.BOOL ---
}

// COMPUTER_NAME_FORMAT's ComputerNamePhysicalDnsHostname (winapi-util's PhysicalDnsHostname)
COMPUTER_NAME_PHYSICAL_DNS_HOSTNAME :: 5

// HyperlinkPath::from_path on Windows: Path::canonicalize (CreateFileW with
// FILE_FLAG_BACKUP_SEMANTICS, then GetFinalPathNameByHandleW with VOLUME_NAME_DOS), which
// gives \\?\C:\dir\file or \\?\UNC\server\dir\file; the prefix dropped, UNC's but for its
// backslash, and a / put first. Not when the path is not valid UTF-16.
canonical_hyperlink_path :: proc(path: string) -> (out: []u8, ok: bool) {
	wpath := win32.utf8_to_wstring(path, context.temp_allocator)
	h := win32.CreateFileW(wpath, 0, win32.FILE_SHARE_READ | win32.FILE_SHARE_WRITE | win32.FILE_SHARE_DELETE,
	                       nil, win32.OPEN_EXISTING, win32.FILE_FLAG_BACKUP_SEMANTICS, nil)
	if h == win32.INVALID_HANDLE_VALUE { return }
	defer win32.CloseHandle(h)
	buf := make([]u16, 512, context.temp_allocator)
	for {
		n := win32.GetFinalPathNameByHandleW(h, cstring16(raw_data(buf)), u32(len(buf)), win32.VOLUME_NAME_DOS)
		if n == 0 { return }
		if int(n) < len(buf) {
			buf = buf[:n]
			break
		}
		buf = make([]u16, int(n), context.temp_allocator)
	}
	// unpaired surrogates: to_str fails in ripgrep
	for i := 0; i < len(buf); i += 1 {
		c := buf[i]
		if c >= 0xd800 && c < 0xdc00 {
			if i + 1 >= len(buf) || buf[i + 1] < 0xdc00 || buf[i + 1] >= 0xe000 { return }
			i += 1
		} else if c >= 0xdc00 && c < 0xe000 {
			return
		}
	}
	s, err := win32.utf16_to_utf8(buf, context.temp_allocator)
	if err != nil { return }
	if !strings.has_prefix(s, `\\?\`) { return }
	s = s[4:]
	if strings.has_prefix(s, `UNC\`) { s = s[3:] }
	return transmute([]u8)strings.concatenate({"/", s}, context.temp_allocator), true
}

// grep-cli's hostname on Windows: GetComputerNameExW(ComputerNamePhysicalDnsHostname), or
// nothing when it fails or is not valid UTF-16
platform_hostname :: proc() -> Maybe(string) {
	n: u32 = 0
	GetComputerNameExW(COMPUTER_NAME_PHYSICAL_DNS_HOSTNAME, nil, &n)
	if n == 0 { return nil }
	buf := make([]u16, n)
	if !GetComputerNameExW(COMPUTER_NAME_PHYSICAL_DNS_HOSTNAME, raw_data(buf), &n) { return nil }
	// kept for the whole run (utf16_to_utf8 takes the temp allocator, freed after each file)
	s, err := win32.utf16_to_utf8(buf[:n], context.allocator)
	if err != nil { return nil }
	return s
}
