"""Red check for docs/DEBT.md G1: a grepper built with the broken pipe never recorded (the
write errors dropped, as before the fix) must fail tests/pipe_compare.py.

    python tests/red/g1_broken_pipe.py [--rg PATH]

The sources are copied to a temporary directory, the seed applied there, and that build is
the one tested; the checkout is not touched."""
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))

# (file, text, seeded text)
SEED = ("walk.odin",
        "\tif closed { sync.atomic_store(&stdout_closed, true) }\n",
        "\t_ = closed\n")


def main():
    tmp = tempfile.mkdtemp(prefix="grepper-red-g1-")
    try:
        src = os.path.join(tmp, "src")
        shutil.copytree(os.path.join(ROOT, "src"), src)
        path = os.path.join(src, SEED[0])
        s = open(path, encoding="utf-8").read()
        if s.count(SEED[1]) != 1:
            sys.exit("seed not found in %s" % SEED[0])
        open(path, "w", encoding="utf-8", newline="\n").write(s.replace(SEED[1], SEED[2]))
        exe = os.path.join(tmp, "grepper.exe" if os.name == "nt" else "grepper")
        nvol = os.path.join(ROOT, "vendor", "NVOL", "generated")
        subprocess.run(["odin", "build", src, "-collection:nvol=" + nvol, "-o:speed", "-out:" + exe], check=True)
        r = subprocess.run([sys.executable, os.path.join(ROOT, "tests", "pipe_compare.py"), "--grepper", exe] + sys.argv[1:])
        if r.returncode == 0:
            print("RED CHECK FAILED: the seeded build passed")
            sys.exit(1)
        print("red check ok: the seeded build fails")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    main()
