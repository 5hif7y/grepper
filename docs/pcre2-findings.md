# PCRE2 behaviours found while porting it

What the differential tests between grepper's port (`src/pcre2`) and the C library found in
PCRE2 itself. Like `odin-findings.md`, nothing here has been reported: each item is to be
checked against PCRE2's current release, its documentation and its issues before anything is
sent, and that waits until grepper and NVOL are finished.

PCRE2: 10.43 (the release ripgrep 14.1.1 bundles through pcre2-sys 0.2.9) and 10.46 (rg 16's,
pcre2-sys 0.2.10), both built with pcre2-sys's defines by `tools/pcre2_oracle/build.sh`. The
JIT runs as the pcre2 crate runs it: `pcre2_jit_compile(PCRE2_JIT_COMPLETE)`, a 10 MiB JIT
stack, then `pcre2_match`.

## 1. The interpreter's OP_VREVERSE reads invalid UTF-8 before a fragment (a crash)

With `PCRE2_MATCH_INVALID_UTF`, `pcre2_match` matches each valid fragment of the subject and
sets `mb->check_subject` to the fragment's start. `OP_REVERSE` (fixed-length lookbehind) stops
there: `if (Feptr <= mb->check_subject) RRETURN(MATCH_NOMATCH)`. `OP_VREVERSE`, new in 10.43
for variable-length lookbehinds, tests only `Feptr == mb->start_subject`. It steps back over
the invalid code units, and the lookbehind body then decodes them (`0xff` as a six-byte
character), passes a code point above U+10FFFF to `GET_UCD`, and reads past the Unicode
tables. The oracle gets SIGSEGV on, among others:

- `(?<=\w{1,3})b` on `\xff\xff\xffb` (UTF, UCP, MATCH_INVALID_UTF);
- `(?<=\S{0,3})x` on `\xffx`.

10.46 has the same code. The JIT does not crash (both cases: no match). grepper's port treats
the fragment's start as the subject's start (the length is capped there, and the lookbehind
fails only below its minimum), which is what the interpreter does wherever it does not cross
the barrier (finding 5), and gives `GET_UCD` the 32-bit library's dummy record above U+10FFFF
so no other path can read past the tables (`docs/PARITY.md`, P-PCRE2-1).

## 2. The JIT puts `\z` in the wrong place inside a variable-length lookbehind

`(?<=b?\z)` on `xb`: the interpreter matches at 2 (the only place where `\z` holds), the JIT
at 0. `(?<=ab?\z)` on `xab`: interpreter 3, JIT 2. `(?<=\d{1,2}\z)` on `x12`: 3 and 2. A fixed
length (`(?<=ab?)\z`, `(?<=a|bc)\z`) is right in both. Same in 10.46. ripgrep runs the JIT, so
`rg -P` gives the JIT's answer; grepper gives the interpreter's (P-PCRE2-2).

## 3. JIT and interpreter differ on subjects with invalid UTF-8, and at offsets inside a character

The interpreter matches each valid fragment as if it were the whole subject (with NOTBOL and
NOTEOL): `\Z` on `a\xffb` matches at 1 (the end of the first fragment), the JIT at 3. A start
offset inside a character is moved to the next character by the interpreter; the JIT matches
there (`\v??` on `Ä` from offset 1: interpreter 2, JIT 1). ripgrep moves one byte past an empty
match, so this can reach `rg -P`'s output on non-ASCII text (P-PCRE2-3).

## 4. A recursion loop is a different error

`(?0)`: the interpreter stops with "nested recursion at the same subject position" (-52), the
JIT with "JIT stack limit reached" (-46) once its stack is used up (P-PCRE2-4).

## 5. At a fragment's start, the JIT fails every variable-length lookbehind

With `PCRE2_MATCH_INVALID_UTF`, on `b\xffc` at offset 2 (the start of the fragment `c`):
`(?<=a{0,1})c` is matched by the interpreter (2-3: the lookbehind is capped at zero characters
and holds) and not by the JIT; `(?<!a{0,1})` is not matched by the interpreter and is matched
by the JIT (at 2). The JIT fails a variable-length lookbehind at a fragment's start even where
its minimum length is zero; the interpreter caps the length there, as at the subject's start.
On `bc` (valid) both agree. The seed-12 corpus has it on `(?<![^\x{100}]??){2,3}` (interpreter
no match, JIT 10). rg -P gives the JIT's answer (P-PCRE2-5).
