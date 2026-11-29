# Feature parity with ripgrep 14.1.1

Every flag and behaviour of ripgrep 14.1.1, and where grepper stands on it. A row is done only
when `tests/compare.py` has cases for it that match ripgrep byte for byte (stdout and exit code).

The exception is ripgrep's own bugs (section 6): grepper fixes them instead of copying them. A
fixed bug's case carries the expected output, and the test also runs rg 14.1.1 and reports
whether it still shows the bug, so the difference stays documented.

SIMD rule: every vectorised step is an NVOL kernel. Where ripgrep's dependencies use SIMD that
NVOL lacks, the kernel is written in NVOL first (with its tests against NVOL's interpreter and
its benchmark against the crate it replaces), then used here.

Speed: grepper is meant to beat ripgrep on every row of `tests/bench.py`, not to tie it.
NVOL is grepper's own SIMD, so a slow row is fixed in NVOL (a new or better kernel) or in
how grepper uses it, never accepted as a limit of a dependency.

Status: `done`, `partial` (what is missing is said), `todo`.

## 1. Searcher and standard printer (grep-searcher, grep-printer)

| Feature | Flags | Status |
|---|---|---|
| line numbers, headings, filenames, colours | `-n -N -H -I --heading --no-heading --color` | done |
| count, files with matches | `-c -l` | done |
| binary files: quit when walked, note when explicit | | done |
| context lines and separators | `-A -B -C --context-separator --no-context-separator` | done |
| invert match | `-v` | done |
| max count | `-m` | done |
| print every line | `--passthru` | done |
| quiet | `-q` | done |
| byte offset, column | `-b --column` | done |
| only matching | `-o` | done |
| vim format | `--vimgrep` | done |
| replacement, with `$1 ${name}` captures | `-r` | done (standard printer; `--json` ignores it, as 14.1.1) |
| count every match, files without a match, zero counts | `--count-matches --files-without-match --include-zero` | done |
| NUL after paths, path separator | `-0 --path-separator` | done |
| field separators | `--field-match-separator --field-context-separator` | done |
| long lines | `-M --max-columns-preview` | done: the preview cuts after N grapheme clusters, bstr 1.10.0's UAX #29 regex compiled on grepper's own engine (`src/grapheme.odin`) |
| trim leading whitespace | `--trim` | done |
| colour specs | `--colors` | done |
| pretty | `-p` | done |
| buffering | `--line-buffered --block-buffered` | done: accepted; grepper writes each file's output whole |
| statistics | `--stats` | done |
| JSON Lines output (base64 for invalid UTF-8) | `--json` | done |
| hyperlinks | `--hyperlink-format --hostname-bin` | done: grep-printer's formats, aliases and errors, the OSC 8 links of the standard, summary and path printers (only with colours), paths canonicalised as `Path::canonicalize` and percent-encoded, `{host}` from `--hostname-bin` or the platform, `{wslprefix}` from `WSL_DISTRO_NAME` (`src/hyperlink.odin`) |
| stdin when no path and stdin is not a terminal; `-` as a path | | done |
| search binary files | `--binary -a` | done |
| line terminators | `--crlf --null-data` | done |
| stop on the first non-matching line after a match | `--stop-on-nonmatch` | done |
| memory maps | `--mmap --no-mmap` | done |

## 2. Regex (regex-syntax, regex-automata)

| Feature | Flags | Status |
|---|---|---|
| ripgrep's regex syntax, parsed by a port of regex-syntax (errors as ripgrep's) | | done |
| Unicode classes, `\p{..}`, Unicode `\d \w \s \b`, simple case folding | | done |
| case modes | `-i -s -S` | done |
| word and line patterns | `-w -x` | done |
| multiline | `-U --multiline-dotall` | done (the regex runs on the PikeVM alone in this mode; the lazy DFA is for lines) |
| no Unicode | `--no-unicode` | done |
| patterns from a file | `-f` | done |
| literal extraction (prefixes, inner, suffixes) feeding NVOL prefilters | | partial: patterns that are only literals go to NVOL memmem or Teddy; a regex has no prefilter yet |
| engines: lazy DFA, PikeVM, bounded backtracker, one-pass | `--engine --dfa-size-limit --regex-size-limit` | partial: lazy DFA, PikeVM, bounded backtracker, one-pass; both size limits applied as rg (`--regex-size-limit`: `src/regex_nfa_size.odin`, `tests/size_limit.py`); `--engine default`, `auto` (PCRE2 when the default engine refuses the regex, both errors when PCRE2 refuses it too) and `pcre2`, as rg |
| PCRE2 | `-P --pcre2-version` | done: a port of PCRE2 10.43's compiler and interpreter (`src/pcre2`), behind grep-pcre2's matcher (`src/matcher_pcre2.odin`); errors and match errors as rg prints them; `--pcre2-version` says the JIT is unavailable, as it is. Where the interpreter and rg's JIT answer differently: section 5b (`tests/pcre2_rg.py`) |

## 3. Walk and filters (ignore, globset)

| Feature | Flags | Status |
|---|---|---|
| `.gitignore`, `.ignore`, `.rgignore`, `.git/info/exclude`, hidden files (the Windows hidden attribute too) | `--hidden --no-ignore` | done |
| skipping the file stdout is redirected to | | done: in search mode the walk skips stdout's file (a hard link to it too), not a path given on the command line; device and inode (Unix, d_ino first), volume serial and file index (Windows) (`tests/stdout_skip.py`) |
| glob overrides, case-insensitive | `-g --iglob --glob-case-insensitive` | done |
| file types (ripgrep's default table) | `-t -T --type-add --type-clear --type-list` | done |
| the ignore toggles | `--no-ignore-dot -exclude -files -global -parent -vcs --no-require-git` | done |
| global gitignore (`core.excludesFile`), parent directories' ignore files | | done |
| extra ignore files | `--ignore-file --ignore-file-case-insensitive` | done |
| unrestricted | `-u -uu -uuu` | done |
| depth, size, symlinks, one file system | `-d --max-filesize -L --one-file-system` | partial: `-L` and `--one-file-system` are ported but have no test (symlinks need privileges on Windows) |
| sorting | `--sort --sortr --sort-files` | done |
| file listing | `--files` | done |

## 4. Input (encoding, decompression, preprocessors)

| Feature | Flags | Status |
|---|---|---|
| BOM sniffing, UTF-16 transcoding, explicit encodings | `-E` | done: encoding_rs_io's reader and all of encoding_rs's decoders (`src/decode.odin`, `src/encoding.odin`, `src/encoding_cjk.odin`, data generated by `tools/gen_encoding_data.py`); scalar, level with rg or ahead; an NVOL UTF-16 kernel (G2) could go further |
| decompression through external tools | `-z` | done: grep-cli 0.1.10's twelve rules and its command reader (`src/decompress.odin`), the Windows spawn in std's way (`src/decompress_windows.odin`), with 16.0.0's #3222 and #3342; level with rg (gzip-bound). `tests/zip_compare.py` |
| preprocessors | `--pre --pre-glob` | done: the preprocessor search and its Override globs (`src/search_worker.odin`), std's spawn on each system (batch files through cmd.exe with std's quoting on Windows, `posix_spawnp` on Linux) and Command's Debug in the messages (`src/decompress*.odin`). `tests/pre_compare.py` |

## 5. Command line and configuration

| Feature | Flags | Status |
|---|---|---|
| short flags combined, attached values | | done |
| every `--no-` negation ripgrep accepts | | done |
| configuration file | `RIPGREP_CONFIG_PATH --no-config` | done |
| messages | `--no-messages --no-ignore-messages --debug --trace` | done: `--debug`/`--trace` log every record rg 14.1.1 logs, with its level, target and message, in its order (`src/logger.odin`, `tests/log_compare.py`); the differences are in the F9 entry under Done |
| help, version, man page and completions | `-h --help -V --generate` | done: rg 14.1.1's texts byte for byte with grepper's name, home page and author (D3), generated by `tools/gen_docs.py`, the Windows release's line endings kept on Windows, with rg 16.0.0's entries for the F11 flags (`tests/doc_compare.py`) |
| threads | `-j GREP_THREADS` | done (`GREP_THREADS` is rg 16.0.0's `RIPGREP_THREADS`, D2) |
| flags from rg 16.0.0 | `--in --in0 -G/--glob-not --max-bytes` | done (F11, `tests/rg16_compare.py`) |

## 6. ripgrep 14.1.1 bugs that grepper fixes

Status: `todo`, `fixed` (with its case in `tests/compare.py`), `already` (grepper never had it).

### Found during the port

Each one reproduced with rg 14.1.1 on Windows.

| # | Bug | Reproduction | Upstream | Status |
|---|---|---|---|---|
| B1 | `\p{name!=value}` matches as `\p{name=value}`: regex-syntax 0.8.4's translator reads the class's `negated` field instead of `is_negated()` | `printf 'alpha \xce\xb1\xce\xb2\n' \| rg -o '\p{sc!=Greek}+'` prints `αβ` | fixed in regex-syntax 0.8.12 (`is_negated()`) | fixed |
| B2 | Parent-directory ignore rules with several roots depend on root order and thread scheduling: the cached ancestor nodes keep the `absolute_base` of the root that built them | in `tests/fixtures/tree` (`.gitignore` has `docs/**/draft*`), `rg -l alpha src docs` prints `docs\a\b\draft1.md` in 6 of 8 runs; with `-j1` in 8 of 8; `rg -l alpha docs` in 0 of 8 | 15.2.0, BUG #3320 #3376 #3419 | fixed |
| B3 | Parent-directory ignore rules miss paths below the root: the path is made absolute after stripping the matching node's directory, not the root's, so the directories between them are lost | a git repo with `.gitignore` = `docs/a/b/draft*`: `rg -l alpha docs` prints `docs\a\b\draft1.md`, which `git check-ignore` ignores | 15.0.0, BUG #829 #2731 #2747 #2770 #2778 #2836 #2933 #3067 | fixed |
| B4 | A NUL past the first 64 KiB fill: which lines print before the binary cut depends on how many bytes each read returns | three identical runs of an 8-literal search over the Research-LLOG tree printed 0, 8 and 8 lines of `ripgrep/tests/data/sherlock-nul.txt` (NUL at 77041) | not reported | already: grepper models full reads and prints the same lines every run |
| B5 | `--ignore-file` and global gitignore patterns anchored at the working directory miss a search path given with `..` | from `a/b/c`, with `/haystack` in the ignore file, `rg --files --ignore-file F ../../..` lists `../../../a/b/c/haystack` (rg 16.0.0 too); with the absolute path, 16.0.0 ignores it | not fixed upstream | todo |
| B6 | A root path that does not exist (and, with `-L`, a dangling symlink) is reported in two forms depending on the thread count: walkdir's `IO error for operation on P:` with one thread, the bare OS message from the parallel walker | `rg -j1 -l alpha nope plain.txt` prints `rg: nope: IO error for operation on nope: The system cannot find the file specified. (os error 2)`, `-j4` prints `rg: nope: The system cannot find the file specified. (os error 2)`; rg 16.0.0 the same | not reported | already: grepper prints the one-thread form at any thread count |
| B7 | A write error on stdout is lost when the output fits stdout's 8 KiB buffer: the buffer is flushed when it is dropped at exit, and that error is ignored, so the output is gone with exit 0 and no message | Linux: `rg --type-list > /dev/full` and `rg -m1 e f.txt > /dev/full` exit 0 with nothing on stderr; rg 16.0.0 the same | not reported | fixed: grepper writes each file's output when it is searched and reports the error (`tests/pipe_compare.py`, cases marked FIX) |

### Fixed upstream after 14.1.1

From ripgrep's CHANGELOG (15.0.0 to 16.0.0), the fixes that touch what grepper ports. Each is
reproduced against rg 14.1.1 before it is fixed; one that does not reproduce on Windows is
recorded here as such.

| Upstream | Bug | Area | Status |
|---|---|---|---|
| #3526 | hyperlink paths with bytes that are not UTF-8 put those bytes into the escape sequence | hyperlinks | fixed as 16.0.0 does (144ea1e): such bytes are percent-encoded (`tests/compare.py`, on Unix) |
| #3577 | the hostname buffer has no room for the NUL when the name is HOST_NAME_MAX long | hyperlinks | fixed as 16.0.0 does (e082e98): one byte more |
| #1332 #3001 | `rg -vf file` with an empty `file` should match every line | patterns | fixed, also under `-i`/`-S`, where 16.0.0 still prints nothing |
| regex #1354 (regex 1.13.1, regex-automata 0.4.18) | the reverse suffix (and reverse inner) search reports the first literal candidate it confirms, even when a match starting earlier ends at a later one: `rg -o '[a-c][^
]*xz|z'` on `a z xz` prints `z` twice, where the leftmost-first match is `a z xz` (rg 16.0.0 prints `a z xz`) | regex | fixed: both strategies are used only when regex-automata 0.4.18's proofs hold (`src/meta_prefix.odin`, `src/meta_reverse_inner.odin`, unit tests in `src/meta_prefix_test.odin`; regex's own 20 regression tests for them in `tests/regex_regression.py`: grepper 39/39 searches, rg 14.1.1 19/39); 0.4.18's proofs are conservative (rg 16.0.0 keeps `-U '[A-Z][a-z]+Error'` on the Core search, 1,458 ms on the 524 MiB file); grepper adds two of its own (P8: 376 ms, rg 14.1.1 407), checked by `tests/reverse_proof_fuzz.py` against rg 16.0.0 |
| #2177 | a UTF-8 BOM at the start of `.gitignore` (and the other ignore files) is part of the first pattern | ignore | fixed |
| #2944 | `--stats` "bytes searched" can be wrong | printer | fixed |
| #2990 | globs ending in `.` are mishandled | globset | fixed |
| #3100 | `-r` drops line terminators | replace | fixed |
| #3108 | `-q --files-without-match` inverts the exit code | exit codes | fixed |
| #3173 | ancestor ignore filter wrong for whitelisted hidden files | ignore | fixed with B3 (the `.` root case is part of that code); on Windows 14.1.1 does not show it, since prefixes are stripped by components |
| #3178 | `--json` summary statistics wrong | printer | fixed |
| #3179 | absolute paths with a global gitignore | ignore | fixed (`--ignore-file` and the global gitignore) |
| #3593 | `-v -m N -A k` prints the rest of the input as matches | searcher | does not apply: 14.1.1 prints the issue's case right (`1:a 2:b 3-foo`); the bug came with 15.x. `tests/line_paths.py` holds grepper to the behaviour the issue expects |
| #3581 #1764 | `-g !DIRNAME/` does not match when the working directory is `DIRNAME` | globs | fixed |
| #3605 #3604 | an ignore file stops being read at an invalid UTF-8 line | ignore | already: grepper reads the lines after it, with no message, as 16.0.0 |
| #3527 | a lone `!` line in a gitignore is not a no-op | ignore | fixed |
| #3477 | trailing spaces in gitignore patterns are parsed wrongly | ignore | fixed |
| #2745 | glob character classes match the path separator | globset | fixed |
| #3609 #3603 | partial path components accepted when stripping prefixes | paths | todo: Unix only (Windows strips by components), to reproduce on Linux |
| #2958 | control codes in paths are printed raw | printer | todo: only when stdout or stderr is a terminal, which compare.py cannot see; needs a console harness |
| #3484 | Scheme files are part of the Lisp type | types | fixed: 14.1.1's table with only this change (types added after 14.1.1 are not taken) |
| #2552 | `-L` reports broken symlinks that are ignored | walk | todo: this account cannot create symlinks (WinError 1314); to try with junctions or on Linux |
| #3534 | symlink loops above the search root are not detected | walk | todo: as #2552 |
| #3382 | buffered matches lost after an error in a parallel search | walk | fixed: grepper's walk prints a search's buffer after its error; shown with a truncated archive under `-z -j2` (`tests/zip_compare.py`, rg 14.1.1 prints nothing) |
| #3617 | on Windows, stdout that is a pipe is compared against the searched files | walk | fixed as 16.0.0 does (138deed): only a stdout that is a disk file (GetFileType) is compared, so a pipe opens no file twice |
| #2094 #3076 | `-m` with `-U` shows too many matches | multiline | fixed in the multi line search only; upstream moved `-m` to the searcher in every mode (a6e0be3), which is where #3593, R16-1 and R16-2 came from, so line mode keeps 14.1.1's |
| #3180 | `-U` with `-r` panics | multiline | fixed (grepper's port panicked the same way) |
| #1983 #3364 | `--json` emits one match per multiline match block | multiline | fixed |
| #3503 | multi-line match discovery gives up past `MAX_LOOK_AHEAD` | multiline | fixed as 16.0.0 does (9c49a25): when the printer's capped view holds no match, it looks again over all the bytes (`tests/compare.py`, with 16.0.0's own case) |
| #3342 | compressed files detected by extension only, not by magic number | `-z` | fixed as 16.0.0 does (76b7708): the first 8 bytes of a file no rule's name matches pick a rule; otherwise it is read as it is, those bytes first |
| #3592 | every `~` in `core.excludesFile` is replaced by the home directory, so `C:/PROGRA~1/foo` breaks | ignore | fixed as 16.0.0 does: only a leading `~` (`tests/rg16_compare.py`) |
| #3127 | an unclosed `[` in an ignore file is an error, where git reads it as a literal | ignore | fixed as 16.0.0 does (f596a5d, not in the CHANGELOG): that `[` and every later one in the line are literals; `-g` and `--pre-glob` keep the error (`tests/rg16_compare.py`) |
| #3222 | decompression commands do not separate flags from paths | `-z` | fixed as 16.0.0 does (4065a9e): `--` before the path |

### ripgrep 16.0.0 regressions grepper does not have

Found comparing the official 16.0.0 Windows build (`ripgrep-16.0.0-x86_64-pc-windows-msvc.zip`,
SHA-256 checked) with 14.1.1 and grepper. Written down here, not reported: issues and pull
requests go to other projects only once grepper and NVOL are finished (decided 2026-11-24).

| # | Bug | Reproduction | grepper |
|---|---|---|---|
| R16-1 | panic `assertion failed: start <= end` (crates/matcher/src/lib.rs:82), exit 127 | `printf 'a\nc\nfoox\nfoo\na\nc\nfoox\n' > h; rg -n -v -m1 -A3 foo h` (`-A2` and `-A1` do not panic); 25 of 500 random `-v -m -A` searches panicked | never panics (`tests/line_paths.py`) |
| R16-2 | the slow line path (a regex with `\A` or `\z`) and the fast one disagree under `-m` with context: past the limit the slow path prints lines as context, the fast path as matches | `printf '1\nx\n2\nx\n3\n' > v; rg -n -v -m2 -A2 x v` prints `5:3`, `rg -n -v -m2 -A2 '\Ax' v` prints `5-3`; 222 of 500 random pairs (`\Afoo`/`^foo`, `foo\z`/`foo$`) differ, 0 with 14.1.1 | both paths agree, as in 14.1.1 (`tests/line_paths.py`: 300/300 on seeds 1-3; 16.0.0 gives 187/300 on seed 1) |
| R16-3 | under `-U`, `-v -m1` prints every inverted line, not the first | `printf 'start
foo
bar baz
qux

foo bar
end
' > m; rg -U -v -n -m1 'foo
bar' m` prints lines 1, 4, 5, 6 and 7; 14.1.1 prints `1:start` | prints `1:start`, as 14.1.1 |

## Pending (regenerated 2026-11-25, after the Speed phase)

Every SIMD step is an NVOL kernel: written and tested in NVOL first (against its interpreter,
benchmarked against the crate it replaces), then used here. "NVOL: has" names a kernel NVOL
already ships; "NVOL: new" one to write there. The order is the order of work. Items finished
since the previous list are under "Done" at the end, with their commits.

The audit of 2026-11-29 (after F11) lists what this list does not: bugs no test sees, memory
that grows with the input, structure and test infrastructure. See `docs/DEBT.md`.

### 1. Speed: beat rg on every row of `tests/bench.py`, and in `-U`

| # | Item | NVOL |
|---|---|---|
| P6 | **debt (2026-11-25, the maintainer's call: the host is busy with other work, so a full benchmark now would not be clean).** The full `tests/bench.py` again, Windows and Linux, on a quiet host (the last runs were noisy: rg itself moved 2x between runs), row by row against rg 14.1.1 and 16.0.0; a row slower than rg becomes an item of its own. Until then each speed item is measured by alternating builds and taking the minimum, its noise noted | none |
| P12b | the full dense DFA when no lazy DFA fits: rg 14.1.1 builds it for regexes of up to 1000 NFA states under its own 1 MiB limit, which `--dfa-size-limit` does not touch, so `--dfa-size-limit 1K -c '[a-z]+ [a-z]+'` over 50 MB takes 240 ms in rg and 1,192 in grepper (PikeVM). Only with a tiny `--dfa-size-limit`; default searches are level (P12) | none |
| P9 | the hang to watch: one Windows run of `-j8 -c -F return` over the Research-LLOG tree passed a 30 s timeout once in 30 runs (a66f938's stress test) and never again in 660 runs. `tests/stress_walk.py` (953f3fb) is the watch: run it after each change to the walk's stack (a deadlocked build is reported 3 hangs in 3 runs; on Linux it dumps every thread with gdb) | none |
| P13 | `-P`'s speed: the port is PCRE2's interpreter, rg runs its JIT. 524 MiB, Windows, best of 3: 1.4-2.0x rg's time where a literal leads (`Sherlock Holmes` 2,112 ms vs 1,077, `(?<=Sherlock )Holmes` 1,780 vs 1,275, `zq_never_here_7` 1,543 vs 1,037), 10-16x on classes and backreferences (`\w+ing\b` 32,412 vs 2,015, `(\w)\1` 39,218 vs 3,811). First steps: the first and required code units through NVOL's memchr (the port's memchr is scalar), then the line loop (one pcre2_match per line, as rg does, costs more without a JIT) | new: memchr/memchr2 for the start of a match |

### 2. Features still missing (all of rg 14.1.1's and the flags added after it are in)

| # | Item | Flags | NVOL |
|---|---|---|---|
| F12 | what rg 15.0.0 to 16.0.0 added that is not a flag, to decide one by one (D2 covered only the flags): nested `{...}` alternates in globs (#3048), `-r` with `--json` (#1872), the `italic` style and the `highlight` colour type in `--color`/`--colors` (#2841, #3024), files scheduled in command line order under `-j` (#2849), `--generate complete-nushell` (#3425), alias completion for `--hyperlink-format` and the config file in fish's completions (#3096, #3102, #2708), the new default file types | per feature | none |

### 3. rg bugs waiting on something (section 6)

| # | Bug | Waits on |
|---|---|---|
| W1 | #3609 | nothing now: the Linux runs exist (WSL Arch); to reproduce and fix |
| W2 | #2958 | a console harness (T3) |
| W3 | #2552, #3534 | nothing now on Linux (symlinks work there); still directory junctions on Windows |
| W5 | B5 (relative `..` paths against `--ignore-file`) | a fix of grepper's own: rg 16.0.0 has it too |

### 4. Testing and platforms

| # | Item |
|---|---|
| T1 | `-L` and `--one-file-system` cases, on Linux where symlinks and mounts can be made (ported; `tests/log_compare.py` covers a symlink to a file, a dangling one and a FIFO with and without `-L`, the rest is untested) |
| T3 | a console harness for what rg does only on a terminal (#2958, colour defaults) |
| T4 | the fuzzers (`regex_fuzz.py`, `multiline_fuzz.py`, `line_paths.py`) over more seeds in one go, and patterns aimed at each meta strategy in `regex_fuzz.py` too (its `\z` patterns rarely reach a search that prints positions) |
| T5 | more of regex's own testdata through `tests/regex_regression.py`: the other strategies' regression tests, and the tests with options (match kind, Unicode off) that grepper can express as flags |
| T6 | `tests/linux_suite.sh` in the repository: the Linux run lives in a scratch script today (copy, build, every suite, the Odin unit test) |

### 5. Local notes for upstream (sent only when grepper and NVOL are finished)

| # | Project | Note |
|---|---|---|
| N1 | Odin | `os.open` on Linux fills `File.name` with readlink of `/proc/self/fd/N` on every open (`core/os/file_linux.odin`, `_new_file` -> `_get_full_path`): one syscall per file that a caller may never use (8,904 on `/usr/include`); grepper opens with `open(2)` itself (5243715) |
| N2 | Odin | `sync.cond_signal` makes a futex syscall on every call, waiters or not (`core/sync/primitives_atomic.odin`); grepper counts its waiters (a66f938) |
| N3 | ripgrep | B6 (the two forms of a missing root's error) and B2's race seen again (`-l alpha sub d1` loses `sub/deep/` in 41 of 100 runs at `-j4`) |
| N5 | PCRE2 | the pcre2 crate's find_iter (and grep-matcher's) searches again one byte past an empty match, inside a character on UTF-8 text; the interpreter's OP_VREVERSE reads invalid UTF-8 before a MATCH_INVALID_UTF fragment and can crash (10.43 to 10.46); the JIT misplaces `\z` in variable-length lookbehinds, and fails every variable-length lookbehind at a fragment's start; JIT and interpreter differ on invalid UTF-8 and at offsets inside a character, and in the error for a recursion loop. All in `docs/pcre2-findings.md`, to audit before anything is reported |
| N4 | Odin | `resize` on a dynamic array sets its capacity to the new length, so growing a table a row at a time is quadratic on Windows (finding 8, 9196575); narrow stores followed by a wide load of the same bytes stall on store forwarding in `-o:speed` code (finding 9, 430eced); on Windows `os.pipe` makes both ends of a pipe inheritable and `os.process_start` lets the child inherit them all (finding 10, read from the source, not reproduced yet). All in `docs/odin-findings.md`, with findings 1-7, to audit before anything is reported |

### 5b. PCRE2: where grepper's port and rg -P can differ

rg -P runs PCRE2's JIT; grepper runs a port of PCRE2's interpreter (`src/pcre2`), equal to the
C interpreter on every comparison request (`tests/pcre2_compare.py`). Measured on 83,418 random
requests, the C JIT and the C interpreter give the same result on every valid-UTF-8 subject
matched from a character boundary; they differ as below (`docs/pcre2-findings.md`).

| # | Where | grepper | rg 14.1.1 |
|---|---|---|---|
| P-PCRE2-1 | a variable-length lookbehind stepping back over invalid UTF-8 before a MATCH_INVALID_UTF fragment | the fragment's start capped as the subject's start, the interpreter's rule where it does not crash; `GET_UCD` gets a dummy record past U+10FFFF | the JIT's answer (the C interpreter would crash) |
| P-PCRE2-2 | `\z` inside a variable-length lookbehind (`(?<=b?\z)`) | the interpreter's match | the JIT's, at another place |
| P-PCRE2-3 | invalid UTF-8 in the subject; a search started inside a character (ripgrep, with either engine, searches again one byte past an empty match) | each valid fragment searched as a subject, as the interpreter does; a start inside a valid character moved to its end, so matches start only at characters and keep the context before them (the interpreter would take the rest of the character as invalid and lose it) | the JIT's: empty matches inside characters too (`-o -b` offsets inside é, `-r` cutting it in two), as the default engine gives |
| P-PCRE2-4 | a recursion loop (`(?0)`) | error -52 | error -46 |
| P-PCRE2-5 | a variable-length lookbehind at a fragment's start whose minimum is zero (`(?<=a{0,1})c` on `b\xffc`) | the interpreter's: it holds with zero characters | the JIT's: it fails |

### 6. Decisions

| # | Question |
|---|---|
| D1 | **Decided 2026-11-24:** nothing external. PCRE2's features are ported onto grepper's own engine, and every SIMD step they need is written in NVOL; no C library is linked |
| D2 | **Decided 2026-11-24:** the flags rg added after 14.1.1 (`--in`, `-G/--glob-not`, `RIPGREP_THREADS`, `--max-bytes`, POSIX classes in globs, jj repositories, `GIT_CONFIG_GLOBAL`) are taken where useful, under names of grepper's own: generic where possible, and never naming grepper or ripgrep (an environment variable such as `RIPGREP_THREADS` gets a generic name). Each is decided when it is ported. **Decided 2026-11-29 (F11):** rg 16.0.0's flag names are kept (`--in`, `--in0`, `-G/--glob-not`, `--max-bytes`: they name neither program); the threads variable is `GREP_THREADS` |
| D3 | **Decided 2026-11-29:** grepper's help, man page and completions are rg 14.1.1's texts and layout byte for byte, with grepper's name, usage, home page (github.com/5hif7y/grepper) and author (Matías Alemán (5hif7y), no email) in ripgrep's places; links into ripgrep's own documents, `.rgignore`, `RIPGREP_CONFIG_PATH` and `ripgreprc` stay as they are (grepper reads those files and variables) |

### Done since the list of 2026-11-24

| # | What | Commits |
|---|---|---|
| F11 | the flags rg added after 14.1.1 (D2), as rg 16.0.0 has them: `-G/--glob-not` (#3522), `--max-bytes` (#3035, a memory map cut, readers through a limit before the decoder, rg 16's trace lines), `GREP_THREADS` (#3317, with rg 16's error for a value that is not a number, checked even for one file), POSIX classes in glob brackets (#2962, globset's two failure forms), `.jj` as `.git` for require_git (#2842), `GIT_CONFIG_GLOBAL`, `GIT_CONFIG_SYSTEM` and `/etc/gitconfig` for `core.excludesFile` (#3275), `--in` and `--in0` (#273: paths from a file or stdin in their place among the positionals, rg 16's Paths::from_low_args and its messages), the hyperlink aliases `cursor` and `zed` (#3192, #3255, the error listing aliases in display order). Adopted on the way: #3592 and #3127. Found on the way: a missing path under a missing directory reported os error 2 on Windows, where rg reports 3 (Odin's stat folds both; GetFileAttributesExW now). The help, man page and completions take rg 16.0.0's entries for these flags, spliced into 14.1.1's texts by `tools/gen_docs.py` (rg 16's `.TP` separators as 14.1.1's `.sp`, zsh in 14.1.1's groups). `tests/rg16_compare.py` (new): 67/67 against rg 16.0.0 on Windows and Linux; `tests/doc_compare.py` 9/9 | c221609, b7013a5, 7f47289, 928f25c, 316d5dc |
| F10 | `-h`, `--help`, `--generate man`, `complete-bash`, `-zsh`, `-fish`, `-powershell`: rg 14.1.1's own output (`tools/gen_docs.py` reads it from the binary) with grepper's name, home page and author (D3); the version filled in at run time. The official Windows release prints its template lines with CRLF (include_str! of a CRLF checkout) and the rest with LF: kept as such on Windows, dropped elsewhere. `-V` and `--version` in version.rs's layout (`features:+pcre2`, the SIMD compiled for and found at run time, the PCRE2 line without a JIT); a build may name its revision (`-define:GREPPER_REV=...`). `tests/doc_compare.py`: 9/9 Windows and Linux (simd(compile) and the PCRE2 line are the build's own). F11's flags got rg 16.0.0's entries with F11 | d81154e |
| F9 | `--debug` and `--trace`: every log::debug!/trace! record of the crates grepper ports, with rg 14.1.1's level, target and message, in its order (one thread; rg's single-thread search builds the walk before the matcher, the parallel one after it, and grepper follows both): the config file, paths and the stdin heuristic, hostname and hyperlink format, threads; every glob set (globset's strategy counts, and the Glob's Debug with globset's regex string for the regex ones), ignore files opened (parents under the canonical `\\?\` root as rg shows them), the walk's ignored and whitelisted entries with the Match's Debug, `--max-filesize` skips, the haystack filter (std's FileType and Metadata Debug); the matcher (regex-syntax's HIR printer, grep-regex's inner-literal traces with Seq's Debug, the fast line regex, PCRE2's final regex, `--engine auto`'s first error); the decompression rules; binary detection, the searcher's strategy and core traces, the printers' binary lines. Rust's Debug escaping is read from rg itself (`tools/debug_escape/oracle.py`, 877 ranges). `tests/log_compare.py` (46 cases, 48 on Linux, records compared by level, target and message): 46/46 Windows, 48/48 Linux. Deliberate differences: the location is grepper's own source line, `rg::` targets read `grepper::`; `[a-z]+ing`-like regexes log inner-literal extraction where rg logs "already accelerated", since grepper's sound reverse-suffix proofs (P2/P8) refuse the strategy rg 14.1.1 takes; on Windows the haystack filter's line (a symlink to a file, std's Windows Debug of its metadata) is left out, unverifiable here without the symlink privilege; the Linux reference rg, built with Rust 1.100, escapes 11 spacing marks that the official release (and grepper) print as they are. Found on the way: grepper judged acceleration by the Core prefilter whatever the meta strategy, so it built a fast line regex rg does not (`\w+ again`, `a[lp]+ha`); now the strategy's own prefilter, as Regex::is_accelerated (timings level: `\w+ Holmes` 511 -> 487 ms, rg 535; `a[lp]+ha` 406 -> 440, rg 494; best of 3, noisy). Also a use of a slice literal past its procedure (`.rgignore` lost once walk_config moved), and `-L`'s dangling-link error in walkdir's form | 4773718, d19b0e5 |
| F8 | the ignore crate's skip_stdout: in search mode, a walked entry that is the file stdout is redirected to is skipped (14.1.1 checks the inode from readdir first on Unix, then opens the path and compares device and inode, or volume serial and file index on Windows; a failed open is that entry's error), with #3617. `tests/stdout_skip.py` (new: stdout redirected into the tree, a subdirectory, outside it, a hard link, a path given explicitly, `-c -l --files -uuu --sort -j4`): 12/12 Windows and Linux; with the skip off 4/12 | 74e8ad9 |
| F7 | `--hyperlink-format` and `--hostname-bin` as grep-printer 0.2.2 and hiargs.rs: every alias, the parser's errors as flag errors, links around the path (and the line number under a heading when the format has `{line}`), the first match's column even without `--column`, the canonical path (GetFinalPathNameByHandleW, realpath) percent-encoded, `{host}` from the program's trimmed output or GetComputerNameExW/gethostname, `{wslprefix}`. Adopted: #3526, #3577. 16.0.0's aliases (Zed, Cursor) came with F11 (316d5dc). Not adopted: 16.0.0's `std::path::absolute` on Windows (#2865, a speed change that also changes links through junctions and symlinks). 41 cases in `tests/compare.py`, Windows and Linux | 2178fe9 |
| F6 | PCRE2's features (D1: nothing linked), as a port of PCRE2 10.43 (`src/pcre2`, BSD-3-Clause kept): the compiler (F6a) and the interpreter (F6b), equal to the C library on every request of `tests/pcre2_compare.py` (163,698 corpus requests; three seeds of ~180,000), then grep-pcre2's matcher and the flags (F6c): `-P`, `--engine pcre2`, `--engine auto`'s fallback and combined error, `--pcre2-version`, -F/-w/-x/smart case/--crlf/--no-unicode/-U as hiargs.rs sets them, capture names for `-r`, match errors ending the haystack as grep-searcher does (no finish, nothing counted), and #3503. `tests/pcre2_rg.py` against rg -P: every difference is one of section 5b's, checked against the C library's JIT and interpreter (tools/pcre2_oracle's `I` requests). Speed is the interpreter's, behind rg's JIT (524 MiB, Windows, best of 3, counts equal): `-P -c 'Sherlock Holmes'` 2,112 ms vs rg 1,077, `(?<=Sherlock )Holmes` 1,780 vs 1,275, `zq_never_here_7` 1,543 vs 1,037, `\w+ing\b` 32,412 vs 2,015, `(\w)\1` 39,218 vs 3,811 (P13) | efa40ec, 2dc30ce, 597704b |
| P2 | regex-automata's three reverse strategies, ported from 0.4.18 with regex 1.13.1's soundness proofs (rust-lang/regex#1354; ripgrep 14.1.1's versions report wrong matches: section 6). They find the literal with the forward prefilter and run only the DFA backwards, so P2 needed no reverse memmem from NVOL (the previous list said it did). ReverseAnchored (`\z`): `-U -c '[a-z]+\n\z'` 1412 -> 19 ms (rg 50), `-c '[a-z]+\z'` 1607 -> 713 (rg 948). ReverseSuffix: `-U -c '\s+Holmes'` 2105 -> 769 (rg 869, rg 16.0.0 811). ReverseInner: `-U -c '[a-z]+_parse_[a-z]+'` 1300 -> 307 (rg 337, rg 16.0.0 306). Also the fast line path under `-U` for a regex that cannot match a newline: `-U -c '[0-9]ms'` 392 -> 71 ms on Linux (rg 72) | fac79a4, dae29e5, f7250c8, 935bca6, 349c3c5 |
| P4 | `--dfa-size-limit`, parsed and ignored before: the lazy DFAs' cache in bytes (1000 MiB by default, as grep-regex), no lazy DFA below the minimum capacity, and regex-automata's give-up rule (3 clears, under 10 bytes searched per state). Default searches do not change (no cache was ever cleared on the 524 MiB file); `-U -c '\w+\s+Holmes\s+\w+'` at 64K 370 ms vs rg 491 | 2fc031c |
| P5a | capture groups resolved over the match's span only, as Core::search_slots: `-r X -o '(\w)(\w+)ing'` 245,378 -> 23,306 ms (rg 912; the rest is P10) | 38c9499 |
| P10 | Unicode classes compiled as regex-automata compresses them (Utf8Compiler forward, the suffix map in reverse): Unicode `\w` 3,261 -> 312 NFA states (upstream 283); `-r X -o '(\w)(\w+)ing'` on 524 MiB 19,706 -> 689 ms (rg 646), `-r '<$1>' 'Sherlock (\w+)'` 37,161 -> 2,076 (rg 2,253), `-c '\w{30}'` on 4 MiB 475 -> 51 (rg 118) | 293cdcc |
| P1 (part) | fixed strings through the meta strategy (`-F -c -f` 500 words over 300 s -> 2,252 ms, rg 1,485), and leftmost-first Aho-Corasick (5000 words 15,355 -> 2,422 ms, rg 1,848; `tests/aho_fuzz.py`) | 7400fc9, ce6613b |
| P1 | aho-corasick's contiguous NFA past 500 patterns (one u32 array, byte classes, sparse classes four to a u32): `-F -c -f` 5000 words on 524 MiB 2,716 -> 1,874 ms (rg 2,065; alternating builds, Windows) | 974f66f |
| P0 | closed without a change (2026-11-25): grepper already scans a mapped file as fast as rg or faster (524 MiB, Windows: `-F zq_never_here_7` 304 ms vs rg 333, `-c -F the` 521 vs 553, `[A-Z][a-z]+Error` 324 vs 347). Tried and rejected: PrefetchVirtualMemory over the whole view, +12 % on all three (342, 556, 362; warm cache, best of 5, builds alternating); posix_madvise SEQUENTIAL and WILLNEED on Linux, no change (43/42, 232/227, 53/54 ms) | none |
| P5 | the one-pass DFA for anchored capture searches, run first over the span the lazy DFAs found (`-r '$2 $1' '(\w+) (Holmes)'` on 524 MiB 2,924 -> 1,970 ms, rg 2,136) | 8b5abd4 |
| P12 | closed without a change (2026-11-25): rg 14.1.1 builds a full dense DFA for regexes of up to 1000 NFA states (`dfa_size_limit` 1 MiB) and prefers it to the lazy DFA; grepper's lazy DFA is level with it on every such pattern measured (524 MiB, Windows, best of 3: `-c '[a-z]{3}[0-9]'` 1342 vs rg 1404, `-c '(?-u)[0-9]+'` 910 vs 1015, `-c '(?-u)[a-z]+@[a-z]+\.[a-z]+'` 345 vs 479; `-c '(?-u)\w+\s+\w+'` and `-o '(?-u)\w+ing'` moved between 0.53x and 1.17x of rg across three reruns, host noise; over the Research-LLOG tree 0.46-0.62x of rg). A full DFA would only remove the lazy DFA's warm-up, which no row shows | none |
| P11 | the PikeVM laid out as regex-automata's (a slot table per NFA state, sparse scans that stop past the byte, 20-byte compact states), store forwarding stalls removed from its closure (Odin finding 9), and earliest searches stopped at the first match: `--dfa-size-limit 1K -c '\w{30}'` on 4 MiB, Linux 919 -> 354 ms (rg 303); 50 MB, Windows 9,126 -> ~4,250 (rg ~3,850); `-c '\w+ing'` 271 -> 191 (rg 190). New checks: `test_pike_slots` (PikeVM against the backtracker, slot for slot) and `regex_fuzz.py --no-lazy-dfa` | 875abfc, 181935e, 430eced, f2c0c44 |
| P8 | two reverse suffix proofs past regex 1.13.1's: the first consuming child of the prefix takes exactly one byte and nothing after it can consume the literal's first byte (an earlier match would have the first candidate inside its prefix part, past its first byte), and trailing looks dropped before stripping. `-U -c '[A-Z][a-z]+Error'` on 524 MiB 1,394 -> 376 ms (rg 14.1.1 407 through its unsound strategy, rg 16.0.0 1,458); `[A-Z][a-z]+Error` 1,425 -> 384. `tests/reverse_proof_fuzz.py` searches for counterexamples against rg 16.0.0 (rg 14.1.1 fails it 35-37 times in 400; a proof accepting everything 1-4 times; these proofs pass 26 seeds, 10,400 patterns) | a5d3593, 76b712e |
| F1 | `--max-columns-preview`: the first N extended grapheme clusters of a long line, then `[... omitted end of long line]` or `[... N more matches]`. bstr 1.10.0 searches a DFA generated from its UAX #29 regex (`scripts/regex/grapheme.sh`); grepper compiles the same regex on its own engine and regex-syntax 0.8.4's tables, with bstr's ASCII fast path and its lossy decode (the maximal invalid prefix is one U+FFFD). `tests/grapheme_fuzz.py` (Hangul, flags, ZWJ emoji, Prepend, SpacingMark, CR LF, invalid UTF-8) against rg 14.1.1, and rg 16.0.0 with `-r` (U3100 changes how long a replaced line is) | 30df863 |
| F2 | encodings, as grep-searcher reads through encoding_rs_io 0.1.7 and encoding_rs 0.8.34: every haystack through the reader (BOM sniffing, UTF-8 BOM stripped, Rust's StdinLock buffer in front of stdin: 12 KiB on Windows, 8 elsewhere), `-E` with all 228 WHATWG labels, and all 39 decoders (UTF-8, UTF-16LE/BE, 28 single-byte, x-user-defined, gb18030/GBK, Big5, EUC-JP, ISO-2022-JP, Shift_JIS, EUC-KR), ported with their space checks so the reads are rg's. Level with or ahead of rg: 100 MB of UTF-16 210 ms (rg 212), 19 MB of Shift_JIS 183 (rg 209), gb18030 245 (rg 244). `tests/encoding_fuzz.py`, `tests/encoding_labels.py` | 0ad3a36, 2b3b239, fff7050 |
| F3 | `-z`: grep-cli 0.1.10's decompression rules and command reader, with ripgrep 16.0.0's #3222 (`--` before the path) and #3342 (magic numbers); #3382 shown fixed with a truncated archive. Windows spawn written in std's way, since Odin's `os.pipe` makes both ends inheritable (finding 10): 64 KiB pipes, only the child's ends inheritable, under a lock. Level with rg: 60 MB gzip archive 166 ms (rg 164, 16.0.0 170; gzip alone 82); start-up 47 ms (rg 51) once PATH is checked with `GetFileAttributesW` and each program looked up once. `tests/zip_compare.py`: 54/54 Windows, 56/56 Linux | 1864acb |
| F4 | `--pre --pre-glob`: the program resolved by grep-cli once the matcher is built, run with the path as argument and the file as stdin; std's spawn on each system: on Windows `resolve_exe`, batch files through cmd.exe with `make_bat_command_line` (`%` passed as `%%cd:~,%`), FormatMessageW errors; on Linux `posix_spawnp`, so an exec's errno is std's. Errors show Command's Debug as each official build does (the single quote escaped on Windows only). Also fixed: error lines with a path that is not UTF-8 are now lossy, as rg's (f77489f). `--pre cat` over 60 MB: 94 ms (rg 126). `tests/pre_compare.py`: 76/76 Windows, 89/89 Linux | e03eee2 |
| F5 | `--regex-size-limit`, 100 MiB by default, as regex-automata 0.4.7's Thompson builder counts it (states x 32 bytes, Sparse transitions x 8, Union alternatives x 4) over the forward and reverse NFAs Core::new builds: a replay of its compiler (literal trie, UTF-8 compiler and both caches), settled by a per-class upper bound unless near the limit, so start-up stays level (`\w{200}` 146 ms, rg 146). Thresholds equal rg's to the byte (`tests/size_limit.py`, Windows and Linux). `--engine default` and `auto` accepted; `auto`'s PCRE2 fallback and `pcre2` wait for F6 | c39b28d, f90e372 |
| survey | 25 patterns against rg on the 524 MiB file (2026-11-25): grepper ahead or level on 21. The 20x gap found (`-c 'Holmes.{0,40}Watson'` 12,428 ms vs rg 779) was the lazy DFA's table growing a row at a time with Odin's `resize`, quadratic on Windows: doubled, 718 ms (9196575; Odin finding 8) | 9196575 |
| P9 | `tests/stress_walk.py`, the watch for P9's hang | 953f3fb |
| P3 | accelerated lazy DFA states: `^\s*$` 1686 -> 770 ms on the 523 MiB file (rg ~820) | earlier |
| P4 (part) | the lazy DFA in multi line mode: `-U -c 'fn\s+\w+\s*\('` 110670 -> 452 ms (rg 501) | earlier |
| P5 (part) | the bounded backtracker, and positions from the lazy DFAs as Core::search finds them: `-o -i '[a-z]+ing\b'` 2444 -> 474 ms (rg 552) | earlier |
| P0 (part) | memory maps where rg maps, 64 KiB reads otherwise: `-l` on one 523 MiB file 240 -> 18 ms (rg 44) | earlier |
| P6/P7 | the walk on Linux: readdir without a stat per entry, a parallel walk with every entry on a shared stack (files too, as WalkParallel), files searched on the thread that finds them, stdout streamed on one thread, no readlink per open, no clock read per file without `--stats`, the stack signalled only when a thread waits. 15 alternating runs: grepper's minimum below rg's on every tree row tried (`/usr/share -j1 -F zq_never_here_7` 202 ms vs rg 276; 4 threads 87 vs 104). Two bugs found on the way and fixed: `.gitignore` rules lost at `-j4` (a freed path), and given files not searched at `-j>1` (abca4f8) | d46589c, 75c4fd7, 6cbd6ff, abca4f8, 051ac86, 5243715, 12ebf93, a66f938 |
| T2 | the whole suite and the benchmark on Linux (WSL Arch, rg 14.1.1 built with PCRE2) | runs with each commit since d46589c |
