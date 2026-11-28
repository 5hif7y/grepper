#!/usr/bin/env python3
# Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
"""-z/--search-zip against ripgrep: stdout, stderr (its "rg:" prefix taken as grepper's) and the
exit code.

The archives are made here: gzip, bzip2, xz and LZMA by Python's own modules, compress's .Z by a
small LZW writer (9-bit codes only, so the inputs stay short), Brotli, Zstandard and LZ4 by
their command line tools when they are installed. Each case names its reference: rg 14.1.1
(--rg) for what grepper ports as it is, rg 16.0.0 (--rg16 or RG16) for the two fixes taken from
it: "--" before the path (#3222) and the magic number of a file no rule's name matches (#3342),
which also sends every other file through a reader whose first read returns 8 bytes; and
#3382, matches printed before an error kept in a search on threads. Cases
for a tool that is not installed, or for rg 16.0.0 when it is not given, are skipped and
counted.

usage: python tests/zip_compare.py [--grepper PATH] [--rg PATH] [--rg16 PATH] [-k SUBSTRING]
"""
import argparse
import bz2
import gzip
import lzma
import os
import re
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)

TEXT = b"alpha one\nbeta\nalpha two\n"
BIG = b"".join(b"line %06d %s\n" % (i, b"alpha" if i % 1000 == 7 else b"hay hay hay") for i in range(200000))
UTF16 = b"\xff\xfe" + "alpha été\nbeta\nalpha \U0001f600\n".encode("utf-16-le")
BINARY = b"alpha before\n" + b"x\n" * 40000 + b"\x00 alpha after\n"
# a NUL past the first 8 bytes and inside the first 64 KiB: mapped (rg 14.1.1), a walked file
# quits before printing anything; read in chunks, the first of 8 bytes, its first line prints
HEADER_NUL = b"alpha\nab" + b"cd\n" * 1000 + b"\x00alpha\n"


def lzw_z(data):
    """compress(1)'s .Z: block mode, 16-bit maximum, codes of 9 bits (inputs short enough that
    no code reaches 512, where compress widens them and pads to a group boundary)."""
    out = bytearray(b"\x1f\x9d\x90")
    table = {bytes([i]): i for i in range(256)}
    nxt, w, codes = 257, b"", []
    for c in data:
        wc = w + bytes([c])
        if wc in table:
            w = wc
        else:
            codes.append(table[w])
            table[wc] = nxt
            nxt += 1
            w = bytes([c])
    if w:
        codes.append(table[w])
    assert nxt < 512, "input too long for 9-bit codes"
    acc = bits = 0
    for code in codes:
        acc |= code << bits
        bits += 9
        while bits >= 8:
            out.append(acc & 0xFF)
            acc >>= 8
            bits -= 8
    if bits:
        out.append(acc & 0xFF)
    return bytes(out)


def tool_bytes(argv, data):
    exe = shutil.which(argv[0])
    if not exe:
        return None
    return subprocess.run([exe, *argv[1:]], input=data, capture_output=True, check=True).stdout


def archives():
    gz = gzip.compress(TEXT, mtime=0)
    files = {
        "t.txt": TEXT,
        "t.txt.gz": gz,
        "t.tgz": gz,
        "t.txt.bz2": bz2.compress(TEXT),
        "t.tbz2": bz2.compress(TEXT),
        "t.txt.xz": lzma.compress(TEXT),
        "t.txz": lzma.compress(TEXT),
        "t.txt.lzma": lzma.compress(TEXT, format=lzma.FORMAT_ALONE),
        "t.txt.Z": lzw_z(TEXT),
        "big.txt.gz": gzip.compress(BIG, mtime=0),
        "utf16.txt.gz": gzip.compress(UTF16, mtime=0),
        "binary.txt.gz": gzip.compress(BINARY, mtime=0),
        "trunc.gz": gz[:30],
        "corrupt.bz2": b"BZh91AY&SY" + b"\x00" * 40,
        "empty.gz": b"",
        "upper.GZ": gz,
        "a.tar.gz": gz,
        "-dash.gz": gz,
        # no rule's name: found by the magic number alone (rg 16.0.0)
        "magic_gz": gz,
        "magic_bz2": bz2.compress(TEXT),
        "magic_xz": lzma.compress(TEXT),
        "magic_z": lzw_z(TEXT),
        "magic_lzma": lzma.compress(TEXT, format=lzma.FORMAT_ALONE),   # none: searched as it is
        "plain": TEXT,
        "empty": b"",
        "short": b"ab\n",
        "header_nul.txt": HEADER_NUL,
    }
    for name, argv in [("t.txt.br", ["brotli", "-c"]), ("t.txt.zst", ["zstd", "-q", "-c"]), ("t.txt.zstd", ["zstd", "-q", "-c"]),
                       ("magic_zst", ["zstd", "-q", "-c"]), ("t.txt.lz4", ["lz4", "-c"]), ("magic_lz4", ["lz4", "-c"])]:
        b = tool_bytes(argv, TEXT)
        if b is not None:
            files[name] = b
    return files


# (name, args, reference: "14" or "16", files the case needs, stdin)
CASES = [
    ("gzip", ["-z", "-n", "alpha", "t.txt.gz"], "14", ["t.txt.gz"]),
    ("tgz", ["-z", "alpha", "t.tgz"], "14", ["t.tgz"]),
    ("bzip2", ["-z", "-b", "alpha", "t.txt.bz2"], "14", ["t.txt.bz2"]),
    ("tbz2", ["-z", "alpha", "t.tbz2"], "14", ["t.tbz2"]),
    ("xz", ["-z", "-c", "alpha", "t.txt.xz"], "14", ["t.txt.xz"]),
    ("txz", ["-z", "alpha", "t.txz"], "14", ["t.txz"]),
    ("lzma", ["-z", "alpha", "t.txt.lzma"], "14", ["t.txt.lzma"]),
    ("brotli", ["-z", "alpha", "t.txt.br"], "14", ["t.txt.br"]),
    ("zstd", ["-z", "alpha", "t.txt.zst"], "14", ["t.txt.zst"]),
    ("zstd long extension", ["-z", "alpha", "t.txt.zstd"], "14", ["t.txt.zstd"]),
    ("lz4 (searched as it is when lz4 is missing)", ["-z", "-c", "alpha", "t.txt.lz4"], "14", ["t.txt.lz4"]),
    ("compress (uncompress; a script on Windows, which does not spawn)", ["-z", "-c", "alpha", "t.txt.Z"], "14", ["t.txt.Z"]),
    ("last extension", ["-z", "alpha", "a.tar.gz"], "14", ["a.tar.gz"]),
    ("without -z the archive is searched as it is", ["-c", "alpha", "t.txt.gz"], "14", ["t.txt.gz"]),
    ("--no-search-zip", ["-z", "--no-search-zip", "-c", "alpha", "t.txt.gz"], "14", ["t.txt.gz"]),
    ("count over a large archive", ["-z", "-c", "alpha", "big.txt.gz"], "14", ["big.txt.gz"]),
    ("context and line numbers", ["-z", "-n", "-C2", "alpha", "big.txt.gz"], "14", ["big.txt.gz"]),
    ("byte offsets", ["-z", "-b", "-o", "alpha", "big.txt.gz"], "14", ["big.txt.gz"]),
    ("multi line", ["-z", "-U", "-n", "one\\nbeta", "t.txt.gz"], "14", ["t.txt.gz"]),
    ("inverted", ["-z", "-v", "-c", "alpha", "big.txt.gz"], "14", ["big.txt.gz"]),
    ("json", ["-z", "--json", "alpha", "t.txt.gz"], "14", ["t.txt.gz"]),
    ("utf-16 inside", ["-z", "-n", "alpha|\\x{1F600}", "utf16.txt.gz"], "14", ["utf16.txt.gz"]),
    ("utf-16 inside, -E none", ["-z", "-E", "none", "-c", "a", "utf16.txt.gz"], "14", ["utf16.txt.gz"]),
    ("binary inside, explicit", ["-z", "-c", "alpha", "binary.txt.gz"], "14", ["binary.txt.gz"]),
    ("binary inside, --binary", ["-z", "--binary", "-n", "alpha", "binary.txt.gz"], "14", ["binary.txt.gz"]),
    ("binary inside, -a", ["-z", "-a", "-c", "alpha", "binary.txt.gz"], "14", ["binary.txt.gz"]),
    ("truncated archive", ["-z", "-n", "alpha", "trunc.gz"], "14", ["trunc.gz"]),
    ("corrupt archive", ["-z", "alpha", "corrupt.bz2"], "14", ["corrupt.bz2"]),
    ("empty archive", ["-z", "alpha", "empty.gz"], "14", ["empty.gz"]),
    ("missing archive", ["-z", "alpha", "missing.gz"], "14", []),
    ("stdin is not decompressed", ["-z", "-c", "alpha"], "14", [], "t.txt.gz"),
    ("--no-messages", ["-z", "--no-messages", "alpha", "trunc.gz"], "14", ["trunc.gz"]),
    ("files with matches", ["-z", "--sort", "path", "-l", "alpha", "t.txt.gz", "t.txt.bz2", "t.txt.xz"], "14", ["t.txt.gz", "t.txt.bz2", "t.txt.xz"]),
    ("files without match", ["-z", "--sort", "path", "--files-without-match", "beta", "t.txt.gz", "big.txt.gz"], "14", ["t.txt.gz", "big.txt.gz"]),
    # stopping early closes the child's stdout before EOF: a child that dies of the broken
    # pipe with nothing on stderr is a success
    ("max count, stops early", ["-z", "-m1", "-n", "alpha", "big.txt.gz"], "14", ["big.txt.gz"]),
    ("quiet, stops early", ["-z", "-q", "alpha", "big.txt.gz"], "14", ["big.txt.gz"]),
    ("binary inside, walked (quits)", ["-z", "--sort", "path", "-c", "alpha", "d"], "14", ["d/binary.txt.gz", "d/t.txt.gz"]),
    ("a walk over every format", ["-z", "--sort", "path", "-n", "alpha", "w"], "14",
     ["w/t.txt.gz", "w/t.txt.bz2", "w/t.txt.xz", "w/t.txt.lzma", "w/t.txt.br", "w/t.txt.zst", "w/t.txt", "w/trunc.gz"]),
    ("a walk on threads", ["-z", "-c", "alpha", "w2"], "14", ["w2/t.txt.gz", "w2/trunc.gz"]),
    # rg 16.0.0's fixes
    ("a name that starts with a dash (#3222)", ["-z", "alpha", "--", "-dash.gz"], "16", ["-dash.gz"]),
    ("gzip by magic (#3342)", ["-z", "-n", "alpha", "magic_gz"], "16", ["magic_gz"]),
    ("bzip2 by magic", ["-z", "alpha", "magic_bz2"], "16", ["magic_bz2"]),
    ("xz by magic", ["-z", "alpha", "magic_xz"], "16", ["magic_xz"]),
    ("zstd by magic", ["-z", "alpha", "magic_zst"], "16", ["magic_zst"]),
    ("lz4 by magic", ["-z", "-c", "alpha", "magic_lz4"], "16", ["magic_lz4"]),
    ("compress by magic", ["-z", "-c", "alpha", "magic_z"], "16", ["magic_z"]),
    ("lzma has no magic", ["-z", "-c", "alpha", "magic_lzma"], "16", ["magic_lzma"]),
    ("an extension in another case is found by its magic", ["-z", "-c", "alpha", "upper.GZ"], "16", ["upper.GZ"]),
    ("plain file through the 8-byte reader", ["-z", "-n", "alpha", "plain"], "16", ["plain"]),
    ("empty plain file", ["-z", "alpha", "empty"], "16", ["empty"]),
    ("file shorter than 8 bytes", ["-z", "-b", "ab", "short"], "16", ["short"]),
    ("binary past the first 8 bytes, walked", ["-z", "-n", "alpha", "h"], "16", ["h/header_nul.txt"]),
    ("binary past the first 8 bytes, explicit", ["-z", "-c", "alpha", "header_nul.txt"], "16", ["header_nul.txt"]),
    ("missing file with no rule", ["-z", "alpha", "missing"], "16", []),
    # #3382 (4d592f1): on threads, rg 14.1.1 drops what a search printed before its error
    ("matches before an error, on threads (#3382)", ["-z", "-j2", "-n", "alpha", "e"], "16", ["e/trunc.gz"]),
    ("a walk with dashes and magic", ["-z", "--sort", "path", "alpha", "m"], "16", ["m/-dash.gz", "m/magic_gz", "m/magic_xz", "m/plain"]),
]


def run(exe, args, cwd, stdin):
    r = subprocess.run([exe, *args], input=stdin, capture_output=True, cwd=cwd, timeout=120)
    err = r.stderr.replace(b"\r\n", b"\n")
    name = os.path.splitext(os.path.basename(exe))[0].encode()
    lines = [b"grepper:" + l[len(name) + 1:] if l.startswith(name + b":") else l for l in err.split(b"\n")]
    out = re.sub(rb'"(secs|nanos)":\d+', rb'"\1":0', r.stdout)
    out = re.sub(rb'"human":"[0-9.]+s"', b'"human":"0s"', out)
    return r.returncode, out, b"\n".join(lines)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--grepper", default=os.path.join(ROOT, "grepper.exe" if os.name == "nt" else "grepper"))
    ap.add_argument("--rg", default=shutil.which("rg"))
    ap.add_argument("--rg16", default=os.environ.get("RG16"))
    ap.add_argument("-k", default="")
    a = ap.parse_args()
    files = archives()
    ok = bad = skipped = 0
    with tempfile.TemporaryDirectory() as tmp:
        for case in CASES:
            name, args, ref, need = case[:4]
            stdin_name = case[4] if len(case) > 4 else None
            if a.k not in name:
                continue
            exe = a.rg if ref == "14" else a.rg16
            missing = [n for n in need + ([stdin_name] if stdin_name else []) if os.path.basename(n) not in files]
            if not exe or missing:
                skipped += 1
                print(f"skip {name}: {'no rg 16.0.0' if not exe else 'no ' + ', '.join(missing)}")
                continue
            cwd = tempfile.mkdtemp(dir=tmp)
            for n in need:
                p = os.path.join(cwd, n)
                os.makedirs(os.path.dirname(p), exist_ok=True)
                with open(p, "wb") as f:
                    f.write(files[os.path.basename(n)])
            stdin = files[stdin_name] if stdin_name else b""
            g, r = run(a.grepper, args, cwd, stdin), run(exe, args, cwd, stdin)
            if g == r:
                ok += 1
                continue
            bad += 1
            print(f"DIFF {name} (rg {ref}): {args!r}")
            for what, x, y in (("rc", r[0], g[0]), ("stdout", r[1], g[1]), ("stderr", r[2], g[2])):
                if x != y:
                    print(f"  {what}: rg {x!r:.300}\n  {' ' * len(what)}  grepper {y!r:.300}")
    print(f"{ok}/{ok + bad} -z cases match ripgrep ({skipped} skipped)")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
