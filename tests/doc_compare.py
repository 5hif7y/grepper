"""-h, --help, --generate, -V and --version, grepper against ripgrep 14.1.1: each text byte for
byte against rg's own, read through tools/gen_docs.py's grepperize (grepper's name, home page,
author and version in ripgrep's places: docs/PARITY.md D3), with ripgrep 16.0.0's entries for
the F11 flags spliced in by gen_docs.splice. On other systems than Windows rg's CRs are dropped
(the official Windows release prints them after its template lines; a Unix build has none).

    python tests/doc_compare.py [--grepper PATH] [--rg PATH] [--rg16 PATH]

--version is compared line by line, but for two lines that describe the build itself:
simd(compile) (what each program was compiled for) and the PCRE2 line (grepper's PCRE2 has
no JIT)."""
import argparse
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, os.path.join(ROOT, "tools"))
import gen_docs  # noqa: E402

CASES = [["-h"], ["--help"], ["--generate", "man"], ["--generate", "complete-bash"],
         ["--generate", "complete-zsh"], ["--generate", "complete-fish"],
         ["--generate", "complete-powershell"], ["-V"]]


def run(exe, args):
    r = subprocess.run([exe, *args], capture_output=True, stdin=subprocess.DEVNULL)
    return r.returncode, r.stdout


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--grepper", default=os.path.join(ROOT, "grepper.exe" if os.name == "nt" else "grepper"))
    ap.add_argument("--rg", default=shutil.which("rg"))
    ap.add_argument("--rg16", default=os.environ.get("GREPPER_RG16"), help="ripgrep 16.0.0 (or $GREPPER_RG16)")
    a = ap.parse_args()
    gen_docs.check_rg16(a.rg16)
    # grepper's version, from its own -V
    version = run(a.grepper, ["-V"])[1].decode().strip()[len("grepper "):]
    bad = 0
    for args in CASES:
        g = run(a.grepper, args)
        rc, out = run(a.rg, args)
        text = out.decode("utf-8")
        if args[-1] in gen_docs.SPLICE:
            text = gen_docs.splice(text, run(a.rg16, args)[1].decode("utf-8"), gen_docs.SPLICE[args[-1]])
        want = gen_docs.grepperize(text, version)
        if os.name != "nt":
            want = want.replace("\r", "")
        want = want.encode("utf-8")
        if g != (rc, want):
            bad += 1
            gl, wl = g[1].split(b"\n"), want.split(b"\n")
            k = next((i for i in range(max(len(gl), len(wl))) if i >= len(gl) or i >= len(wl) or gl[i] != wl[i]), None)
            print(f"DIFF {args}: rc {g[0]} vs {rc}; first different line {k + 1 if k is not None else '-'}:")
            if k is not None:
                print(f"  grepper {gl[k] if k < len(gl) else None!r}")
                print(f"  want    {wl[k] if k < len(wl) else None!r}")
    # --version, but for the build's own lines
    g = run(a.grepper, ["--version"])[1].decode().split("\n")
    w = gen_docs.grepperize(run(a.rg, ["--version"])[1].decode(), version).split("\n")
    skip = lambda l: l.startswith("simd(compile):") or l.startswith("PCRE2 ")
    gk = [l for l in g if not skip(l)]
    wk = [l for l in w if not skip(l)]
    if gk != wk or len(g) != len(w):
        bad += 1
        print(f"DIFF --version:\n  grepper {g!r}\n  want    {w!r}")
    n = len(CASES) + 1
    print(f"{n - bad}/{n} texts match rg")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
