# Debts: the audit of 2026-11-29

After F1-F11 (every rg 14.1.1 feature and the flags rg added after it), grepper was audited for
what `docs/PARITY.md` does not already list: behaviour that differs from rg where no test looks,
memory that grows with the input, structure that makes the next change harder, and test
infrastructure that only works on this machine. Work on these resumes after NVOL phase C.

**Status, 2026-11-29:** G1 and M1 are fixed (`5b734d6`, `d719ca5`); every other item below is
open. grepper is paused here for NVOL phase C and resumes at M2, in the order at the end.

How it was done: three read-only reviews (resources and errors, structure, tests), `odin check
-vet`, the Odin unit tests, and runs against rg 14.1.1 on Windows. Each item says how it is known:

- **verified**: reproduced in the audit, with the numbers given;
- **measured**: measured by the review on a build of `d526857`, not repeated;
- **read**: from reading the code, not run.

Items already in PARITY's Pending list (P6, P9, P12b, P13, F12, W1-W5, T1-T6, N1-N5) are not
repeated here; where an item refines one, it says so.

## 1. Behaviour that differs from rg (bugs)

| # | What | Where | Known |
|---|---|---|---|
| G1 | ~~A closed stdout does not stop the search~~ **Fixed:** stdout is written by WriteFile/write(2) with the error kept (`stdout_windows.odin`, `stdout_other.odin`), and handled as rg's main.rs does: a broken pipe (ERROR_NO_DATA or ERROR_BROKEN_PIPE, EPIPE with SIGPIPE ignored as Rust's runtime does, the default given back to children) stops the walk quietly; any other error is the haystack's message (search), or ends the run with exit 2 (`--files`, `--type-list`, help, `--generate`); the stats' errors are ignored. `grepper -uuu -j1 -F e . \| head -1` over Research-LLOG: 0.02 s (rg 0.06 s), was 23.4 s. `tests/pipe_compare.py` (15/15 on Windows and Linux, a closed pipe in every mode and `/dev/full`), red check `tests/red/g1_broken_pipe.py` (9 of 15 fail with the error dropped). Found on the way: PARITY B7 | `walk.odin` (`write_stdout`), `sink.odin` (`out_flush`, `sink_continue`) | fixed |
| G2 | A root that cannot be listed reports the wrong error: `--files "C:/System Volume Information"` gives `The system cannot find the file specified. (os error 2)`, where rg gives `Access is denied. (os error 5)`. `list_dir` returns only a bool, and the caller assumes Not_Exist. A `FindNextFileW` or `readdir` error mid-listing silently truncates the directory | `walk.odin:312-315`, `dir_windows.odin:42-44,59`, `dir_other.odin:29,33-34` | verified |
| G3 | The path in a walk error: in a search without paths, rg names an unreadable child directory `./locked`, grepper names it `locked` | `walk.odin` (the message for a child of the implicit `./` root) | verified |
| G4 | `--line-buffered` and `--block-buffered` are parsed and then ignored: `Hi_Args.buffer` is never read, and output is buffered by thread count alone. PARITY's row for buffering ("each file's output whole") does not match `sink.odin` either With one thread each file's output is written whole once searched, where rg's block buffer spans files: on `/dev/full`, `-j1 -c` names every file in a write error, rg the one being searched when its 8 KiB fill (`tests/pipe_compare.py` compares the messages without paths) | `hiargs.odin:359`, `sink.odin:121-128`, `PARITY.md:43` | verified (no reader of the field) |
| G5 | An unreadable `.gitignore` (permission denied) is skipped without a word, where rg reports every error but NotFound; an unreadable `--ignore-file` is reported as os error 2 whatever the cause | `gitignore.odin:136-137`, `ignore_dir.odin:81-82`, `walk.odin:581-582` | read |
| G6 | A glob error in an ignore file lacks rg's `line N:`: `./sub\.gitignore: error parsing glob 'a{'` against rg's `./sub\.gitignore: line 1: error parsing glob ...` (the line number is counted, never printed) | `gitignore.odin:124,157` | measured |
| G7 | Windows: stdout's terminal check is Odin's `os.is_tty` (GetFileType is a character device), while stdin's follows Rust's IsTerminal (GetConsoleMode, plus msys and cygwin ptys). So `> NUL` counts as a terminal and mintty does not, and colour, heading and line-number defaults follow. Belongs with T3 (a console harness) | `hiargs.odin:119`, `args_windows.odin:56` | read |
| G8 | `-L` loop detection resolves a relative link target against the working directory, not the link's directory, and only the last component: on Linux a `loop -> ..` is walked until ELOOP. Refines T1 | `walk.odin:445-455` | read |
| G9 | A deleted working directory (Linux) is not an error: `--glob`, `--pre-glob` and `--ignore-file` are rooted at "" and match silently, where rg fails at startup | `hiargs.odin:271,290`, `walk.odin:577` | read |
| G10 | `PATH` for `-z` and `--pre` is read with `os.lookup_env`, so on Windows an empty `PATH` is "not found", unlike Rust's var_os (`env_lookup` exists for that and has one caller) | `decompress.odin:236`, `hiargs.odin:435` | read |
| G11 | Unix: OS errors other than Not_Exist fall back to Odin's text, not Rust's `message (os error N)`; the right formatters (`errno_message`, `win_error_message`) live in the decompress files | `search_worker.odin:357`, `decompress_other.odin:42`, `decompress_windows.odin:98` | read |
| G12 | Write errors on stderr are ignored; rg's messages exit 0 on a broken pipe and 2 on any other error (eprintln_locked). Left from G1 | `walk.odin` (`err_message`), `main.odin` (`eprint_error`), `logger.odin` | read |

## 2. Memory that grows with the input

grepper frees its temporary allocator once per file consumed (`walk.odin:128`). Anything allocated
per comparison, per match or per entry outside that rhythm accumulates.

| # | What | Where | Known |
|---|---|---|---|
| M1 | ~~`--sortr path` allocates two component arrays per comparison~~ **Fixed:** `path_less` reads the components in place (`Component_Iter`). Research-LLOG, 41,224 files: 838 MB peak before, 14.2 MB after, rg 21.4 MB, the same listing byte for byte; Linux /usr, 73,988 files: 25.1 MB, rg 24.1 MB. `src/walk_test.odin` checks it against the arrays on 200,000 random paths; red check `tests/red/m1_path_less.py` (two seeds, both fail). `--sort modified` was measured too and is no debt: 17.2 MB, rg 22.5 MB | `walk.odin` (`path_less`) | fixed |
| M2 | `-c --stats` (one dynamic array per matched line) and `--json` (one range slice per match line) keep everything until the file ends: 8M matching lines (24 MB, `--no-mmap`) peak at 984 MB and 129 MB, against 6 MB for `-c` | `printer_summary.odin:63-65`, `printer_json.odin:97` | measured |
| M3 | Parent-ignore matching joins a heap path per walked entry, never freed: `-j1 --files` over Research-LLOG peaks at 16.8 MB, 12.9 MB with `--no-ignore-parent` (about 230 B per entry). Using the temp allocator, which `walk_dir` already frees per entry, fixes it | `ignore_dir.odin:346` | verified |
| M4 | Unix: `--max-bytes` with a memory map shortens the mapping's slice before the deferred unmap, so only the first n bytes are unmapped (with n = 0 munmap fails and the whole mapping stays) | `search_worker.odin:228-232`, `mmap_other.odin:85-87` | read |
| M5 | Channel mode (`-L` or `--one-file-system` with `-j>1`) never frees the path sent per file; `-L`'s `canonical()` leaks per directory and per link | `walk.odin:155-164,415-417,427-429,445-455` | measured (54 MB `-j4 -L` against 30 MB `-j1 -L`, not separated from the workers' own cost) |
| M6 | Per-directory strings beyond the ignore nodes that are kept on purpose (`walk.odin:268`): the `.git` joins, `resolve_git_commondir`'s path, `info/exclude`'s path, and under `--debug` a clone per ignore line | `ignore_dir.odin:80,117,122,125,144`, `gitignore.odin:164` | read |

No handle leaks were found on error paths (files, maps, pipes, find handles, child processes),
and no unsynchronised shared state in the parallel walk and search. One small gap: Unix
`path_equals` opens without `O_CLOEXEC` (`samefile_other.odin:28`), so a `-z` or `--pre` child
spawned at that instant can inherit the descriptor.

## 3. Structure

| # | What | Where | Suggested change |
|---|---|---|---|
| S1 | UTF-8 validation is written four times (Table 3-7's byte ranges), and the lossy U+FFFD writer twice | `grapheme.odin:89`, `encoding.odin:576`, `printer_json.odin:280`, `hiargs.odin:551`; `walk.odin:52`, `decompress.odin:210-220` | one `utf8.odin`: the sequence class, `utf8_valid_up_to`, `write_lossy` |
| S2 | Path joining is written four times, and walk's copy has drifted: it treats a trailing `\` as a separator on every OS, where Path::join does so on Windows only | `walk.odin:167`, `ignore_dir.odin:94`, `decompress.odin:275`, `dir_other.odin:58` | keep `ignore_dir`'s, use it everywhere (vet also flags the `decompress.odin` copy as shadowing) |
| S3 | Rust's Debug escaping has two sources: the generated table (`logger.odin`) and a hand-written printable test in `command_debug`, which differ on ASCII controls (`\u{1}` against `\x01`) | `logger.odin:63`, `decompress.odin:314,357-380` | build `command_debug` on `write_escape_debug`; check against rg on Linux first |
| S4 | The matcher's view of a line (the look-ahead cap, the trimmed terminator) is computed three times, and #3503's retry over all bytes exists only in the multiline copy (to check whether `-r` needs it); the empty-match iteration is written twice | `multiline.odin:78-89`, `replace.odin:31-58`, `printer_standard.odin:88,678` | one `matcher_view` and one `find_iter_at`, in `multiline.odin` |
| S5 | `hi_from_low` is 302 lines and copies about 48 fields by hand; the line split is written three times; `Low_Args.positional` duplicates the positional entries of `inputs` | `hiargs.odin:106-405,173-183,500-511`, `main.odin:35-40`, `flags.odin:758-759` | split into patterns, paths, filters, threads and output defaults; a shared sub-struct for pass-through flags; derive `positional` from `inputs` |
| S6 | grep-regex's matcher builder lives in `main.odin`, and two settings travel through globals (`nfa_size_limit`, `dfa_cache_capacity`) | `main.odin:204-288`, `matcher.odin:220`, `regex_dfa.odin:154`, `hiargs.odin:345` | move to `grep_regex.odin`; pass the limits as matcher configuration |
| S7 | `walk.odin` holds the messages (three `grepper: ` writers), the walker, sorting and `--stats` output, with globals used as out-parameters (`loop_ancestor`, `root_device`) | `walk.odin:37,52,291,301,443,468,680`, `main.odin:17` | `messages.odin` for the writers; `print_stats` beside the printers; `is_loop` returns the ancestor |
| S8 | OS error formatting and environment reads are scattered (G10, G11) | `decompress_*.odin`, `search_worker.odin:357` | `io_error_windows.odin` and `io_error_other.odin`; every environment read through `env_lookup` |
| S9 | `unsupported()` can only reject `.Replacement`, which `-E` already refuses as an unknown encoding (checked: `iso-2022-kr`, `replacement`, `hz-gb-2312` give rg's error in both); its message "-E with a CJK encoding" is stale, since the CJK decoders are ported. `Low_Args.encoding_label` is written and never read | `hiargs.odin:100-109`, `encoding.odin:315-318`, `flags.odin:93,356` | archive (per the project's rule) |
| S10 | Code with no callers: `trim_end_unicode`, `component_end`, `lb_window`, eight `hir_literal` helpers, `where_` in hiargs; several PCRE2 macro ports kept for completeness | `gitignore.odin:46,246`, `searcher.odin:57`, `hir_literal.odin:30,56-60,120,328`, `hiargs.odin:153` | archive, or keep the PCRE2 ones with a note |

## 4. Tests and their infrastructure

| # | What | Where |
|---|---|---|
| I1 | The Rust literal oracle depends on a crate path in this session's scratchpad, so `tests/literal_oracle.py` fails on any other machine or once the scratchpad is cleaned | `tools/literal_oracle/Cargo.toml:11` (use `regex-syntax = "=0.8.4"`, or vendor it under `tools/`) |
| I2 | The PCRE2 oracle assumes a WSL distro named `archlinux`, `/root/pcre2-oracle` and `/tmp` paths, even when run on Linux; `pcre2_rg.py` switches on the OS, `pcre2_compare.py` does not. Where the PCRE2 10.43 sources come from is undocumented | `tests/pcre2_compare.py:512-529`, `tools/pcre2_oracle/gen_consts.py:105-106`, `tools/pcre2_oracle/build.sh:2-3` |
| I3 | Two names for rg 16's path: `GREPPER_RG16` (gen_docs, doc_compare) and `RG16` (rg16_compare, grapheme_fuzz, reverse_proof_fuzz, zip_compare) | those scripts |
| I4 | Tests that pass when a prerequisite is missing: grapheme_fuzz skips its `-r` runs silently without rg 16; zip_compare exits 0 even when every case was skipped; `test_literal_oracle` passes when its variables are unset. No script but gen_docs checks rg's version, so another rg on PATH becomes the reference silently | `tests/grapheme_fuzz.py:101-104`, `tests/zip_compare.py:209-233`, `src/hir_literal_test.odin:119` |
| I5 | `compare.py` and `log_compare.py` keep the user's git environment (`GIT_CONFIG_GLOBAL`, `GIT_CONFIG_SYSTEM`, `XDG_CONFIG_HOME`, `HOME`): a global excludes file can make cases pass vacuously, and grepper reads `GIT_CONFIG_GLOBAL` (F11) where rg 14.1.1 does not. `rg16_compare.py` already isolates them | `tests/compare.py:928`, `tests/log_compare.py:127` |
| I6 | The seeded-bug (red) checks of F1-F11 live in the scratchpad, not the repository, so none can be rerun. Since G1 new ones go to `tests/red/` (`g1_broken_pipe.py`, `m1_path_less.py`); the older ones are still to be rewritten there | (scratchpad `red_*.py`) |
| I7 | Flags no test touches: `--line-buffered`, `--block-buffered` (G4), `--ignore-file-case-insensitive`, `--no-ignore-global`, `--no-ignore-messages`, `--pcre2-version`, `--no-pcre2-unicode`; `-L` only in log_compare on Unix; non-UTF-8 arguments (Unix bytes, lone surrogates on Windows) | `tests/` |
| I8 | Fixtures are generated by `compare.py` and never cleaned at the top level, so a renamed fixture would survive; `log_compare.py` needs `compare.py` to have run first | `tests/compare.py:887-926`, `tests/log_compare.py:140-141` |
| I9 | Refines T6: the runner must cover the pass/fail suites (compare, log_compare, doc_compare, rg16_compare, zip_compare, pre_compare, stdout_skip, size_limit, regex_errors, regex_regression, line_paths, encoding_labels), the seeded fuzzers (regex_fuzz with and without `--no-lazy-dfa`, multiline, aho, encoding, grapheme, reverse_proof, pcre2_rg), the oracles (literal_oracle, pcre2_compare) and `odin test src` (5 unit tests, passing); bench.py and stress_walk.py stay manual. 17 scripts each redeclare `--rg`, `--grepper` and `run()`, and normalise stderr three ways: a `tests/common.py` | `tests/` |
| I10 | README is out of date: "216 cases" (429 plus 44 bug cases, also at `-j4`), "grepper still walks on one thread"; its build section omits rg 14.1.1 and 16.0.0, Python 3.11, cargo, the PCRE2 oracle, the Odin version and the unit tests. `compare.py`'s docstring names a second corpus no case uses | `README.md:35,56,92-100`, `tests/compare.py:5-6` |
| I11 | The NVOL submodule URL is SSH only, so a clone without a GitHub key cannot fetch it (the project prefers SSH; an HTTPS note or `url.insteadOf` would cover others) | `.gitmodules:3`, `README.md:95` |

## 5. Small things

- `odin check src -vet`: 1 unused variable (`regex_nfa_size.odin:183`), 8 shadowed names
  (`meta_prefix.odin:187`, `hiargs.odin:309`, `walk.odin:351`, `gitignore.odin:405`,
  `printer_standard.odin:489`, `regex_parse.odin:934,936`) and the `path_join` of S2;
  `-vet-cast` adds 326 redundant casts. None changes behaviour.
- Stale comment: `prefilter.odin:9-10` says Aho-Corasick is not ported; line 65 builds it.
- Constants without a source: `AGES` (`regex_translate.odin:468`, could be generated with
  `UT_AGE`), `AC_MAX_SPARSE` and `AC_DFA_MAX_PATTERNS` (`aho_corasick.odin:68,74`), the
  `LIMIT_*` of `inner_literals.odin:20-26`, the thread cap of 12 (`hiargs.odin:313`);
  `decompress_other.odin:36-37` has a no-op `when` and macOS's `O_CLOEXEC` for every non-Linux OS.
- `pcre2/consts*.odin` headers do not record `gen_consts.py`'s arguments.
- Every other generated file names its generator and how to rerun it (unicode tables, encoding
  data, doc texts, default types, PCRE2 tables, the debug escape table).

## Order when grepper resumes

1. ~~G1~~ and ~~M1~~ (fixed), M2 (memory that a large tree or file makes visible), M3.
2. G2, G3, G5, G6, G11 with S8 (one error formatter), each with its case in `compare.py`.
3. I1, I3, I4, I5 and I9/T6 (the runner, the red checks of I6 kept in `tests/red/`), so every
   later fix runs on a clean, reproducible suite.
4. G4, G7 with T3; G8 with T1 on Linux; G9, G10, G12, M4-M6.
5. S1-S10 and section 5, one change per commit, each against the full suite.
