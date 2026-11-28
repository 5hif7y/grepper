# Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT
"""Writes PCRE2 10.43's integer constants as Odin, evaluated by the C compiler.

The object-like #defines and enum members of the given headers (or of a .c file, for its
file-local ones) are collected by name; a generated C program, built in WSL with pcre2-sys's
defines and the headers included, prints each value. So every #ifdef (EBCDIC, UTF,
SUPPORT_UNICODE) is resolved as the library resolves it. Names that are not integer
constants (types, string macros) fail to compile and are dropped.

Usage: python gen_consts.py <pcre2 upstream dir> <out.odin> <file>... [--include <file.c>]
"""
import os
import re
import subprocess
import sys
import tempfile

DEFINE = re.compile(r"^\s*#\s*define\s+([A-Za-z_][A-Za-z0-9_]*)(\s+(.*))?$")
ENUM = re.compile(r"\benum\s*(?:[A-Za-z_][A-Za-z0-9_]*)?\s*\{(.*?)\}", re.S)
INTEGERISH = re.compile(r"^[\sA-Za-z0-9_()+\-*/%<>|&~^'\\x?:,.]*$")
SKIP = {"PRIV", "PCRE2_SUFFIX", "PCRE2_CALL_CONVENTION", "PCRE2_EXP_DECL", "PCRE2_EXP_DEFN",
        "PCRE2_CODE_UNIT_WIDTH", "PCRE2_STATIC", "FALSE", "TRUE", "HAVE_CONFIG_H",
        "PCRE2_EXPORT", "PCRE2_UNUSED", "NLBLOCK", "PSSTART", "PSEND"}
FLAGS = ("-w -DPCRE2_CODE_UNIT_WIDTH=8 -DHAVE_STDLIB_H=1 -DHAVE_MEMMOVE=1 -DHAVE_CONFIG_H=1 "
         "-DPCRE2_STATIC=1 -DSTDC_HEADERS=1 -DSUPPORT_PCRE2_8=1 -DSUPPORT_UNICODE=1 -DSUPPORT_JIT=1")


def strip_comments(s):
    s = re.sub(r"/\*.*?\*/", " ", s, flags=re.S)
    return re.sub(r"//[^\n]*", " ", s)


def collect(path):
    text = open(path, encoding="latin-1").read()
    text = re.sub(r"\\\n", " ", text)
    body = strip_comments(text)
    names = []
    for line in body.split("\n"):
        m = DEFINE.match(line)
        if not m:
            continue
        name, value = m.group(1), (m.group(3) or "").strip()
        if line[m.end(1):].startswith("("):
            continue
        if not value or '"' in value or "{" in value or not INTEGERISH.match(value):
            continue
        names.append((name, True))
    for m in ENUM.finditer(body):
        for item in m.group(1).split(","):
            n = re.match(r"\s*([A-Za-z_][A-Za-z0-9_]*)", item)
            if n:
                names.append((n.group(1), False))
    return names


def program(names, include):
    prog = ['#define PCRE2_CODE_UNIT_WIDTH 8', '#include <stdio.h>', '#include "config.h"',
            '#include "pcre2_internal.h"']
    if include:
        prog.append('#include "%s"' % include)
    prog.append("int main(void) {")
    where = {}
    for n, is_macro in names:
        if is_macro:
            prog.append("#ifdef %s" % n)
        where[len(prog) + 1] = n
        prog.append('  printf("%s :: %%lld\\n", (long long)(%s));' % (n, n))
        if is_macro:
            prog.append("#else")
            prog.append('  printf("// %s: not defined in this configuration\\n");' % n)
            prog.append("#endif")
    prog.append("  return 0;")
    prog.append("}")
    return "\n".join(prog) + "\n", where


def wslpath(p):
    return subprocess.check_output(["wsl", "-d", "archlinux", "wslpath", "-a", p.replace("\\", "/")]).decode().strip()


def main():
    up, out = sys.argv[1], sys.argv[2]
    rest = sys.argv[3:]
    include = None
    if "--include" in rest:
        i = rest.index("--include")
        include = rest[i + 1]
        rest = rest[:i] + rest[i + 2:]
    names, seen = [], set()
    for f in rest:
        for n, is_macro in collect(os.path.join(up, f)):
            # pcre2_xxx and _pcre2_xxx alias functions, types and tables, not values
            if n.startswith("pcre2_") or n.startswith("_pcre2_"):
                continue
            if n in seen or n in SKIP or n.endswith("_H_IDEMPOTENT_GUARD") or n.startswith("PCRE2_H"):
                continue
            seen.add(n)
            names.append((n, is_macro))
    wsl_up = wslpath(up)
    for _ in range(30):
        text, where = program(names, include)
        with tempfile.TemporaryDirectory() as d:
            src = os.path.join(d, "c.c")
            open(src, "w").write(text)
            cmd = ("cc %s -I%s/src -I%s/include %s -no-pie -Wl,--unresolved-symbols=ignore-all -o /tmp/gen_consts_bin 2>/tmp/gen_consts_err "
                   "&& /tmp/gen_consts_bin; cat /tmp/gen_consts_err >&2" % (FLAGS, wsl_up, wsl_up, wslpath(src)))
            r = subprocess.run(["wsl", "-d", "archlinux", "sh", "-c", cmd], capture_output=True)
        err = r.stderr.decode("latin-1")
        bad = {where[int(m.group(1))] for m in re.finditer(r"c\.c:(\d+):\d+:", err)
               if int(m.group(1)) in where}
        if not bad:
            if " error" in err:
                sys.exit(err[:3000])
            break
        names = [n for n in names if n[0] not in bad]
    lines = [l for l in r.stdout.decode("latin-1").split("\n") if " :: " in l or l.startswith("// ")]
    if len(lines) != len(names):
        sys.exit("expected %d values, got %d" % (len(names), len(lines)))
    with open(out, "w", encoding="utf-8", newline="\n") as f:
        f.write("// Generated by tools/pcre2_oracle/gen_consts.py from PCRE2 10.43 (pcre2-sys 0.2.9): %s.\n"
                % ", ".join(rest + ([include] if include else [])))
        f.write("// Do not edit. PCRE2 is Copyright (c) 1997-2024 University of Cambridge, BSD-3-Clause\n")
        f.write("// (src/pcre2/LICENCE).\n")
        f.write("package pcre2\n\n")
        for l in lines:
            f.write(l + "\n")
    print("%d constants -> %s" % (len(lines), out))


main()
