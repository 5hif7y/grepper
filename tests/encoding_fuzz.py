#!/usr/bin/env python3
# Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
"""Transcoding against ripgrep: BOM sniffing and UTF-16 through encoding_rs_io's reader.

rg reads every haystack through encoding_rs_io's DecodeReaderBytes (a memory map only when it
has a BOM or -E names an encoding), so what a search prints depends on the chunks that reader
returns: line numbers and byte offsets are counted in the decoded text, and binary detection
stops at the first fill holding a NUL. Haystacks here are UTF-16LE or UTF-16BE with their BOM,
or UTF-8 with or without one, up to a few hundred KiB, with long lines (past the 8 KiB decode
buffer and the 64 KiB line buffer), astral characters split across buffer boundaries, unpaired
surrogates, an odd trailing byte, NULs and CRLF. Each is searched as a file argument (a memory
map), under --no-mmap, from stdin, inside a directory, and with -U, -c, -n -b, --binary, -a and
-E none; stdout and exit code must equal rg 14.1.1's.

usage: python tests/encoding_fuzz.py [--seed N] [-n N] [--grepper PATH] [--rg PATH]
"""
import argparse
import os
import random
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)

WORDS = ["alpha", "beta", "gamma", "été", "中文", "\U0001f600", "\U00010348", " ", "\t", "x"]


def gen_text(rnd):
    lines = []
    for _ in range(rnd.randint(1, 60)):
        if rnd.random() < 0.05:
            # a long line: past the decode buffer, sometimes past the line buffer
            n = rnd.choice([3000, 9000, 40000, 70000])
            lines.append("".join(rnd.choice(WORDS) for _ in range(n // 4)) + " alpha")
        else:
            lines.append(" ".join(rnd.choice(WORDS) for _ in range(rnd.randint(0, 12))))
    text = ("\r\n" if rnd.random() < 0.2 else "\n").join(lines)
    if rnd.random() < 0.5:
        text += "\n"
    return text


def encode(rnd, text):
    kind = rnd.choice(["le", "le", "be", "u8bom", "u8"])
    if kind in ("le", "be"):
        codec = "utf-16-le" if kind == "le" else "utf-16-be"
        units = bytearray(text.encode(codec))
        # unpaired surrogates and NULs at random code unit positions
        for _ in range(rnd.randint(0, 3)):
            if len(units) < 2:
                break
            i = rnd.randrange(0, len(units) // 2) * 2
            bad = rnd.choice(["\ud83d", "\ude00", "\x00"]).encode(codec, "surrogatepass")
            units[i:i] = bad
        bom = b"\xff\xfe" if kind == "le" else b"\xfe\xff"
        data = bom + bytes(units)
        if rnd.random() < 0.2:
            data += b"\x61"   # an odd trailing byte
        return data
    data = text.encode("utf-8")
    if rnd.random() < 0.1:
        data = data.replace(b"beta", b"be\x00ta", 1)
    return (b"\xef\xbb\xbf" if kind == "u8bom" else b"") + data


def run(exe, args, inp, cwd):
    r = subprocess.run([exe, *args], input=inp, capture_output=True, cwd=cwd, timeout=60)
    return r.returncode, r.stdout


def main():
    sys.stdout.reconfigure(errors="backslashreplace")
    ap = argparse.ArgumentParser()
    ap.add_argument("--grepper", default=os.path.join(ROOT, "grepper.exe" if os.name == "nt" else "grepper"))
    ap.add_argument("--rg", default=shutil.which("rg"))
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("-n", type=int, default=40)
    a = ap.parse_args()
    rnd = random.Random(a.seed)
    bad = total = 0
    with tempfile.TemporaryDirectory() as tmp:
        sub = os.path.join(tmp, "d")
        os.mkdir(sub)
        path = os.path.join(sub, "h.txt")
        for k in range(a.n):
            data = encode(rnd, gen_text(rnd))
            with open(path, "wb") as f:
                f.write(data)
            for _ in range(6):
                extra = rnd.choice([[], ["-n", "-b"], ["-c"], ["-U"], ["--binary"], ["-a"], ["-E", "none"],
                                    ["-C1", "-n"], ["-o", "-b"], ["-U", "-c"], ["-v", "-c"]])
                pat = rnd.choice(["alpha", "été", "\U0001f600", "\\x{FFFD}", "^\\x{FEFF}", "x$", "beta|gamma"])
                how = rnd.choice(["arg", "nommap", "stdin", "dir"])
                inp = None
                if how == "arg":
                    args = [*extra, "-e", pat, "h.txt"]
                elif how == "nommap":
                    args = ["--no-mmap", *extra, "-e", pat, "h.txt"]
                elif how == "stdin":
                    args = [*extra, "-e", pat]
                    inp = data
                else:
                    args = [*extra, "-e", pat, "."]
                total += 1
                g, r = run(a.grepper, args, inp, sub), run(a.rg, args, inp, sub)
                if g != r:
                    bad += 1
                    print(f"DIFF run {k} ({how}): {args!r} on {len(data)} bytes starting {data[:12]!r}")
                    gl, rl = g[1].splitlines(), r[1].splitlines()
                    for i, (x, y) in enumerate(zip(rl, gl)):
                        if x != y:
                            print(f"  line {i}: rg {x[:120]!r}\n          grepper {y[:120]!r}")
                            break
                    else:
                        print(f"  rg {len(rl)} lines rc {r[0]}, grepper {len(gl)} lines rc {g[0]}")
    print(f"{total - bad}/{total} transcoded searches match rg (seed {a.seed})")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
