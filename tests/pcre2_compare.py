# Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
"""Compares grepper's PCRE2 port (src/pcre2) against the C PCRE2 10.43 that ripgrep 14.1.1
bundles, request by request.

The C side is tools/pcre2_oracle/oracle.c, built in WSL (tools/pcre2_oracle/build.sh) at
ORACLE; the Odin side is tools/pcre2_oracle/dump, built at DUMP. Both read the same request
lines; for a compile request each prints the error (code, offset, message) or every header
field of the compiled pattern with its name table and bytecode, so equal lines mean the port
compiled the pattern byte for byte as PCRE2 does.

Usage: python tests/pcre2_compare.py [--seed N] [--random N] [--oracle PATH] [--dump PATH]
"""
import argparse
import os
import random
import subprocess
import sys

UTF, UCP, INVALID = 0x80000, 0x20000, 0x4000000
CASELESS, MULTILINE, DOTALL, EXTENDED = 0x8, 0x400, 0x20, 0x80
UNGREEDY, DUPNAMES, NO_AUTO_CAPTURE, EMPTY_CLASS = 0x40000, 0x40, 0x2000, 0x1
AUTO_CALLOUT, NO_START_OPT, ALT_BSUX, LITERAL = 0x4, 0x10000, 0x2, 0x2000000
ANYCRLF = 0x80000000  # the oracle's flag for PCRE2_NEWLINE_ANYCRLF (ripgrep's --crlf)
X_WORD, X_LINE, X_ALT_BSUX, X_BAD_ESCAPE = 0x4, 0x8, 0x20, 0x2

# ripgrep's builders: multi_line always, utf+ucp+MATCH_INVALID_UTF unless --no-unicode
RG = MULTILINE | UTF | UCP | INVALID
OPTION_SETS = [
    (RG, 0), (RG | CASELESS, 0), (RG | DOTALL, 0), (RG | ANYCRLF, 0), (MULTILINE, 0),
    (MULTILINE | CASELESS, 0), (0, 0), (RG | EXTENDED, 0), (RG | UNGREEDY, 0),
    (RG | DUPNAMES, 0), (RG | NO_AUTO_CAPTURE, 0), (RG | EMPTY_CLASS, 0), (RG | AUTO_CALLOUT, 0),
    (RG | NO_START_OPT, 0), (ALT_BSUX, X_ALT_BSUX), (RG, X_WORD), (RG, X_LINE), (RG, X_BAD_ESCAPE),
    (RG | LITERAL, 0), (UTF | CASELESS, 0), (UCP | CASELESS, 0),
]

PATTERNS = r"""
a
abc
a|b|c
(a)(b)(c)
(?:a|b)+
a*b+c?d{2}e{2,}f{2,5}g{,3}
a*?b+?c??d{2,3}?
a*+b++c?+d{2,3}+
[abc]
[^abc]
[a-z0-9_]
[^\d\s]
[\w-]
[[:alpha:][:digit:]]
[[:^space:]]
[[:<:]]a[[:>:]]
\d\D\s\S\w\W
\h\H\v\V\R\N
\p{L}\p{Lu}\P{N}\p{Greek}\p{sc:Latin}\p{scx:Han}\p{bc:L}\p{Any}
\p{^L}\pL\PN
\X+
.+
^abc$
\Aabc\z
\babc\B
\Gabc
(?=abc)
(?!abc)
(?<=abc)
(?<!abc)
(?<=a|bc|def)x
(?<=a{3})x
(?<=a{1,3})x
(?<=\d{2,4}-)x
(?<!(ab|cde))x
(?<=(?=ab)a)b
(*pla:a)b
(*nla:a)b
(*plb:a)b
(*nlb:a)b
(*napla:a)b
(*naplb:a)b
(*atomic:ab)c
(*sr:\w+)
(*asr:\w+)
(?>ab|a)c
(a)\1
(a)(b)\2\1
(?<n>a)\k<n>
(?'n'a)\k'n'
(?P<n>a)(?P=n)
(?<n>a)\k{n}\g{n}
(a)\g1\g{1}\g-1\g{-1}
(a)(?1)
(a(?R)?b)
(?<n>a)(?&n)
(?<n>a)(?P>n)
(a)\g<1>\g'1'
(?|(a)|(b))
(?|(a)(b)|(c))
(?J)(?<n>a)|(?<n>b)
(?<n>a)|(?<n>b)
(a)?(?(1)b|c)
(?(?=a)ab|cd)
(?(<n>)a|b)(?<n>c)
(?(R)a|b)
(?(R1)a|b)
(?(DEFINE)(?<d>\d))(?&d)
(?(VERSION>=10.40)yes|no)
(?(VERSION=10.43)yes|no)
(?i)abc
(?i:abc)def
(?-i)abc
(?s).
(?m)^a$
(?x) a b # comment
(?xx)[ a b ]
(?U)a+
(?n)(a)(b)
(?^)a
(?aD)\d
(?aT)\d
(?aS)\s
(?aW)\w
(?aP)[[:digit:]]
(?r)K
a(?#comment)b
\Qa.b*c\E+
a\Eb
\x41\x{263a}\o{101}\101\0\cA\e\f\n\r\t\a
\N{U+263A}
A
\x{d800}
\x{110000}
(*MARK:x)a
(*:x)a
(*ACCEPT)
(*ACCEPT:x)a
(*FAIL)|a
(*F)
(*COMMIT)a
(*PRUNE)a
(*PRUNE:x)a
(*SKIP)a
(*SKIP:x)a
(*THEN)a|b
(*THEN:x)a
a(*ACCEPT)?b
(?C)a
(?C1)a
(?C255)a
(?C"text")a
(?C{text})a
(*UTF)a
(*UCP)\w
(*NO_AUTO_POSSESS)a+b
(*NO_START_OPT)abc
(*NO_DOTSTAR_ANCHOR).*a
(*LIMIT_MATCH=100)a
(*LIMIT_HEAP=100)a
(*LIMIT_DEPTH=100)a
(*CR)a$
(*LF)a$
(*CRLF)a$
(*ANY)a$
(*ANYCRLF)a$
(*NUL)a$
(*BSR_ANYCRLF)\R
(*BSR_UNICODE)\R
(*NOTEMPTY)a*
(*NO_JIT)a
.*abc
(?s).*abc
(.*)abc\1
(?:.*)?a
a{0}
(ab){0}
(ab){0,1}
(ab){2}
(ab){2,4}
(ab){2,}
(ab)*
(ab)+?
(ab)++
(?:ab|cd)*+
(?:a|b)?+
(?(1)a){3}
(a(?1)?){2}
(?1)(a)
(?1)*(a)
(?2){1,3}(a)(b)
[\x{100}-\x{200}]
[\x{100}a-z]
[^\x{100}]
[\p{L}\d]
[^\p{L}]
[\P{L}a]
[[:alpha:]\x{100}]
[\D\x{100}]
[^\S\x{100}]
[\h]
[\H]
[\v\V]
[Aa]
[Kk]
[ſs]
ǅ
(?i)ǅ
(?i)[ǅ]
(?i)[^ǅ]
(?i)k
(?i)Ä
(?i)[a-z]
(?i)[\x{100}-\x{180}]
ä+
äöü
😀+
[😀-😂]
\x{1F600}*
a\Kb
(?=a\K)
\C
(?<=\C)a
(?<=\X)a
(?<=a+)b
(?<=a*)b
(?<=(a)\1)b
(?<=(?1))(a)
abc\d{3,5}xyz
(?i)abc|abd
(?:abc|abd)ef
^(?:a|b)
(?m)^a|^b
(?s)^.*
\Z
$
x$
(?m)x$
(*CRLF)(?m)^a
(?x)a#b
(?x)[#]
(?x)\ a
(?xx)[a b]
)
(
(?
(?<
(?<n
(?<n>
(?P
(?P<
(?P=
(?P>
(*
(*X)
(*MARK)
(*pla:
(*xyz:a)
[
[a
[]
[^]
[]a]
[^]a]
[z-a]
[a-\d]
[\d-z]
[[:foo:]]
[[.a.]]
[[=a=]]
[:alpha:]
a{2,1}
a{65536}
a{1,65536}
*a
+a
?a
a**
a{2}{3}
\
\c
\c\x01
\k
\k<
\k<n
\k<n>
\g
\g{
\g0
\g{0}
\g-1
\1
(a)\2
(?1)
(?-1)
(?+1)
(?0)
(?R1)
(?&)
(?&n)
(?<1a>x)
(?<a-b>x)
(?<abcdefghijabcdefghijabcdefghijabc>x)
(?<n>a)(?<n>b)
(?|(?<a>x)|(?<b>y))
(?(1)a|b|c)
(?(DEFINE)a|b)
(?(xyz)a)
(?(?a)b)
(?(VERSION=10)a)
(?(VERSION>=10.4a)a)
\p
\p{
\p{Foo}
\p{sc:Foo}
\p{xx:Latin}
\x{zz}
\x{ 41 }
\o{8}
\o{}
\o
\8
\9
\N{name}
\N{U+41}
\u{41}
(?C"abc)
(?C256)
(?Cx)
(?i
(?x
(?z)
(?-)
(?^-i)
(?<=a(*ACCEPT)b)c
(?<=a(?=b))c
(?<!a|bb|ccc)d
(?<=x{1,256})y
(?<=\R)a
(*LIMIT_MATCH=)a
(*LIMIT_MATCH=1x)a
(*BADVERB)a
a\
\x{263a}
(?<=a(?<=b))c
((((((((((a))))))))))
(?:(?:(?:(?:(?:(?:(?:(?:(?:(?:a))))))))))
a|b|c|d|e|f|g|h|i|j|k|l|m|n|o|p|q|r|s|t|u|v|w|x|y|z
\w+@\w+\.\w+
(\d{1,3}\.){3}\d{1,3}
^\s*#
foo(?=bar)
(?<=\$)\d+
\b(\w+)\s+\1\b
"""

TOKENS = ["a", "b", "x", "ä", "😀", ".", "\\d", "\\w", "\\s", "\\D", "\\W", "\\S", "\\b", "\\B", "^", "$",
          "\\A", "\\z", "\\Z", "\\h", "\\v", "\\R", "\\X", "\\p{L}", "\\P{Nd}", "\\K", "[ab]", "[^ab]",
          "[a-z]", "[\\d\\s]", "[[:alpha:]]", "[\\x{100}-\\x{200}]", "*", "+", "?", "*?", "+?", "??",
          "*+", "++", "{2}", "{2,3}", "{0,}", "{,2}", "(", ")", "(?:", "(?=", "(?!", "(?<=", "(?<!",
          "(?>", "(?i)", "(?-i)", "(?s)", "(?m)", "(?x)", "|", "\\1", "\\2", "(?1)", "(?R)", "(?<n>",
          "\\k<n>", "(*ACCEPT)", "(*FAIL)", "(*COMMIT)", "(*PRUNE)", "(*SKIP)", "(*THEN)", "(*MARK:m)",
          "(?C)", "(?(1)", "(?(?=a)", "\\Q", "\\E", "#", " ", "\\x{263a}", "\\n", "\\r", "\\t", "\\"]


ATOMS = ["a", "b", "ab", "x", "K", "k", "ä", "Ä", "ǅ", "ſ", "😀", ".", "\\d", "\\w", "\\s", "\\D", "\\W", "\\S",
         "\\h", "\\H", "\\v", "\\V", "\\R", "\\N", "\\X", "\\C", "\\p{L}", "\\p{Lu}", "\\P{Nd}", "\\p{Greek}",
         "\\p{Any}", "[ab]", "[^ab]", "[a-z]", "[^a-z\\d]", "[\\d\\s]", "[[:alpha:]]", "[[:^digit:]x]",
         "[\\x{100}-\\x{200}a]", "[^\\x{100}]", "[\\p{L}_]", "[Kk]", "[ä-ö]", "[\\h\\v]", "\\x{263a}",
         "\\n", "\\r", "\\t", "\\1", "\\2", "\\k<n>", "(?1)", "(?R)", "(?&n)"]
ASSERTS = ["^", "$", "\\b", "\\B", "\\A", "\\z", "\\Z", "\\G", "\\K", "(*COMMIT)", "(*PRUNE)", "(*SKIP)",
           "(*THEN)", "(*MARK:m)", "(*FAIL)", "(*ACCEPT)", "(?C)", "(?C\"s\")", "(?i)", "(?-i)", "(?s)", "(?m)"]
QUANTS = ["", "", "", "*", "+", "?", "*?", "+?", "??", "*+", "++", "?+", "{2}", "{2,3}", "{0,1}", "{1,}",
          "{0}", "{3,5}?", "{2,4}+"]
OPENS = ["(", "(?:", "(?>", "(?=", "(?!", "(?<=", "(?<!", "(?<n>", "(?|", "(?i:", "(*sr:", "(*napla:",
         "(?(1)", "(?(?=a)", "(?(R)", "(?(<n>)"]


def gen_regex(rnd, depth):
    """A random, mostly well-formed pattern: alternatives of sequences of quantified atoms."""
    alts = []
    for _ in range(rnd.choice([1, 1, 1, 2, 3])):
        seq = []
        for _ in range(rnd.randint(1, 4)):
            r = rnd.random()
            if r < 0.2 and depth < 4:
                seq.append(rnd.choice(OPENS) + gen_regex(rnd, depth + 1) + ")" + rnd.choice(QUANTS))
            elif r < 0.3:
                seq.append(rnd.choice(ASSERTS))
            else:
                seq.append(rnd.choice(ATOMS) + rnd.choice(QUANTS))
        alts.append("".join(seq))
    return "|".join(alts)


def requests(seed, nrandom):
    pats = [p for p in PATTERNS.split("\n") if p != ""]
    out = []
    for opts, extra in OPTION_SETS:
        for p in pats:
            out.append((opts, extra, p.encode("utf-8")))
    rnd = random.Random(seed)
    for _ in range(nrandom):
        if rnd.random() < 0.3:
            n = rnd.randint(1, 12)
            p = "".join(rnd.choice(TOKENS) for _ in range(n))
        else:
            p = gen_regex(rnd, 0)
        opts, extra = rnd.choice(OPTION_SETS)
        out.append((opts, extra, p.encode("utf-8")))
    return out


def line(r):
    opts, extra, pat = r
    return "C %x %x %s" % (opts, extra, pat.hex() if pat else "-")


def run(cmd, text):
    r = subprocess.run(cmd, input=text.encode(), capture_output=True)
    if r.returncode != 0:
        sys.exit("%s failed (%d): %s" % (cmd[0], r.returncode, r.stderr.decode(errors="replace")[:2000]))
    return r.stdout.decode().splitlines()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--random", type=int, default=3000)
    ap.add_argument("--oracle", default="/root/pcre2-oracle")
    ap.add_argument("--dump", default=os.path.join("build", "pcre2_dump.exe"))
    a = ap.parse_args()

    reqs = requests(a.seed, a.random)
    text = "\n".join(line(r) for r in reqs) + "\n"
    want = run(["wsl", "-d", "archlinux", "--", a.oracle], text)
    got = run([a.dump], text)
    if len(want) != len(reqs) or len(got) != len(reqs):
        sys.exit("line counts: %d requests, oracle %d, port %d" % (len(reqs), len(want), len(got)))
    bad = 0
    for r, w, g in zip(reqs, want, got):
        if w != g:
            bad += 1
            if bad <= 20:
                print("DIFF opts=%x extra=%x pattern=%r" % (r[0], r[1], r[2].decode("utf-8", "replace")))
                print("  pcre2: " + w[:400])
                print("  port:  " + g[:400])
    errors = sum(1 for w in want if w.startswith("E "))
    print("%d/%d equal (%d compile errors among them)" % (len(reqs) - bad, len(reqs), errors))
    sys.exit(1 if bad else 0)


main()
