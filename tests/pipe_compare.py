"""Write errors on stdout (docs/DEBT.md G1), against ripgrep 14.1.1.

A pipe whose reader closes after one line: both programs must end with the same exit code and
the same stderr (program name aside), and grepper must stop early, in under a quarter of the
time it takes to write everything to a pipe that is drained. On Linux, stdout on /dev/full:
the same exit code and the same messages, paths aside (which file a message names follows
each program's buffer: rg 14.1.1 blames the file searched when its 8 KiB buffer fills). Cases
marked FIX are docs/PARITY.md B7: rg 14.1.1 drops a write error at exit, so an output that
fits its buffer is lost with exit 0 and no message; grepper must exit 2 with the error. stdin is the null device: with no path given, a pipe
on stdin would be searched instead of the tree.

The tree is generated in a temporary directory outside any git repository: FILES files of
LINES matching lines each. Each file's output is larger than ripgrep's 8 KiB stdout buffer, so
on /dev/full both report a write error on every file, and the --files listing is larger than
grepper's 64 KiB buffer, so the listing too meets the closed pipe.

    python tests/pipe_compare.py [--rg PATH] [--grepper PATH] [-k SUBSTRING]"""
import argparse
import os
import shutil
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
EXE = os.path.join(ROOT, "grepper.exe" if os.name == "nt" else "grepper")

FILES = 5000
LINES = 200

FIX = "FIX"

# (name, args[, FIX]): searched in the tree's root, without a path (the implicit ./)
CASES = [
    ("short output", ["-j1", "-m1", "e", os.path.join("d00", "f0000.txt")], FIX),
    ("one thread", ["-j1", "e"]),
    ("threads", ["-j4", "e"]),
    ("threads, file separator", ["-j4", "--heading", "e"]),
    ("count", ["-j1", "-c", "e"]),
    ("json", ["-j1", "--json", "e"]),
    ("json, threads", ["-j4", "--json", "e"]),
    ("stats", ["-j1", "--stats", "e"]),
    ("stats, threads", ["-j4", "--stats", "e"]),
    ("sorted", ["--sort", "path", "e"]),
    ("files", ["-j1", "--files"]),
    ("files, threads", ["-j4", "--files"]),
    ("type list", ["--type-list"], FIX),
    ("help", ["--help"]),
    ("man page", ["--generate", "man"]),
]


def make_tree(base):
    line = b"the quick brown fox jumps over the lazy dog, line\n"
    for i in range(FILES):
        d = os.path.join(base, "d%02d" % (i % 50))
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, "f%04d.txt" % i), "wb") as f:
            f.write(line * LINES)


def norm(err, prog):
    name = os.path.splitext(os.path.basename(prog))[0]
    return err.replace(name.encode() + b": ", b"PROG: ")


def closed_pipe(prog, args, cwd):
    t = time.perf_counter()
    p = subprocess.Popen([prog] + args, cwd=cwd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    p.stdout.readline()
    p.stdout.close()
    err = p.stderr.read()
    rc = p.wait()
    return rc, norm(err, prog), time.perf_counter() - t


def drained(prog, args, cwd):
    t = time.perf_counter()
    p = subprocess.run([prog] + args, cwd=cwd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    return time.perf_counter() - t


def dev_full(prog, args, cwd):
    with open("/dev/full", "wb") as out:
        p = subprocess.run([prog] + args, cwd=cwd, stdin=subprocess.DEVNULL, stdout=out, stderr=subprocess.PIPE)
    # each message's text after its path: "PROG: PATH: TEXT" or "PROG: TEXT"
    texts = set(l.rsplit(b": ", 1)[-1] for l in norm(p.stderr, prog).splitlines())
    return p.returncode, sorted(texts)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--rg", default="rg")
    ap.add_argument("--grepper", default=EXE)
    ap.add_argument("-k", default="")
    a = ap.parse_args()
    rg = shutil.which(a.rg) or a.rg
    gr = os.path.abspath(a.grepper)
    ver = subprocess.run([rg, "--version"], capture_output=True).stdout.split(b"\n")[0]
    if not ver.startswith(b"ripgrep 14.1.1"):
        sys.exit("reference is not ripgrep 14.1.1: %r" % ver)
    base = tempfile.mkdtemp(prefix="grepper-pipe-")
    fails = runs = 0
    try:
        make_tree(base)
        for name, args, *fix in CASES:
            if a.k not in name:
                continue
            runs += 1
            rrc, rerr, _ = closed_pipe(rg, args, base)
            grc, gerr, gt = min((closed_pipe(gr, args, base) for _ in range(3)), key=lambda r: r[2])
            full = drained(gr, args, base)
            bad = []
            # after a closed pipe the exit code is 0 or 1 by whether a file's matches were
            # counted before its write failed, which races with the reader in both programs
            # (rg's 8 KiB buffer, grepper's 64 KiB one): only 2 against 0 or 1 is a difference
            if rerr != gerr or (rrc == 2) != (grc == 2):
                bad.append("rg rc=%d %r, grepper rc=%d %r" % (rrc, rerr[:200], grc, gerr[:200]))
            # the help texts are written whole: one write, nothing to stop early
            if full > 0.05 and gt > full / 4:
                bad.append("grepper did not stop early: %.3fs closed, %.3fs drained" % (gt, full))
            if sys.platform.startswith("linux"):
                r, g = dev_full(rg, args, base), dev_full(gr, args, base)
                if fix:
                    if r != (0, []):
                        print("    note: rg 14.1.1 no longer loses this output: %r" % (r,))
                    r = (2, [b"No space left on device (os error 28)"])
                if r != g:
                    bad.append("/dev/full: expected %r, grepper %r" % (r, g))
            print("%-26s %s  closed %.3fs, drained %.3fs" % (name, "FAIL" if bad else "ok", gt, full))
            for b in bad:
                print("    " + b)
            fails += bool(bad)
    finally:
        shutil.rmtree(base, ignore_errors=True)
    print("%d/%d" % (runs - fails, runs))
    sys.exit(1 if fails or runs == 0 else 0)


if __name__ == "__main__":
    main()
