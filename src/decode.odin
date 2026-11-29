// Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
package grepper

import "core:os"

// encoding_rs_io 0.1.7's DecodeReaderBytes, as grep-searcher builds it (Searcher::new):
// utf8_passthru, strip_bom and bom_sniffing from the searcher's BOM sniffing, bom_override on,
// over an 8 KiB buffer. Every read grep-searcher makes goes through it: the BomPeeker reads
// the first three bytes and hands them out alone (the first read returns at most those), a
// UTF-8 BOM is stripped with no decoder, a UTF-16 BOM brings its decoder (src/encoding.odin).
// Ported read for read, since the chunks each read returns are what the line buffer's fills
// and binary detection see.

DECODE_BUFFER_SIZE :: 8 * (1 << 10)

@(private="file")
TINY_BUFFER_SIZE :: 7

// what the reader reads from: a file or stdin, or a slice (a memory map that needs
// transcoding: search_slice hands it to search_reader as an io::Read)
Byte_Source :: struct {
	file:     Hay_File,
	data:     []u8,
	pos:      int,
	is_slice: bool,
	// stdin: Rust's StdinLock is a BufReader of STDIN_BUF_SIZE, so a read smaller than it is
	// served from one OS read of up to that size, and a larger one bypasses it only when
	// nothing is buffered
	stdin_buf: []u8,
	bpos, bfilled: int,
	// -z: a decompression command's stdout (src/decompress.odin), or a file whose first bytes
	// were read to look for a magic number, handed out alone by the first read (PassthruReader)
	cmd:        ^Command_Reader,
	header:     [8]u8,
	header_len: int,
	header_pos: int,
	// --max-bytes (Read::take): with limited, the bytes still to hand out
	limited:    bool,
	remaining:  i64,
}

// std::sys::stdio's STDIN_BUF_SIZE: on Windows MAX_BUFFER_SIZE / 2 * 3 (room for a console's
// UTF-16 read decoded to UTF-8), elsewhere DEFAULT_BUF_SIZE
STDIN_BUF_SIZE :: 8192 / 2 * 3 when ODIN_OS == .Windows else 8 * (1 << 10)

@(private="file")
source_read :: proc(s: ^Byte_Source, buf_in: []u8) -> (n: int, err: os.Error) {
	buf := buf_in
	if s.limited {
		if s.remaining <= 0 { return 0, nil }
		if i64(len(buf)) > s.remaining { buf = buf[:s.remaining] }
	}
	n, err = source_read_raw(s, buf)
	if s.limited { s.remaining -= i64(n) }
	return
}

@(private="file")
source_read_raw :: proc(s: ^Byte_Source, buf: []u8) -> (n: int, err: os.Error) {
	if s.is_slice {
		n = min(len(buf), len(s.data) - s.pos)
		copy(buf[:n], s.data[s.pos:s.pos + n])
		s.pos += n
		return n, nil
	}
	if len(buf) == 0 { return 0, nil }
	if s.cmd != nil { return command_reader_read(s.cmd, buf) }
	if s.header_pos < s.header_len {
		n = min(len(buf), s.header_len - s.header_pos)
		copy(buf[:n], s.header[s.header_pos:s.header_pos + n])
		s.header_pos += n
		return n, nil
	}
	if s.stdin_buf != nil {
		// BufReader::read
		if s.bpos >= s.bfilled && len(buf) >= len(s.stdin_buf) {
			return os_read(s.file, buf)
		}
		if s.bpos >= s.bfilled {
			s.bfilled = os_read(s.file, s.stdin_buf) or_return
			s.bpos = 0
		}
		n = min(len(buf), s.bfilled - s.bpos)
		copy(buf[:n], s.stdin_buf[s.bpos:s.bpos + n])
		s.bpos += n
		return n, nil
	}
	return os_read(s.file, buf)
}

@(private="file")
os_read :: proc(f: Hay_File, buf: []u8) -> (n: int, err: os.Error) {
	n, err = hay_read(f, buf)
	if err == .EOF || err == .Broken_Pipe { err = nil }
	return
}

// BomPeeker (util.rs)
@(private="file")
Bom_Peeker :: struct {
	src:    Byte_Source,
	strip:  bool,
	bom:    [3]u8,
	bom_len: int,
	peeked: bool,
	nread:  int,
}

@(private="file")
peek_bom :: proc(p: ^Bom_Peeker) -> (err: os.Error) {
	if p.peeked { return nil }
	p.peeked = true
	// read_full
	for p.bom_len < 3 {
		n := source_read(&p.src, p.bom[p.bom_len:]) or_return
		if n == 0 { break }
		p.bom_len += n
	}
	return nil
}

// PossibleBom::as_slice
@(private="file")
bom_as_slice :: proc(p: ^Bom_Peeker, keep: bool) -> []u8 {
	s := p.bom[:p.bom_len]
	if keep || len(s) <= 1 { return s }
	if (s[0] == 0xFF && s[1] == 0xFE) || (s[0] == 0xFE && s[1] == 0xFF) { return s[2:] }
	if len(s) == 3 && s[0] == 0xEF && s[1] == 0xBB && s[2] == 0xBF { return s[:0] }
	return s
}

// PossibleBom::encoding: only with three bytes read
@(private="file")
bom_encoding :: proc(p: ^Bom_Peeker) -> (Encoding, bool) {
	s := bom_as_slice(p, true)
	if len(s) < 3 { return {}, false }
	enc, _, ok := encoding_for_bom(s)
	return enc, ok
}

@(private="file")
peeker_read :: proc(p: ^Bom_Peeker, buf: []u8) -> (n: int, err: os.Error) {
	if p.nread < 3 {
		peek_bom(p) or_return
		bom := bom_as_slice(p, !p.strip)
		if p.nread < len(bom) {
			rest := bom[p.nread:]
			n = min(len(buf), len(rest))
			copy(buf[:n], rest[:n])
			p.nread += n
			return n, nil
		}
	}
	n = source_read(&p.src, buf) or_return
	p.nread += n
	return n, nil
}

// TinyTranscoder (util.rs): for a caller buffer under 4 bytes
@(private="file")
Tiny :: struct {
	partial: [TINY_BUFFER_SIZE]u8,
	len, pos: int,
}

@(private="file")
tiny_transcode :: proc(t: ^Tiny, d: ^Decoder, src: []u8, last: bool) -> (nin, nout: int) {
	assert(t.pos >= t.len, "transcoder has unconsumed bytes")
	res, nr, nw := decode_to_utf8(d, src, t.partial[:], last)
	if last { assert(res == .Input_Empty, "input should be exhausted") }
	t.pos = 0
	t.len = nw
	return nr, nw
}

@(private="file")
tiny_read :: proc(t: ^Tiny, buf: []u8) -> int {
	if t.pos >= t.len { return 0 }
	n := min(len(buf), t.len - t.pos)
	copy(buf[:n], t.partial[t.pos:t.pos + n])
	t.pos += n
	return n
}

Decode_Reader :: struct {
	peeker:        Bom_Peeker,
	decoder:       Decoder,
	has_decoder:   bool,
	tiny:          Tiny,
	utf8_passthru: bool,
	buf:           []u8,
	pos, buflen:   int,
	has_detected:  bool,
	exhausted:     bool,
}

// DecodeReaderBytesBuilder::build_with_buffer, configured as grep-searcher configures it:
// encoding (when -E names one), utf8_passthru, strip_bom = bom_override... = bom_sniffing
decode_reader_init :: proc(r: ^Decode_Reader, src: Byte_Source, encoding: Maybe(Encoding), bom_sniffing: bool, buf: []u8) {
	assert(len(buf) >= 4, "DecodeReaderBytesBuilder: buffer is too small")
	r^ = {}
	r.peeker = Bom_Peeker{src = src, strip = bom_sniffing}
	if enc, ok := encoding.?; ok {
		r.decoder = decoder_new_with_bom_removal(enc)
		r.has_decoder = true
	}
	// no detection when sniffing is off; bom_override keeps it on with an explicit encoding
	r.has_detected = !bom_sniffing
	r.utf8_passthru = true
	r.buf = buf
}

decode_reader_read :: proc(r: ^Decode_Reader, buf: []u8) -> (n: int, err: os.Error) {
	detect(r) or_return
	if !r.has_decoder { return peeker_read(&r.peeker, buf) }
	return transcode(r, buf)
}

@(private="file")
detect :: proc(r: ^Decode_Reader) -> os.Error {
	if r.has_detected { return nil }
	r.has_detected = true
	peek_bom(&r.peeker) or_return
	if enc, ok := bom_encoding(&r.peeker); ok {
		// a UTF-8 BOM with UTF-8 passed through: no decoder (an explicit one stays)
		if enc == .UTF_8 && r.utf8_passthru { return nil }
		r.decoder = decoder_new_with_bom_removal(enc)
		r.has_decoder = true
	}
	return nil
}

@(private="file")
transcode :: proc(r: ^Decode_Reader, buf: []u8) -> (n: int, err: os.Error) {
	if r.exhausted || len(buf) == 0 { return 0, nil }
	if nw := tiny_read(&r.tiny, buf); nw > 0 { return nw, nil }
	if r.pos >= r.buflen { fill(r) or_return }
	if len(buf) < 4 { return tiny_transcode_read(r, buf) }
	for {
		_, nin, nout := decode_to_utf8(&r.decoder, r.buf[r.pos:r.buflen], buf, false)
		r.pos += nin
		if nout > 0 { return nout, nil }
		fill(r) or_return
		if r.buflen == 0 {
			_, _, nout = decode_to_utf8(&r.decoder, nil, buf, true)
			return nout, nil
		}
	}
}

@(private="file")
tiny_transcode_read :: proc(r: ^Decode_Reader, buf: []u8) -> (n: int, err: os.Error) {
	for {
		nin, nout := tiny_transcode(&r.tiny, &r.decoder, r.buf[r.pos:r.buflen], false)
		r.pos += nin
		if nout > 0 { return tiny_read(&r.tiny, buf), nil }
		fill(r) or_return
		if r.buflen == 0 {
			tiny_transcode(&r.tiny, &r.decoder, nil, true)
			return tiny_read(&r.tiny, buf), nil
		}
	}
}

@(private="file")
fill :: proc(r: ^Decode_Reader) -> os.Error {
	if r.pos < r.buflen {
		assert(r.buflen < len(r.buf), "internal buffer should never be exhausted")
		copy(r.buf[:r.buflen - r.pos], r.buf[r.pos:r.buflen])
		r.buflen -= r.pos
	} else {
		r.buflen = 0
	}
	r.pos = 0
	n := peeker_read(&r.peeker, r.buf[r.buflen:]) or_return
	r.buflen += n
	if r.buflen == 0 { r.exhausted = true }
	return nil
}

// Searcher::slice_needs_transcoding: an explicit encoding, or a BOM (slice_has_bom: UTF-16LE,
// UTF-16BE or UTF-8; the reader then strips a UTF-8 one)
slice_needs_transcoding :: proc(encoding: Maybe(Encoding), bom_sniffing: bool, slice: []u8) -> bool {
	if _, ok := encoding.?; ok { return true }
	if !bom_sniffing { return false }
	_, _, ok := encoding_for_bom(slice)
	return ok
}

// read_to_end through the reader: multi line mode reads the whole haystack
decode_read_all :: proc(r: ^Decode_Reader) -> (data: [dynamic]u8, err: os.Error) {
	chunk := make([]u8, 64 * 1024)
	defer delete(chunk)
	for {
		n, e := decode_reader_read(r, chunk)
		if e != nil {
			delete(data)
			return nil, e
		}
		if n == 0 { break }
		append(&data, ..chunk[:n])
	}
	return data, nil
}
