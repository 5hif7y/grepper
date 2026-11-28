#!/usr/bin/env python3
# Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
"""-E labels against ripgrep: every WHATWG label encoding_rs knows, and labels it does not.

Each label of src/encoding_data.odin (as given, in upper case, padded with ASCII whitespace)
decodes a file of every byte value; the output and exit code must equal rg 14.1.1's. Labels
that are not labels (unknown names, the replacement encoding, a space inside, over-long ones)
must fail with rg's message. Labels of encodings grepper does not decode yet are counted
apart: grepper refuses them, rg decodes.

usage: python tests/encoding_labels.py [--grepper PATH] [--rg PATH]
"""
import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
from encoding_fuzz import PORTED  # noqa: E402

BAD = ["foo", "replacement", "csiso2022kr", "hz-gb-2312", "utf 8", "", "  ", "utf-8x", "x" * 20,
       "unicode-1-1-utf-8 ", "l1\x0b", "\x0cl1\r\n", "iso-8859-1;", "UTF-16"]


def main():
    sys.stdout.reconfigure(errors="backslashreplace")
    ap = argparse.ArgumentParser()
    ap.add_argument("--grepper", default=os.path.join(ROOT, "grepper.exe" if os.name == "nt" else "grepper"))
    ap.add_argument("--rg", default=shutil.which("rg"))
    a = ap.parse_args()
    src = open(os.path.join(ROOT, "src", "encoding_data.odin"), encoding="utf-8").read()
    labels = re.findall(r'"([^"]*)"', re.search(r"LABELS_SORTED := \[\d+\]string\{(.*?)\n\}", src, re.S).group(1))
    encs = re.findall(r"\.(\w+),", re.search(r"ENCODINGS_IN_LABEL_SORT := \[\d+\]Encoding\{(.*?)\n\}", src, re.S).group(1))
    variant = dict(re.findall(r"\t\.(\w+) = \.(\w+),", re.search(r"ENCODING_VARIANT := \[Encoding\]Encoding_Variant\{(.*?)\n\}", src, re.S).group(1)))
    bad = total = refused = 0
    with tempfile.TemporaryDirectory() as tmp:
        path = os.path.join(tmp, "all.bin")
        with open(path, "wb") as f:
            f.write(bytes(range(256)) + b"\nalpha\n" + bytes(range(255, -1, -1)) + b"\n")
        cases = []
        for l, e in zip(labels, encs):
            for form in (l, l.upper(), "\t " + l + " \n"):
                cases.append((form, variant[e] in PORTED))
        cases += [(b, True) for b in BAD]
        for label, ported in cases:
            args = ["-a", "-n", "-E", label, ".", path]
            r = subprocess.run([a.rg, *args], capture_output=True)
            g = subprocess.run([a.grepper, *args], capture_output=True)
            if not ported and r.returncode != 2:
                refused += 1
                continue
            total += 1
            same = (g.returncode, g.stdout) == (r.returncode, r.stdout)
            if r.returncode == 2:
                same = same and g.stderr.replace(b"grepper:", b"rg:") == r.stderr
            if not same:
                bad += 1
                print(f"DIFF -E {label!r}: rg rc={r.returncode} {r.stderr[:120]!r} grepper rc={g.returncode} {g.stderr[:120]!r}")
                if g.stdout != r.stdout:
                    print(f"  rg {r.stdout[:80]!r}\n  grepper {g.stdout[:80]!r}")
    print(f"{total - bad}/{total} labels match rg ({refused} of encodings not ported yet)")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
