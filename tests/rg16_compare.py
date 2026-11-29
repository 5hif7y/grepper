"""The features grepper takes from ripgrep after 14.1.1 (docs/PARITY.md F11), against ripgrep
16.0.0: each case runs both in a fresh tree outside any git repository and compares stdout and
the exit code (stderr, program name aside, when either fails).

    python tests/rg16_compare.py --rg16 PATH [--grepper PATH] [-k SUBSTRING]

Names that differ (D2): grepper reads GREP_THREADS where rg 16 reads RIPGREP_THREADS."""
import argparse
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)

TREE = {
    "a.txt": b"alpha one\n",
    "b.md": b"alpha two\n",
    "2024.log": b"alpha dated\n",
    "Upper.txt": b"alpha upper\n",
    "x.c": b"alpha c\n",
    "sub/c.txt": b"alpha three\n",
    "sub/d.log": b"alpha four\n",
    "[abc": b"alpha bracket\n",
    "big.txt": b"zero\n" + b"filler line\n" * 20 + b"alpha late\n",
}

# (name, args, extra files {path: bytes or None for a directory}, env {name: value})
CASES = [
    ("glob not", ["-l", "-G", "*.txt", "alpha"], {}, {}),
    ("glob not, negated value", ["-l", "-G", "!*.txt", "alpha"], {}, {}),
    ("glob not then glob", ["-l", "-G", "a.txt", "-g", "a.txt", "alpha"], {}, {}),
    ("glob then glob not", ["-l", "-g", "*.txt", "-G", "a.txt", "alpha"], {}, {}),
    ("glob not, long form", ["-l", "--glob-not=*.log", "alpha"], {}, {}),
    ("max bytes", ["-n", "--max-bytes", "30", "alpha", "big.txt", "a.txt"], {}, {}),
    ("max bytes, whole file", ["-c", "--max-bytes", "1000", "alpha", "big.txt"], {}, {}),
    ("max bytes zero", ["-c", "--max-bytes", "0", "alpha", "big.txt", "a.txt"], {}, {}),
    ("max bytes, mid line", ["-o", "--max-bytes", "8", "alpha", "a.txt"], {}, {}),
    ("max bytes, no mmap", ["-n", "--no-mmap", "--max-bytes", "30", "alpha", "big.txt"], {}, {}),
    ("max bytes, multi line", ["-U", "-c", "--max-bytes", "60", "line\\nfiller", "big.txt"], {}, {}),
    ("max bytes, stats", ["--stats", "--max-bytes", "30", "-c", "alpha", "big.txt"], {}, {}),
    ("max bytes, walked", ["-c", "--max-bytes", "9", "alpha"], {}, {}),
    ("max bytes, invalid", ["--max-bytes", "x", "alpha"], {}, {}),
    ("max bytes, last wins", ["-c", "--max-bytes", "1", "--max-bytes=1000", "alpha", "big.txt"], {}, {}),
    ("threads env", ["-c", "alpha", "."], {}, {"THREADS": "2"}),
    ("threads env, zero", ["-c", "alpha", "a.txt"], {}, {"THREADS": "0"}),
    ("threads env, invalid", ["-c", "alpha", "a.txt"], {}, {"THREADS": "abc"}),
    ("threads env, empty", ["-c", "alpha", "a.txt"], {}, {"THREADS": ""}),
    ("threads env, plus sign", ["-c", "alpha", "a.txt"], {}, {"THREADS": "+3"}),
    ("threads env, too large", ["-c", "alpha", "a.txt"], {}, {"THREADS": "99999999999999999999"}),
    ("threads env, -j wins", ["-j1", "-c", "alpha", "a.txt"], {}, {"THREADS": "abc"}),
    ("posix digit", ["-l", "-g", "[[:digit:]]*", "alpha"], {}, {}),
    ("posix upper", ["-l", "-g", "[[:upper:]]*.txt", "alpha"], {}, {}),
    ("posix negated", ["-l", "-g", "[^[:digit:]]*.log", "alpha"], {}, {}),
    ("posix mixed", ["-l", "-g", "[a-b[:upper:]]*", "alpha"], {}, {}),
    ("posix two", ["-l", "-g", "[[:digit:][:upper:]]*", "alpha"], {}, {}),
    ("posix unknown", ["-l", "-g", "[[:bogus:]]*", "alpha"], {}, {}),
    ("posix bad name", ["-l", "-g", "[[:Digit:]]*", "alpha"], {}, {}),
    ("posix then range", ["-l", "-g", "[[:digit:]-x]*", "alpha"], {}, {}),
    ("posix in gitignore", ["-l", "alpha"], {".git": None, ".gitignore": b"[[:digit:]]*\n"}, {}),
    ("unclosed class in gitignore", ["-l", "alpha"], {".git": None, ".gitignore": b"[abc\n"}, {}),
    ("unclosed class, then [", ["-l", "alpha"], {".git": None, ".gitignore": b"[][a]x\n"}, {}),
    ("unclosed class in a glob", ["-l", "-g", "[abc", "alpha"], {}, {}),
    ("jj repository", ["-l", "alpha"], {".jj": None, ".gitignore": b"*.log\n"}, {}),
    ("jj, below", ["-l", "alpha"], {"sub/.jj": None, "sub/.gitignore": b"*.log\n"}, {}),
    ("jj, no ignore vcs", ["-l", "--no-ignore-vcs", "alpha"], {".jj": None, ".gitignore": b"*.log\n"}, {}),
    ("git config global", ["-l", "alpha"], {".git": None, "gconf": b"[core]\n\texcludesFile = EXCL\n", "excl": b"*.md\n"}, {"GIT_CONFIG_GLOBAL": "gconf"}),
    ("git config system", ["-l", "alpha"], {".git": None, "sconf": b"[core]\n\texcludesFile = EXCL\n", "excl": b"*.log\n"}, {"GIT_CONFIG_SYSTEM": "sconf"}),
    ("git config tilde", ["-l", "alpha"], {".git": None, "gconf": b"[core]\n\texcludesFile = ~/excl\n", "excl": b"*.md\n"}, {"GIT_CONFIG_GLOBAL": "gconf", "HOME": "."}),
    ("in", ["-l", "alpha", "--in", "list"], {"list": b"a.txt\nsub/c.txt\n"}, {}),
    ("in, crlf and no final newline", ["-l", "alpha", "--in", "list"], {"list": b"a.txt\r\nb.md"}, {}),
    ("in, in order with positionals", ["-l", "-j1", "alpha", "x.c", "--in", "list", "b.md"], {"list": b"a.txt\nsub/c.txt\n"}, {}),
    ("in, a directory", ["-l", "--sort", "path", "alpha", "--in", "list"], {"list": b"sub\n"}, {}),
    ("in, twice", ["-l", "alpha", "--in", "l1", "--in=l2"], {"l1": b"a.txt\n", "l2": b"b.md\n"}, {}),
    ("in0", ["-l", "alpha", "--in0", "list"], {"list": b"a.txt\x00sub/c.txt\x00"}, {}),
    ("in0, no final NUL", ["-l", "alpha", "--in0", "list"], {"list": b"a.txt\x00b.md"}, {}),
    ("in, empty", ["-l", "alpha", "--in", "list"], {"list": b""}, {}),
    ("in, empty with a positional", ["-l", "alpha", "--in", "list", "a.txt"], {"list": b""}, {}),
    ("in, missing file", ["-l", "alpha", "--in", "nope"], {}, {}),
    ("in, a NUL in a line", ["-l", "alpha", "--in", "list"], {"list": b"a.txt\x00b.md\n"}, {}),
    ("in, an empty line", ["-l", "alpha", "--in", "list"], {"list": b"a.txt\n\nb.md\n"}, {}),
    ("in, a missing path", ["-l", "alpha", "--in", "list"], {"list": b"a.txt\nnope.txt\n"}, {}),
    ("in, no pattern", ["--in", "list"], {"list": b"a.txt\n"}, {}),
    ("in, files mode", ["--files", "--in", "list"], {"list": b"a.txt\nsub\n"}, {}),
    ("in, from stdin", ["-l", "alpha", "--in", "-"], {}, {}, b"a.txt\nb.md\n"),
    ("in0, from stdin", ["-l", "alpha", "--in0", "-"], {}, {}, b"a.txt\x00b.md\x00"),
    ("in, a - line", ["-c", "alpha", "--in", "list"], {"list": b"a.txt\n-\n"}, {}, b"alpha from stdin\n"),
    ("in, two - lines", ["-c", "alpha", "--in", "list"], {"list": b"-\n-\n"}, {}, b"alpha from stdin\n"),
    ("in, a - line and -", ["-c", "alpha", "--in", "list", "-"], {"list": b"-\n"}, {}, b"alpha from stdin\n"),
    ("in, stdin twice", ["-l", "alpha", "--in", "-", "--in", "-"], {}, {}, b"a.txt\n"),
    ("in, stdin and -", ["-c", "alpha", "--in", "-", "-"], {}, {}, b"a.txt\n"),
    ("in, -f - and --in -", ["-l", "-f", "-", "--in", "-"], {}, {}, b"alpha\n"),
    # 16.0.0's hyperlink aliases (cursor, zed) and its error, which lists them in display order
    ("hyperlink cursor", ["--color", "always", "--hyperlink-format", "cursor", "-H", "-n", "--column", "alpha", "a.txt"], {}, {}),
    ("hyperlink zed", ["--color", "always", "--hyperlink-format", "zed", "-H", "-n", "--column", "alpha", "a.txt"], {}, {}),
    ("hyperlink error, unknown alias", ["--hyperlink-format", "nope", "alpha", "a.txt"], {}, {}),
    ("git config tilde inside", ["-l", "alpha"], {".git": None, "gconf": b"[core]\n\texcludesFile = EXCLDIR/A~1/excl\n", "A~1/excl": b"*.md\n"}, {"GIT_CONFIG_GLOBAL": "gconf", "HOME": "nohome"}),
]


def run(exe, args, extra, env_in, which, stdin=None):
    base = tempfile.mkdtemp()
    try:
        for name, data in list(TREE.items()) + list(extra.items()):
            path = os.path.join(base, *name.split("/"))
            if data is None:
                os.makedirs(path, exist_ok=True)
                continue
            os.makedirs(os.path.dirname(path), exist_ok=True)
            data = data.replace(b"EXCLDIR", base.replace("\\", "/").encode()).replace(b"EXCL", os.path.join(base, "excl").replace("\\", "/").encode())
            with open(path, "wb") as f:
                f.write(data)
        env = {k: v for k, v in os.environ.items() if k not in ("RIPGREP_CONFIG_PATH", "GIT_CONFIG_GLOBAL", "GIT_CONFIG_SYSTEM", "GREP_THREADS", "RIPGREP_THREADS")}
        # neither reads the machine's own git configuration, unless a case gives one
        env["GIT_CONFIG_GLOBAL"] = os.path.join(base, "no-such-config")
        env["GIT_CONFIG_SYSTEM"] = os.path.join(base, "no-such-config")
        env["XDG_CONFIG_HOME"] = os.path.join(base, "no-xdg")
        for k, v in env_in.items():
            if k == "THREADS":
                k = "GREP_THREADS" if which == "grepper" else "RIPGREP_THREADS"
            if k in ("GIT_CONFIG_GLOBAL", "GIT_CONFIG_SYSTEM", "HOME") and v and v != "nohome":
                v = os.path.join(base, v) if v != "." else base
            env[k] = v
            if k == "HOME" and os.name == "nt":
                env["USERPROFILE"] = env[k]
        cmd = [exe, "-j1" if "-j1" not in args and "THREADS" not in env_in else "--no-config", *args]
        if stdin is None:
            r = subprocess.run(cmd, cwd=base, capture_output=True, stdin=subprocess.DEVNULL, env=env, timeout=60)
        else:
            r = subprocess.run(cmd, cwd=base, capture_output=True, input=stdin, env=env, timeout=60)
        out = r.stdout
        # each run has its own directory, which hyperlinks name
        for d in {base, os.path.realpath(base)}:
            out = out.replace(d.replace("\\", "/").encode(), b"BASE")
        if "--stats" in args:
            out = b"\n".join(l for l in out.split(b"\n") if b"seconds" not in l)
        lines = sorted(out.split(b"\n")) if "THREADS" in env_in else out.split(b"\n")
        return r.returncode, lines, r.stderr.replace(b"grepper:", b"rg:").replace(base.encode(), b"BASE")
    finally:
        shutil.rmtree(base, ignore_errors=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--grepper", default=os.path.join(ROOT, "grepper.exe" if os.name == "nt" else "grepper"))
    ap.add_argument("--rg16", default=os.environ.get("RG16"))
    ap.add_argument("-k", default="")
    a = ap.parse_args()
    if not a.rg16:
        sys.exit("rg 16.0.0 is needed: --rg16 PATH or RG16")
    bad = n = 0
    for case in CASES:
        name, args, extra, env = case[:4]
        stdin = case[4] if len(case) > 4 else None
        if a.k not in name:
            continue
        n += 1
        g = run(a.grepper, args, extra, env, "grepper", stdin)
        r = run(a.rg16, args, extra, env, "rg", stdin)
        same = g[:2] == r[:2] and (g[0] != 2 or g[2].replace(b"GREP_THREADS", b"RIPGREP_THREADS") == r[2])
        if not same:
            bad += 1
            print(f"DIFF {name}: {args} {env}")
            print(f"  grepper rc={g[0]} {b'|'.join(g[1])[:300]!r} {g[2][:200]!r}")
            print(f"  rg16    rc={r[0]} {b'|'.join(r[1])[:300]!r} {r[2][:200]!r}")
    print(f"{n - bad}/{n} cases match rg 16.0.0")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
