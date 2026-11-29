"""Red check for docs/DEBT.md M1: each seeded bug in the in-place path comparison must fail
`odin test src` (test_path_less_matches_components in src/walk_test.odin).

    python tests/red/m1_path_less.py

Each seed is applied to a copy of the sources in a temporary directory; the checkout is not
touched."""
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))

# (name, file, text, seeded text)
SEEDS = [
    ("a path equal to another sorts before it",
     "walk.odin", "if !aok || !bok { return !aok && bok }", "if !aok || !bok { return !aok }"),
    ("a leading \".\" dropped",
     "walk.odin", "if c != \".\" || (was_first && it.n == 0) {", "if c != \".\" {"),
]


def main():
    nvol = os.path.join(ROOT, "vendor", "NVOL", "generated")
    bad = 0
    for name, f, text, seeded in SEEDS:
        tmp = tempfile.mkdtemp(prefix="grepper-red-m1-")
        try:
            src = os.path.join(tmp, "src")
            shutil.copytree(os.path.join(ROOT, "src"), src)
            path = os.path.join(src, f)
            s = open(path, encoding="utf-8").read()
            if s.count(text) != 1:
                sys.exit("seed not found: %s" % name)
            open(path, "w", encoding="utf-8", newline="\n").write(s.replace(text, seeded))
            r = subprocess.run(["odin", "test", src, "-collection:nvol=" + nvol, "-o:speed",
                                "-define:ODIN_TEST_NAMES=grepper.test_path_less_matches_components",
                                "-out:" + os.path.join(tmp, "t.exe")], capture_output=True, text=True)
            failed = r.returncode != 0
            print("%-45s %s" % (name, "fails (ok)" if failed else "PASSES: the test misses it"))
            bad += not failed
        finally:
            shutil.rmtree(tmp, ignore_errors=True)
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
