#!/usr/bin/env python3
# Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
"""--pre and --pre-glob against ripgrep 14.1.1: stdout, stderr (its "rg:" prefix taken as
grepper's) and the exit code.

The preprocessors are written here for the platform: batch files on Windows, which std runs
through cmd.exe with its own quoting (every name with a special character is passed to one),
sh scripts elsewhere; `cat` from PATH on both. They show the arguments they get, read the file
from stdin, fail with and without stderr, and print some lines before failing. Errors carry the
command as Rust's Debug shows it, so a path with a quote, a non-ASCII letter or a control
character is part of the test.

usage: python tests/pre_compare.py [--grepper PATH] [--rg PATH] [-k SUBSTRING]
"""
import argparse
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
WIN = os.name == "nt"

TEXT = b"alpha one\nbeta\nalpha two\n"
NAMES = ["t.txt", "sp ace.txt", "per%cd%.txt", "a&b.txt", "c^d.txt", "e'f.txt", "g!h.txt", "i=j.txt", "k,l.txt",
         "m+n.txt", "o(p).txt", "q~r.txt", "u@v#w$x.txt", "été.txt", "é.txt", "-dash.txt", "semi;colon.txt",
         "zw​sp.txt", "nb sp.txt", "\U0001f600.txt"]
if not WIN:
    NAMES += ["back\\slash.txt", 'quo"te.txt', "tab\tname.txt", "new\nline.txt", "bad\udcff.txt"]

if WIN:
    SCRIPTS = {
        "show.bat": "@echo ARGS[%*]\r\n@type %1\r\n",
        "stdin.bat": "@findstr \"^\"\r\n",
        "fail.bat": "@echo err one 1>&2\r\n@echo err two 1>&2\r\n@exit /b 3\r\n",
        "quietfail.bat": "@exit /b 3\r\n",
        "partial.bat": "@echo alpha first\r\n@echo oops 1>&2\r\n@exit /b 1\r\n",
        "spaces.bat": "@echo   alpha  \r\n@echo   1>&2\r\n@exit /b 1\r\n",
        "binary.bat": "@type %1\r\n@type %1\r\n",
    }
else:
    SCRIPTS = {
        "show.sh": '#!/bin/sh\necho "ARGS[$*]"\ncat -- "$1"\n',
        "stdin.sh": "#!/bin/sh\ncat\n",
        "fail.sh": "#!/bin/sh\necho err one >&2\necho err two >&2\nexit 3\n",
        "quietfail.sh": "#!/bin/sh\nexit 3\n",
        "partial.sh": "#!/bin/sh\necho alpha first\necho oops >&2\nexit 1\n",
        "spaces.sh": "#!/bin/sh\necho '  alpha  '\necho '   ' >&2\nexit 1\n",
        "binary.sh": "#!/bin/sh\nprintf 'alpha\\000x\\n'\ncat -- \"$1\"\n",
    }
EXT = ".bat" if WIN else ".sh"


def pre(name, d):
    return os.path.join(d, name + EXT)


def cases(d):
    """(name, args); every case runs in d, which holds the files and the scripts."""
    out = [
        ("cat from PATH", ["--pre", "cat", "-n", "alpha", "t.txt"]),
        ("arguments the preprocessor gets", ["--pre", pre("show", d), "ARGS", "t.txt"]),
        ("stdin is the file", ["--pre", pre("stdin", d), "-c", "alpha", "t.txt"]),
        ("failure with stderr", ["--pre", pre("fail", d), "alpha", "t.txt"]),
        ("failure with empty stderr", ["--pre", pre("quietfail", d), "alpha", "t.txt"]),
        ("matches, then a failure", ["--pre", pre("partial", d), "-n", "alpha", "t.txt"]),
        ("stderr of blanks", ["--pre", pre("spaces", d), "alpha", "t.txt"]),
        ("binary output", ["--pre", pre("binary", d), "-c", "alpha", "t.txt"]),
        ("binary output, walked", ["--pre", pre("binary", d), "--sort", "path", "-c", "alpha", "sub"]),
        ("a program not found", ["--pre", "nosuch_preprocessor_x", "alpha", "t.txt"]),
        ("a relative path", ["--pre", "./" + "show" + EXT, "alpha", "t.txt"]),
        ("a file that does not run", ["--pre", os.path.join(d, "t.txt"), "alpha", "t.txt"]),
        ("a missing absolute path", ["--pre", os.path.join(d, "missing" + EXT), "alpha", "t.txt"]),
        ("a missing haystack", ["--pre", pre("show", d), "alpha", "missing.txt"]),
        ("--pre-glob that matches", ["--pre", pre("show", d), "--pre-glob", "*.txt", "ARGS", "t.txt"]),
        ("--pre-glob that does not", ["--pre", pre("show", d), "--pre-glob", "*.md", "-c", "alpha", "t.txt"]),
        ("--pre-glob negated", ["--pre", pre("show", d), "--pre-glob", "!t.txt", "-c", "ARGS|alpha", "t.txt", "k,l.txt"]),
        ("--pre-glob, two", ["--pre", pre("show", d), "--pre-glob", "*.md", "--pre-glob", "t.*", "--sort", "path", "-c", "ARGS", "t.txt", "o(p).txt"]),
        ("--pre-glob with a path", ["--pre", pre("show", d), "--pre-glob", "sub/*.txt", "--sort", "path", "-c", "ARGS", "."]),
        ("--pre-glob invalid", ["--pre", "cat", "--pre-glob", "a[", "alpha", "t.txt"]),
        ("--pre-glob without --pre", ["--pre-glob", "*.txt", "-c", "alpha", "t.txt"]),
        ("--no-pre", ["--pre", pre("show", d), "--no-pre", "-c", "ARGS", "t.txt"]),
        ("empty --pre", ["--pre", "", "-c", "ARGS", "t.txt"]),
        ("-z after --pre wins", ["--pre", pre("show", d), "-z", "-c", "ARGS", "t.txt"]),
        ("--pre after -z wins", ["-z", "--pre", pre("show", d), "-c", "ARGS", "t.txt"]),
        ("stdin is not preprocessed", ["--pre", pre("show", d), "-c", "ARGS"]),
        ("not resolved outside a search", ["--pre", "nosuch_preprocessor_x", "--files", "--sort", "path", "sub"]),
        ("not resolved when nothing can match", ["--pre", "nosuch_preprocessor_x", "-m0", "alpha", "t.txt"]),
        ("a walk", ["--pre", pre("show", d), "--sort", "path", "-n", "ARGS|alpha", "sub"]),
        ("a walk on threads", ["--pre", "cat", "-c", "alpha", "sub"]),
        ("count", ["--pre", pre("show", d), "--count-matches", "a", "t.txt"]),
        ("json", ["--pre", pre("show", d), "--json", "ARGS", "t.txt"]),
        ("files with matches", ["--pre", pre("show", d), "-l", "--sort", "path", "ARGS", "t.txt", "k,l.txt"]),
        ("quiet", ["--pre", pre("show", d), "-q", "ARGS", "t.txt"]),
        ("multi line", ["--pre", pre("show", d), "-U", "ARGS.*\\nalpha", "t.txt"]),
        ("utf-16 output", ["--pre", "cat", "-c", "alpha", "utf16.txt"]),
    ]
    for n in NAMES:
        out.append((f"name {n!r}", ["--pre", pre("show", d), "ARGS", "--", n]))
        out.append((f"failure naming {n!r}", ["--pre", pre("fail", d), "x", "--", n]))
    if not WIN:
        out.append(("not executable", ["--pre", os.path.join(d, "noexec.sh"), "alpha", "t.txt"]))
        out.append(("a directory", ["--pre", d, "alpha", "t.txt"]))
        out.append(("by name in PATH", ["--pre", "show.sh", "ARGS", "t.txt"]))
    return out


def run(exe, args, cwd, env):
    r = subprocess.run([exe, *args], input=b"alpha from stdin\n", capture_output=True, cwd=cwd, timeout=60, env=env)
    err = r.stderr.replace(b"\r\n", b"\n")
    name = os.path.splitext(os.path.basename(exe))[0].encode()
    lines = [b"grepper:" + l[len(name) + 1:] if l.startswith(name + b":") else l for l in err.split(b"\n")]
    out = re.sub(rb'"(secs|nanos)":\d+', rb'"\1":0', r.stdout)
    out = re.sub(rb'"human":"[0-9.]+s"', b'"human":"0s"', out)
    return r.returncode, out, b"\n".join(lines)


def main():
    sys.stdout.reconfigure(errors="backslashreplace")
    ap = argparse.ArgumentParser()
    ap.add_argument("--grepper", default=os.path.join(ROOT, "grepper.exe" if WIN else "grepper"))
    ap.add_argument("--rg", default=shutil.which("rg"))
    ap.add_argument("-k", default="")
    a = ap.parse_args()
    a.grepper = os.path.abspath(a.grepper)
    ok = bad = 0
    with tempfile.TemporaryDirectory() as d:
        d = os.path.realpath(d)
        for n in NAMES:
            with open(os.path.join(d, n), "wb") as f:
                f.write(TEXT)
        with open(os.path.join(d, "utf16.txt"), "wb") as f:
            f.write(b"\xff\xfe" + "alpha\nbeta alpha\n".encode("utf-16-le"))
        os.makedirs(os.path.join(d, "sub", "deep"))
        for p in ("sub/a.txt", "sub/b.md", "sub/deep/c.txt"):
            with open(os.path.join(d, p), "wb") as f:
                f.write(TEXT)
        for n, body in SCRIPTS.items():
            p = os.path.join(d, n)
            with open(p, "w", newline="") as f:
                f.write(body)
            if not WIN:
                os.chmod(p, 0o755)
        if not WIN:
            with open(os.path.join(d, "noexec.sh"), "w") as f:
                f.write("#!/bin/sh\ncat\n")
        env = dict(os.environ)
        env["PATH"] = d + os.pathsep + env["PATH"] if not WIN else env["PATH"]
        for name, args in cases(d):
            if a.k not in name:
                continue
            g, r = run(a.grepper, args, d, env), run(a.rg, args, d, env)
            if "on threads" in name:   # files finish in any order
                g, r = [(x[0], b"\n".join(sorted(x[1].split(b"\n"))), x[2]) for x in (g, r)]
            if g == r:
                ok += 1
                continue
            bad += 1
            print(f"DIFF {name}: {args!r}")
            for what, x, y in (("rc", r[0], g[0]), ("stdout", r[1], g[1]), ("stderr", r[2], g[2])):
                if x != y:
                    print(f"  {what}: rg {x!r:.400}\n  {' ' * len(what)}  grepper {y!r:.400}")
    print(f"{ok}/{ok + bad} --pre cases match ripgrep")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
