"""The file stdout is redirected to, grepper against ripgrep 14.1.1 (the ignore crate's
skip_stdout): each case runs both with stdout redirected to a file in a fresh tree and
compares that file and the exit code byte for byte.

    python tests/stdout_skip.py [--grepper PATH] [--rg PATH]

Without the skip, a search that walks into the file it writes reads its own output (and can
grow it for as long as it runs). What is skipped: only entries the walk finds, in search
mode; a path given on the command line is searched even when it is stdout's file."""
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
    "sub/b.txt": b"alpha two\n",
    "sub/deeper/c.txt": b"alpha three\n",
}

# (name, args, where stdout goes relative to the tree, sort the lines)
CASES = [
    ("out file in the walked tree", ["-j1", "alpha"], "out.txt", False),
    ("out file in the walked tree, threads", ["-j4", "alpha"], "out.txt", True),
    ("out file in a subdirectory", ["-j1", "alpha"], "sub/deeper/out.txt", False),
    ("out file given as a path", ["-j1", "alpha", "out.txt", "a.txt"], "out.txt", False),
    ("out file, count", ["-j1", "-c", "alpha"], "out.txt", False),
    ("out file, files with matches", ["-j1", "-l", "alpha"], "out.txt", False),
    ("out file, --files lists it", ["-j1", "--files", "--sort", "path"], "out.txt", False),
    ("out file, --files with matches pattern", ["-j1", "--files", "-g", "*.txt", "--sort", "path"], "out.txt", False),
    ("out file outside the tree", ["-j1", "alpha"], "../outside.txt", False),
    ("out file, hidden and no ignore", ["-j1", "-uuu", "alpha"], ".out.txt", False),
    ("out file, sorted", ["--sort", "path", "alpha"], "out.txt", False),
    # a hard link to stdout's file elsewhere in the tree is the same file: skipped too
    ("a hard link to the out file", ["-j1", "--sort", "path", "alpha"], "out.txt", False, "sub/link.txt"),
]


def make_tree(root):
    for name, data in TREE.items():
        path = os.path.join(root, *name.split("/"))
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as f:
            f.write(data)


def run(exe, args, out_rel, link=None):
    base = tempfile.mkdtemp()
    try:
        tree = os.path.join(base, "tree")
        make_tree(tree)
        out_path = os.path.normpath(os.path.join(tree, out_rel))
        # the file exists before the search, with a match in it, as a log being appended to
        with open(out_path, "wb") as f:
            f.write(b"alpha already here\n")
        if link:
            os.link(out_path, os.path.join(tree, *link.split("/")))
        with open(out_path, "ab") as out:
            r = subprocess.run([exe, *args], cwd=tree, stdout=out, stderr=subprocess.PIPE,
                               stdin=subprocess.DEVNULL, timeout=60)
        with open(out_path, "rb") as f:
            return r.returncode, f.read(), r.stderr
    finally:
        shutil.rmtree(base, ignore_errors=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--grepper", default=os.path.join(ROOT, "grepper.exe" if os.name == "nt" else "grepper"))
    ap.add_argument("--rg", default=shutil.which("rg"))
    a = ap.parse_args()
    bad = 0
    for case in CASES:
        name, args, out_rel, sort = case[:4]
        link = case[4] if len(case) > 4 else None
        g = run(a.grepper, args, out_rel, link)
        r = run(a.rg, args, out_rel, link)
        gs, rs = g[1], r[1]
        if sort:
            gs, rs = b"\n".join(sorted(gs.split(b"\n"))), b"\n".join(sorted(rs.split(b"\n")))
        same = g[0] == r[0] and gs == rs and g[2].replace(b"grepper:", b"rg:") == r[2]
        if not same:
            bad += 1
            print(f"DIFF {name}: {args} > {out_rel}")
            print(f"  grepper rc={g[0]} {g[1][:300]!r} {g[2][:200]!r}")
            print(f"  rg      rc={r[0]} {r[1][:300]!r} {r[2][:200]!r}")
    print(f"{len(CASES) - bad}/{len(CASES)} stdout cases match ripgrep")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
