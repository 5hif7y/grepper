"""-P, grepper against ripgrep 14.1.1 (PCRE2 10.43 with its JIT): random PCRE patterns from
tests/pcre2_compare.py's grammar (look-around, backreferences, recursion, verbs, \\K, possessive
and lazy repeats) searched in a text of ASCII, Unicode, CRLF lines and invalid UTF-8, with
random flags, comparing stdout and the exit code byte for byte (stderr, program name aside,
when either fails).

    python tests/pcre2_rg.py [-n COUNT] [--seed SEED] [--grepper PATH] [--rg PATH] [-v]

grepper runs PCRE2's interpreter, ripgrep its JIT: where the two engines answer differently
(docs/PARITY.md 5b, P-PCRE2-2..5) a difference is expected. Each difference is shown; -v also
shows the patterns that agree. A difference none of those explains is checked against
tools/pcre2_oracle (in WSL): it is expected when the C library's JIT and interpreter find
different matches for that search."""
import argparse
import os
import random
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)

TEXT = (
    "alpha beta gamma\n"
    "Alpha BETA Gamma 42\n"
    "foo_bar baz-qux 3.14 x=y\n"
    "  leading spaces\ttab\n"
    "\n"
    "aaa abab xbx 1a1 kK\n"
    "café naïve résumé Ærøskøbing\n"
    "STRASSE straße Σίσυφος σοφός ΣΟΦΌΣ\n"
    "Kelvin K k K ſ s S\n"
    "日本語 テキスト 中文\n"
    "emoji 😀 x😀y\n"
    "crlf line\r\n"
    "mixed123abc456\n"
    "á combining\n"
).encode() + b"bad \xff\xfe utf8 \xc3( here\n" + b"end"

OPTS = [[], ["-i"], ["-w"], ["-x"], ["-S"], ["--no-unicode"], ["-v", "-c"], ["-c"], ["--crlf"],
        ["-U"], ["-U", "--multiline-dotall"], ["-F"], ["-C1"], ["--count-matches"]]


def load_generator():
    src = open(os.path.join(HERE, "pcre2_compare.py"), encoding="utf-8").read()
    src = src.replace("\nmain()\n", "\n")
    g = {"__name__": "pcre2_compare"}
    exec(compile(src, "pcre2_compare.py", "exec"), g)
    return g["gen_regex"]


def run(exe, args, path):
    try:
        r = subprocess.run([exe, "-j1", *args, path], capture_output=True, stdin=subprocess.DEVNULL, timeout=60)
    except subprocess.TimeoutExpired:
        return None, b"TIMEOUT", b""
    return r.returncode, r.stdout, r.stderr


# the flags that change what matches (the rest only change what is printed)
MATCH_FLAGS = {"-i", "-w", "-x", "-S", "--no-unicode", "--crlf", "-U", "--multiline-dotall", "-F"}


def pcre2_escape(p):
    return "".join("\\" + c if c in "\\.+*?()|[]{}^$#-" else c for c in p)


def has_uppercase_literal(p):
    skip = False
    for c in p:
        if skip:
            skip = False
        elif c == "\\":
            skip = True
        elif c.isupper():
            return True
    return False


def engines_differ(a, args, pat):
    """Whether the C library's JIT, searched as ripgrep searches (one byte on after an empty
    match), and its interpreter, searched as grepper searches (a start inside a character moved
    to its end), find different matches in some line or in the whole text: grepper builds the
    pattern and options as build_matcher_pcre2."""
    p = "(?:%s)" % (pcre2_escape(pat) if "-F" in args else pat)
    opts = 0x400                                  # MULTILINE
    if "-i" in args or ("-S" in args and not has_uppercase_literal(p)):
        opts |= 0x8                               # CASELESS
    if "-x" in args:
        p = "(?m:^)(?:%s)(?m:$)" % p
    elif "-w" in args:
        p = "(?<!\\w)(?:%s)(?!\\w)" % p
    if "--no-unicode" not in args:
        opts |= 0x80000 | 0x20000 | 0x4000000     # UTF, UCP, MATCH_INVALID_UTF
    if "-U" in args and "--multiline-dotall" in args:
        opts |= 0x20                              # DOTALL
    if "--crlf" in args:
        opts |= 0x80000000                        # the oracle's NEWLINE_ANYCRLF bit
    subjects = [TEXT]
    for line in TEXT.split(b"\n"):
        if "--crlf" in args and line.endswith(b"\r"):
            line = line[:-1]
        subjects.append(line)
    reqs = []
    for s in subjects:
        for mode in (0, 1):
            reqs.append("I %x 0 %s %s %d" % (opts, p.encode().hex() or "-", s.hex() or "-", mode))
    cmd = ["wsl", "-d", a.wsl, "--", a.oracle] if os.name == "nt" else [a.oracle]
    out = subprocess.run(cmd, input=("\n".join(reqs) + "\n").encode(),
                         capture_output=True).stdout.decode().split("\n")
    return any(out[i] != out[i + 1] for i in range(0, len(reqs), 2))


def expected(a, args, pat, path, g, rg):
    """Why a difference is one of PARITY 5b's, or None."""
    # P-PCRE2-4: a recursion loop fails with the JIT's stack, the interpreter's recursion check
    # (the JIT has no such check: it runs on, and may stop at a limit later or not at all)
    if b"nested recursion at the same subject position" in g[2]:
        return "P-PCRE2-4"
    # P-PCRE2-3: ripgrep restarts one byte past an empty match, which on UTF-8 text is inside a
    # character; the JIT matches there, grepper only at characters. Every match position
    # (-o -b) must then be rg's with those inside a character left out. (rg -U -o leaves the
    # empty matches out, so the probe also runs in line mode.)
    if "--no-unicode" not in args:
        flags = [f for f in args if f in MATCH_FLAGS]
        line_flags = [f for f in flags if f not in ("-U", "--multiline-dotall")]
        for fl in ([flags, line_flags] if flags != line_flags else [flags]):
            probe = ["-j1", "-P", "-o", "-b", "--no-filename", *fl, "-e", pat, path]
            r = subprocess.run([a.rg, *probe], capture_output=True, stdin=subprocess.DEVNULL, timeout=60)
            mine = subprocess.run([a.grepper, *probe], capture_output=True, stdin=subprocess.DEVNULL, timeout=60)
            kept, inside = [], 0
            for line in r.stdout.split(b"\n"):
                off = line.split(b":", 1)[0]
                if off.isdigit() and 0 < int(off) < len(TEXT) and 0x80 <= TEXT[int(off)] < 0xc0 and \
                        TEXT[int(off) - 1] >= 0x80:
                    inside += 1
                else:
                    kept.append(line)
            if inside and b"\n".join(kept) == mine.stdout and r.returncode == mine.returncode:
                return "P-PCRE2-3"
        # with -r: rg's output with each empty match's replacement that splits a character
        # taken out
        if "-r" in args:
            out, i, rep = rg[1], 0, b"<|||>"
            fixed = bytearray()
            while i < len(out):
                if out.startswith(rep, i) and fixed and fixed[-1] >= 0x80 and \
                        i + len(rep) < len(out) and 0x80 <= out[i + len(rep)] < 0xc0:
                    i += len(rep)
                    continue
                fixed.append(out[i])
                i += 1
            if bytes(fixed) == g[1] and rg[0] == g[0]:
                return "P-PCRE2-3"
        # the other half of P-PCRE2-3: invalid UTF-8 in the subject, which the interpreter
        # searches one valid fragment at a time; the same search over the text with those
        # bytes replaced must then agree
        fd, valid = tempfile.mkstemp(suffix=".txt")
        os.write(fd, TEXT.replace(b"\xff\xfe", b"??").replace(b"\xc3(", b"?("))
        os.close(fd)
        try:
            if run(a.grepper, args, valid)[:2] == run(a.rg, args, valid)[:2]:
                return "P-PCRE2-3"
        finally:
            os.remove(valid)
    # what is left: the JIT and the interpreter disagree on this search (P-PCRE2-2, -3 and -5
    # together, or more of them), as the C library itself shows
    if a.oracle and engines_differ(a, args, pat):
        return "JIT vs interpreter"
    return None


def main():
    sys.stdout.reconfigure(errors="backslashreplace")
    ap = argparse.ArgumentParser()
    ap.add_argument("--grepper", default=os.path.join(ROOT, "grepper.exe" if os.name == "nt" else "grepper"))
    ap.add_argument("--rg", default=shutil.which("rg"))
    ap.add_argument("-n", type=int, default=300)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("-v", action="store_true")
    ap.add_argument("--oracle", default="/root/pcre2-oracle", help="tools/pcre2_oracle's binary (in WSL on Windows; '' for none)")
    ap.add_argument("--wsl", default="archlinux")
    a = ap.parse_args()
    gen_regex = load_generator()
    r = random.Random(a.seed)
    fd, path = tempfile.mkstemp(suffix=".txt")
    os.write(fd, TEXT)
    os.close(fd)
    bad = 0
    known = {}
    try:
        for _ in range(a.n):
            pat = gen_regex(r, 0)
            opts = r.choice(OPTS)
            counting = "-c" in opts or "--count-matches" in opts
            args = ["-P"] + opts + ([] if counting else ["-o", "-n", "--column"]) + ["-e", pat]
            if not counting and r.random() < 0.3 and "--crlf" not in opts:
                # the capture groups, through -r (not with --crlf: RG_BUGS U3100)
                args = ["-P"] + opts + ["-n", "-r", "<$0|$1|$2|$3>", "-e", pat]
            g = run(a.grepper, args, path)
            rg = run(a.rg, args, path)
            if rg[0] == 2 or g[0] == 2:
                same = g[0] == rg[0] and g[1] == rg[1] and g[2].replace(b"grepper: ", b"rg: ") == rg[2]
            else:
                same = g[:2] == rg[:2]
            why = None if same else expected(a, args, pat, path, g, rg)
            if why:
                known[why] = known.get(why, 0) + 1
                if a.v:
                    print(f"{why} {args!r}")
            elif not same:
                bad += 1
                print(f"DIFF {args!r}")
                gl, rl = g[1].split(b"\n"), rg[1].split(b"\n")
                k = next((i for i in range(max(len(gl), len(rl))) if i >= len(gl) or i >= len(rl) or gl[i] != rl[i]), None)
                if k is not None and g[1] != rg[1]:
                    print(f"  first different line {k + 1}: grepper {gl[k] if k < len(gl) else None!r}, rg {rl[k] if k < len(rl) else None!r}")
                print(f"  grepper rc={g[0]} {g[1][:160]!r} {g[2][:200]!r}")
                print(f"  rg      rc={rg[0]} {rg[1][:160]!r} {rg[2][:200]!r}")
            elif a.v:
                print(f"same {args!r}")
    finally:
        os.remove(path)
    n_known = sum(known.values())
    detail = ", ".join(f"{k} {v}" for k, v in sorted(known.items()))
    print(f"{a.n - bad - n_known}/{a.n} patterns match rg -P, {n_known} differ as PARITY 5b says"
          f"{' (' + detail + ')' if detail else ''}, {bad} other differences (seed {a.seed})")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
