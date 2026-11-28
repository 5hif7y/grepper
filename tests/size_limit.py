#!/usr/bin/env python3
# Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
"""--regex-size-limit against ripgrep 14.1.1: for each pattern, the smallest limit each accepts,
found by bisection. The limit is checked against the Thompson builder's memory (regex-automata
0.4.7: states times size_of::<State>(), plus each Sparse state's transitions and each Union's
alternatives), so equal thresholds mean equal byte counts, not only the same verdict. Patterns
that rg runs without building an NFA (literals, small alternations of literals, Aho-Corasick)
accept any limit, 0 included. The error's text and exit code, the default limit (100 MiB) and
the -w/-x/-i/-F forms are compared too.

usage: python tests/size_limit.py [--seed N] [-n N] [--grepper PATH] [--rg PATH]
"""
import argparse
import os
import random
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)

FIXED = [
    "a", "abc", "abc|def", "a|b", "(?i)abc", "\\w", "a\\w+c", "[a-z]+", "\\d{3}-\\d{4}", "(a|b)*c", "(?:ab)+?",
    "^abc", "abc$", "\\bfoo\\b", "\\pL+", "\\p{Greek}", "[^a]", "\\S+@\\S+", "(foo|bar|baz)\\d", "a{3,7}", "a{2,}",
    "(?-u)\\w+", "(?s).", "x*", "(a)(b)(c)", "(?P<n>a+)b", "[\\x{80}-\\x{10FFFF}]", "\\W", ".", "(?-u:.)",
    "foo|bar|ba|f", "(?:a|ab|abc)z", "\\w{50}", "[α-ω]{2,4}", "é+", "(?i)straße", "\\B", "\\d+\\.\\d+",
    "(?:alpha|beta|gamma|delta)+x", "z(?:\\pN|\\pL)", "\\x{1F600}", "[\\p{Han}\\p{Hiragana}]+",
]
PIECES = ["a", "b", "abc", "\\w", "\\d", ".", "[a-f]", "[^x]", "\\pL", "é", "(?i)k", "\\b", "^", "$", "\\s", "[α-ω]",
          "(?-u)\\w", "\\x{10000}", "[\\x{100}-\\x{2000}]"]


def gen(rnd, depth=0):
    r = rnd.random()
    if depth > 2 or r < 0.35:
        return rnd.choice(PIECES)
    if r < 0.55:
        return "".join(gen(rnd, depth + 1) for _ in range(rnd.randint(2, 4)))
    if r < 0.7:
        return "(?:" + "|".join(gen(rnd, depth + 1) for _ in range(rnd.randint(2, 4))) + ")"
    if r < 0.8:
        return "(" + gen(rnd, depth + 1) + ")"
    sub = gen(rnd, depth + 1)
    op = rnd.choice(["*", "+", "?", "*?", "{2}", "{1,3}", "{2,}", "{0,2}?"])
    return "(?:" + sub + ")" + op


def run(exe, args):
    r = subprocess.run([exe, *args], input=b"abc alpha \xce\xb1\xce\xb2 1234\n", capture_output=True, timeout=60)
    return r.returncode, r.stdout, r.stderr.replace(b"\r\n", b"\n").split(b":", 1)[-1]


def accepts(exe, extra, pat, limit):
    rc, _, err = run(exe, ["--regex-size-limit", str(limit), *extra, "-c", "-e", pat])
    return not (rc == 2 and b"exceeds size limit" in err)


def threshold(exe, extra, pat):
    """the smallest limit accepted (0 when every limit is), up to 2^24"""
    if accepts(exe, extra, pat, 0):
        return 0
    lo, hi = 0, 1 << 24
    if not accepts(exe, extra, pat, hi):
        return None
    while hi - lo > 1:
        mid = (lo + hi) // 2
        if accepts(exe, extra, pat, mid):
            hi = mid
        else:
            lo = mid
    return hi


def main():
    sys.stdout.reconfigure(errors="backslashreplace")
    ap = argparse.ArgumentParser()
    ap.add_argument("--grepper", default=os.path.join(ROOT, "grepper.exe" if os.name == "nt" else "grepper"))
    ap.add_argument("--rg", default=shutil.which("rg"))
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("-n", type=int, default=40)
    a = ap.parse_args()
    rnd = random.Random(a.seed)
    pats = [(p, []) for p in FIXED] + [(gen(rnd), []) for _ in range(a.n)]
    for p in FIXED[:12]:
        for extra in (["-w"], ["-x"], ["-i"], ["-F"], ["-U"], ["--crlf"]):
            pats.append((p, extra))
    bad = 0
    for p, extra in pats:
        g, r = threshold(a.grepper, extra, p), threshold(a.rg, extra, p)
        if g != r:
            bad += 1
            print(f"DIFF {p!r} {extra}: rg {r}, grepper {g}")
    # the message, the exit code and the default limit
    other = 0
    for args in (["--regex-size-limit", "10", "-c", "\\w"], ["-c", "\\w{10000}"], ["-c", "[a-z]{100000}"],
                 ["--regex-size-limit", "1K", "-c", "\\w+"], ["--regex-size-limit", "0", "-c", "abc"],
                 ["--regex-size-limit", "1G", "-c", "\\w"]):
        other += 1
        g, r = run(a.grepper, args), run(a.rg, args)
        if g != r:
            bad += 1
            print(f"DIFF {args}: rg {r!r}, grepper {g!r}")
    total = len(pats) + other
    print(f"{total - bad}/{total} size limits match rg (seed {a.seed})")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
