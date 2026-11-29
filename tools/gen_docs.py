"""Generate src/doc_text.odin from ripgrep 14.1.1's own help, man page and completions.

    python tools/gen_docs.py [--rg PATH] [--rg16 PATH]

The texts are rg 14.1.1's output (`-h`, `--help`, `--generate man|complete-*`), byte for byte,
with grepper's name, home page and author in ripgrep's places (docs/PARITY.md D3): see
`grepperize`. The flags grepper adopted from ripgrep 16.0.0 (F11: --in, --in0, -G/--glob-not,
--max-bytes, the threads variable) get rg 16.0.0's entries for them, spliced into 14.1.1's
texts: see `splice`. The version, which rg prints in the help's first line and twice in the man
page, becomes the placeholder VERSION_MARK, filled at run time. tests/doc_compare.py checks
grepper's output against rg's through the same functions."""
import argparse
import difflib
import os
import re
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)

RG_VERSION = "14.1.1 (rev 4649aa9700)"
HOME = "https://github.com/5hif7y/grepper"
AUTHOR = "Matías Alemán (5hif7y)"
VERSION_MARK = "\x01VERSION\x01"
DATE = "2026-11-29"

TEXTS = [
    ("DOC_HELP_SHORT", ["-h"]),
    ("DOC_HELP_LONG", ["--help"]),
    ("DOC_MAN", ["--generate", "man"]),
    ("DOC_COMPLETE_BASH", ["--generate", "complete-bash"]),
    ("DOC_COMPLETE_ZSH", ["--generate", "complete-zsh"]),
    ("DOC_COMPLETE_FISH", ["--generate", "complete-fish"]),
    ("DOC_COMPLETE_POWERSHELL", ["--generate", "complete-powershell"]),
]


def grepperize(text, version=VERSION_MARK):
    """rg's text with grepper's name, home page, author and version (URLs into ripgrep's own
    documentation, .rgignore, RIPGREP_CONFIG_PATH and ripgreprc are left as they are: grepper
    reads those files and variables, and has no copies of those documents)."""
    out = []
    # URLs are kept whole; the project's home page is grepper's
    for part in re.split(r"(https?://[^\s'\"\\)]+)", text):
        if part.startswith("http"):
            out.append(HOME if part == "https://github.com/BurntSushi/ripgrep" else part)
            continue
        part = part.replace("ripgrep (rg)", "grepper")
        part = part.replace("Andrew Gallant <jamslam@gmail.com>", AUTHOR)
        part = re.sub(r"\bRipgrep\b", "Grepper", part)
        part = re.sub(r"\bripgrep\b", "grepper", part)
        part = re.sub(r"\bRG\b", "GREPPER", part)
        # the command, and the completion functions named after it (_rg, _rg_types)
        part = re.sub(r"(?<![A-Za-z0-9./\-])_rg(?![A-Za-z0-9])", "_grepper", part)
        part = re.sub(r"(?<![A-Za-z0-9./\-])_rg_", "_grepper_", part)
        part = re.sub(r"(?<![A-Za-z0-9./\-_])rg(?![A-Za-z0-9])", "grepper", part)
        out.append(part)
    text = "".join(out)
    text = text.replace("grepper " + RG_VERSION, "grepper " + version)
    text = text.replace(RG_VERSION, version)
    text = text.replace("2024-09-08", DATE)
    return text


RG16_VERSION = "ripgrep 16.0.0"

# what names an F11 flag in rg 16.0.0's texts (the man page escapes its dashes)
F11 = re.compile(r"(?:-|\\-){2}(?:in0?|glob-not|glob\\-not|max-bytes|max\\-bytes)(?![\w-])"
                 r"|-l (?:in0?|glob-not|max-bytes) |-s G |\\?-G\b|'G'|INPUTFILE|RIPGREP_THREADS"
                 r"|ENVIRONMENT VARIABLES")

# the hyperlink aliases 16.0.0 added (cursor, zed), in --help's and the man page's list; the
# completions keep 14.1.1's, which complete no alias
ALIASES = re.compile(r"(?<![a-z])cursor\b.*(?<![a-z])zed\b", re.S)  # the man page writes \fBcursor\fP
ALIAS_TEXTS = {"--help", "man"}

# how each text takes rg 16.0.0's entries: "block", the differing hunks that name an F11 flag
# whole; "man", the same in 14.1.1's entry separator; "lines", only their lines that name one
# (rg 16 also renamed fish's helper on the lines around them); "zsh", explicit lines (rg 16
# regrouped its zsh script). The key is the text's last argument.
SPLICE = {"-h": "lines", "--help": "block", "man": "man", "complete-bash": "block",
          "complete-zsh": "zsh", "complete-fish": "lines", "complete-powershell": "lines"}

# (rg 14.1.1's line, the lines put after it): rg 16.0.0's descriptions in 14.1.1's style
ZSH_F11 = [
    ("    '*'{-g+,--glob=}'[include/exclude files matching specified glob]:glob'\n",
     "[exclude files matching specified glob]",
     "    '*'{-G+,--glob-not=}'[exclude files matching specified glob]:glob'\n"),
    ("    '(1)*'{-f+,--file=}'[specify file containing patterns to search for]: :_files'\n",
     "'*--in=[specify text file containing paths to search]: :_files'\n",
     "    '*--in=[specify text file containing paths to search]: :_files'\n"
     "    '*--in0=[specify binary file containing NUL-terminated paths to search]: :_files'\n"),
    ("    '(-m --max-count)'{-m+,--max-count=}'[specify max number of matches per file]:number of matches'\n",
     "'--max-bytes=[limit how many bytes are searched per file]",
     "    '--max-bytes=[limit how many bytes are searched per file]:number of bytes'\n"),
]


def splice(t14, t16, kind):
    """rg 14.1.1's text with rg 16.0.0's entries for the F11 flags; RIPGREP_THREADS is
    GREP_THREADS in grepper (docs/PARITY.md F11). kind is a key of SPLICE."""
    how = SPLICE[kind]
    wanted = lambda s: F11.search(s) or (kind in ALIAS_TEXTS and ALIASES.search(s))
    if how == "zsh":
        # a template: \r\n from the official Windows release, \n from a Unix build
        nl14 = "\r\n" if "\r\n" in t14 else "\n"
        nl16 = "\r\n" if "\r\n" in t16 else "\n"
        out = t14
        for anchor, in16, add in ZSH_F11:
            anchor, in16, add = anchor.replace("\n", nl14), in16.replace("\n", nl16), add.replace("\n", nl14)
            assert out.count(anchor) == 1 and in16 in t16, anchor
            out = out.replace(anchor, anchor + add)
        return out
    a, b = t14.splitlines(True), t16.splitlines(True)
    out = []
    for tag, i1, i2, j1, j2 in difflib.SequenceMatcher(None, a, b, autojunk=False).get_opcodes():
        if tag == "equal" or not wanted("".join(a[i1:i2] + b[j1:j2])):
            out += a[i1:i2]
        elif how == "block":
            out += b[j1:j2]
        elif how == "man":
            # rg 16.0.0 starts each flag's entry with .TP, 14.1.1 with .sp
            out += [".sp" + l[3:] if l.rstrip("\r\n") == ".TP" else l for l in b[j1:j2]]
        else:
            out += a[i1:i2] + [l for l in b[j1:j2] if wanted(l)]
    return "".join(out).replace("RIPGREP_THREADS", "GREP_THREADS")


def check_rg16(rg16):
    if not rg16:
        sys.exit("--rg16 (ripgrep 16.0.0) is needed for the F11 flags' entries")
    ver = subprocess.run([rg16, "--version"], capture_output=True, text=True).stdout
    if not ver.startswith(RG16_VERSION):
        sys.exit("expected %s, got %s" % (RG16_VERSION, ver.splitlines()[:1]))


def rg_text(rg, args):
    return subprocess.run([rg, *args], capture_output=True, check=True).stdout.decode("utf-8")


def odin_string(s):
    out = ['"']
    for c in s:
        if c == "\\":
            out.append("\\\\")
        elif c == '"':
            out.append('\\"')
        elif c == "\n":
            out.append("\\n")
        elif c == "\t":
            out.append("\\t")
        elif c == "\r":
            out.append("\\r")
        elif c == "\x01":
            out.append("\\x01")
        else:
            out.append(c)
    out.append('"')
    return "".join(out)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--rg", default=shutil.which("rg"))
    ap.add_argument("--rg16", default=os.environ.get("GREPPER_RG16"), help="ripgrep 16.0.0 (or $GREPPER_RG16)")
    a = ap.parse_args()
    ver = subprocess.run([a.rg, "--version"], capture_output=True, text=True).stdout.splitlines()[0]
    if RG_VERSION not in ver:
        sys.exit("expected ripgrep %s, got %s" % (RG_VERSION, ver))
    check_rg16(a.rg16)
    lines = ["// Generated by tools/gen_docs.py from %s's -h, --help and --generate output," % ver,
             "// with %s's entries for the flags adopted from it (F11)." % RG16_VERSION,
             "// Do not edit. SPDX-License-Identifier: MIT (ripgrep's texts: MIT OR Unlicense)",
             "package grepper", "",
             "// the place of the version in the texts, filled at run time",
             "DOC_VERSION_MARK :: %s" % odin_string(VERSION_MARK), ""]
    for name, args in TEXTS:
        # the CRs are kept: the official Windows release prints the lines that come from its
        # templates (include_str!, checked out with CRLF) with \r\n; grepper drops them on
        # other systems, where rg's builds have none
        text = splice(rg_text(a.rg, args), rg_text(a.rg16, args), args[-1])
        lines.append("%s :: %s" % (name, odin_string(grepperize(text))))
        lines.append("")
    path = os.path.join(ROOT, "src", "doc_text.odin")
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(lines))
    print("wrote", path)


if __name__ == "__main__":
    main()
