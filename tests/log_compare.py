"""--debug and --trace, grepper against ripgrep 14.1.1: each case runs both with -j1 in
tests/fixtures (written by compare.py) and compares stderr record by record. A record is a log
line `PROG: LEVEL|target|location: message`, with the lines after it that belong to its
message; compared are the level, the target (grepper's `grepper::` read as `rg::`) and the
message, not the location, which is each program's own source line (docs/PARITY.md). Other
stderr lines (errors) are compared with the program name aside; stdout and the exit code too.

    python tests/log_compare.py [--grepper PATH] [--rg PATH] [-k SUBSTRING] [-v]"""
import argparse
import os
import re
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
FIX = os.path.join(HERE, "fixtures")

D = ["--debug"]
T = ["--trace"]
CASES = [
    ("one file", D + ["-c", "alpha", "plain.txt"]),
    ("one file, trace", T + ["-c", "alpha", "plain.txt"]),
    ("two files", D + ["-c", "alpha", "plain.txt", "crlf.txt"]),
    ("two files, trace", T + ["-n", "alpha", "plain.txt", "crlf.txt"]),
    ("no config", D + ["--no-config", "-c", "alpha", "plain.txt"]),
    ("a directory", D + ["-c", "alpha", "tree"]),
    ("a directory, trace", T + ["-c", "alpha", "tree"]),
    ("a directory, hidden and ignored", D + ["-uu", "-l", "alpha", "tree"]),
    ("a directory, sorted", T + ["--sort", "path", "-l", "alpha", "tree"]),
    ("globs", D + ["-g", "*.txt", "-g", "!a.txt", "-l", "alpha", "tree"]),
    ("glob as regex", D + ["-g", "src/**/f?le.txt", "-l", "alpha", "tree"]),
    ("types", D + ["-t", "c", "-l", "alpha", "tree"]),
    ("max filesize", D + ["--max-filesize", "12", "-l", "alpha", "tree"]),
    ("regex", T + ["-c", "a[lp]+ha", "plain.txt"]),
    ("regex with inner literal", T + ["-c", "\\w+ again", "plain.txt"]),
    ("regex, unicode class", T + ["-c", "\\w+", "plain.txt"]),
    ("regex, word", T + ["-w", "-c", "alpha", "plain.txt"]),
    ("regex, line", T + ["-x", "-c", "gamma delta", "plain.txt"]),
    ("regex, case insensitive", T + ["-i", "-c", "alpha", "plain.txt"]),
    ("fixed strings", T + ["-F", "-c", "-e", "a.b", "-e", "alpha", "plain.txt"]),
    ("many literals", T + ["-c", "alpha|beta|gamma", "plain.txt"]),
    ("multi line", T + ["-U", "-c", "beta\\ngamma", "plain.txt"]),
    ("no mmap", T + ["--no-mmap", "-c", "alpha", "plain.txt"]),
    ("mmap", T + ["--mmap", "-c", "alpha", "plain.txt"]),
    ("stdin", T + ["-c", "alpha", "-"]),
    ("binary", T + ["-c", "alpha", "binary.bin"]),
    ("binary walked", T + ["-c", "alpha", "tree/bin.dat", "tree/a.txt"]),
    ("pcre2", T + ["-P", "-c", "(?<=a)lpha", "plain.txt"]),
    ("engine auto fallback", D + ["--engine", "auto", "-c", "(?<=a)lpha", "plain.txt"]),
    ("hyperlink", D + ["--hyperlink-format", "vscode", "-c", "alpha", "plain.txt"]),
    ("hostname program", D + ["--hostname-bin", "./no-such-hostbin", "-c", "alpha", "plain.txt"]),
    ("decompression", D + ["-z", "-c", "alpha", "plain.txt"]),
    ("files", D + ["--files", "tree/src"]),
    # stdout aside: grepper has #3484 (Scheme out of lisp, docs/PARITY.md U3484)
    ("type list", D + ["--type-list"], "logs only"),
    ("encoding", T + ["-E", "utf-16le", "-c", "alpha", "plain.txt"]),
    ("null data", T + ["--null-data", "-c", "alpha", "plain.txt"]),
    ("quiet", T + ["-q", "alpha", "plain.txt"]),
    ("invert", T + ["-v", "-c", "alpha", "plain.txt"]),
    ("passthru", T + ["--passthru", "alpha", "plain.txt"]),
    ("crlf", T + ["--crlf", "-c", "alpha$", "crlf.txt"]),
]

HEADER = re.compile(r"^(rg|grepper): (ERROR|WARN|INFO|DEBUG|TRACE)\|([^|]*)\|[^|]*?:\d+: ", re.S)


def records(stderr):
    out = []
    for line in stderr.decode("utf-8", "replace").replace("\r\n", "\n").rstrip("\n").split("\n"):
        m = HEADER.match(line)
        if m:
            target = re.sub(r"^grepper(::|$)", r"rg\1", m.group(3))
            out.append([m.group(2), target, line[m.end():]])
        elif out and out[-1][0] != "MSG" and not re.match(r"^(rg|grepper): ", line):
            out[-1][2] += "\n" + line
        elif line:
            out.append(["MSG", "", re.sub(r"^(rg|grepper): ", "", line)])
    return out


def run(exe, args):
    stdin = b"alpha from stdin\n" if "-" in args else None
    r = subprocess.run([exe, "-j1", *args], cwd=FIX, capture_output=True, input=stdin,
                       stdin=None if stdin is not None else subprocess.DEVNULL,
                       env={k: v for k, v in os.environ.items() if k != "RIPGREP_CONFIG_PATH"})
    return r.returncode, r.stdout, records(r.stderr)


def main():
    sys.stdout.reconfigure(errors="backslashreplace")
    ap = argparse.ArgumentParser()
    ap.add_argument("--grepper", default=os.path.join(ROOT, "grepper.exe" if os.name == "nt" else "grepper"))
    ap.add_argument("--rg", default=shutil.which("rg"))
    ap.add_argument("-k", default="")
    ap.add_argument("-v", action="store_true")
    a = ap.parse_args()
    if not os.path.isdir(os.path.join(FIX, "tree")):
        sys.exit("run tests/compare.py first: it writes tests/fixtures")
    bad = n = prefix = 0
    for case in CASES:
        name, args = case[0], case[1]
        if a.k not in name:
            continue
        n += 1
        g = run(a.grepper, args)
        r = run(a.rg, args)
        if len(case) > 2:
            g, r = (g[0], b"", g[2]), (r[0], b"", r[2])
        if g == r:
            continue
        bad += 1
        # what is ported so far: grepper's records, all of them as rg's first ones
        if g[2] == r[2][:len(g[2])] and g[:2] == r[:2]:
            prefix += 1
        print(f"DIFF {name}: {args}")
        if g[0] != r[0] or g[1] != r[1]:
            print(f"  rc/stdout: grepper {g[0]} {g[1][:200]!r}, rg {r[0]} {r[1][:200]!r}")
        for i in range(max(len(g[2]), len(r[2]))):
            gi = g[2][i] if i < len(g[2]) else None
            ri = r[2][i] if i < len(r[2]) else None
            if gi != ri:
                print(f"  first different record {i + 1}:")
                print(f"    grepper {gi!r}")
                print(f"    rg      {ri!r}")
                if a.v:
                    for j in range(i + 1, min(i + 6, max(len(g[2]), len(r[2])))):
                        print(f"    next grepper {g[2][j] if j < len(g[2]) else None!r}")
                        print(f"    next rg      {r[2][j] if j < len(r[2]) else None!r}")
                break
    print(f"{n - bad}/{n} log cases match rg ({prefix} of the others: every grepper record is rg's, rg has more)")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
