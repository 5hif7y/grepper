/* Copyright (c) 2026 Matías Alemán (5hif7y). SPDX-License-Identifier: MIT

   A test oracle for grepper's PCRE2 port: the C PCRE2 10.43 that ripgrep 14.1.1 bundles
   (pcre2-sys 0.2.9), built with pcre2-sys's own defines (build.sh). It only runs in the
   tests; grepper links nothing (D1).

   One request per line on stdin, fields separated by spaces, strings in hex ("-" is empty):

     C <options> <extra> <pattern>
       -> E <code> <offset> <message>            the compile error
       -> K <fields...> <code>                   the compiled pattern: its header fields, then
                                                 the bytecode and name table, in hex
     M <options> <extra> <pattern> <subject> <start> <match-options> <jit>
       -> E <code> <offset> <message>            a compile error
       -> N                                      no match
       -> X <code> <message>                     a match error
       -> R <rc> <s0> <e0> <s1> <e1> ...         the ovector, -1 for unset

   Options are hex. jit is 1 to run pcre2_match after pcre2_jit_compile(COMPLETE) with a 10 MiB
   JIT stack (ripgrep's, through the pcre2 crate), 0 for the interpreter alone.

   A request that crashes the C library (10.43's interpreter can read past its tables, see
   docs/PARITY.md P-PCRE2-1) answers "S" and the oracle goes on with the next one. */

#define PCRE2_CODE_UNIT_WIDTH 8
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <setjmp.h>
#include <signal.h>
#include "config.h"
#include "pcre2_internal.h"

static char line[1 << 22];
static sigjmp_buf crash_jmp;

static void on_crash(int sig) {
  (void)sig;
  siglongjmp(crash_jmp, 1);
}

static size_t unhex(const char *s, uint8_t *out) {
  size_t n = 0;
  if (strcmp(s, "-") == 0) return 0;
  while (s[0] && s[1]) {
    unsigned v;
    sscanf(s, "%2x", &v);
    out[n++] = (uint8_t)v;
    s += 2;
  }
  return n;
}

static void puthex(const uint8_t *p, size_t n) {
  if (n == 0) { fputs("-", stdout); return; }
  for (size_t i = 0; i < n; i++) printf("%02x", p[i]);
}

static pcre2_code *compile(char **tok, int *failed) {
  uint32_t options = (uint32_t)strtoul(tok[1], NULL, 16);
  uint32_t extra = (uint32_t)strtoul(tok[2], NULL, 16);
  static uint8_t pat[1 << 21];
  size_t plen = unhex(tok[3], pat);
  pcre2_compile_context *cc = pcre2_compile_context_create(NULL);
  pcre2_set_compile_extra_options(cc, extra);
  /* pcre2 crate: crlf sets NEWLINE_ANYCRLF; the oracle takes it as option bit 0x80000000 */
  if (options & 0x80000000u) pcre2_set_newline(cc, PCRE2_NEWLINE_ANYCRLF);
  options &= ~0x80000000u;
  int err;
  PCRE2_SIZE off;
  pcre2_code *re = pcre2_compile(pat, plen, options, &err, &off, cc);
  pcre2_compile_context_free(cc);
  if (re == NULL) {
    uint8_t msg[256];
    int n = pcre2_get_error_message(err, msg, sizeof msg);
    printf("E %d %zu ", err, (size_t)off);
    puthex(msg, n < 0 ? 0 : (size_t)n);
    putchar('\n');
    *failed = 1;
  }
  return re;
}

static void show(pcre2_code *re) {
  pcre2_real_code *r = (pcre2_real_code *)re;
  printf("K %x %x %x %x %x %x %x %x %x %u %u %u %u %u %u %u %u ",
         r->compile_options, r->overall_options, r->extra_options, r->flags,
         r->limit_heap, r->limit_match, r->limit_depth, r->first_codeunit, r->last_codeunit,
         r->bsr_convention, r->newline_convention, r->max_lookbehind, r->minlength,
         r->top_bracket, r->top_backref, r->name_entry_size, r->name_count);
  puthex(r->start_bitmap, 32);
  putchar(' ');
  /* the name table, then the code, up to the end of the block */
  uint8_t *start = (uint8_t *)r + sizeof(pcre2_real_code);
  size_t names = (size_t)r->name_entry_size * r->name_count;
  puthex(start, names);
  putchar(' ');
  uint8_t *code = start + names;
  size_t clen = (size_t)r->blocksize - sizeof(pcre2_real_code) - names;
  puthex(code, clen);
  putchar('\n');
}

static void match(char **tok, pcre2_code *re) {
  static uint8_t subj[1 << 21];
  size_t slen = unhex(tok[4], subj);
  size_t start = (size_t)strtoull(tok[5], NULL, 10);
  uint32_t mopts = (uint32_t)strtoul(tok[6], NULL, 16);
  int jit = atoi(tok[7]);
  pcre2_match_data *md = pcre2_match_data_create_from_pattern(re, NULL);
  pcre2_match_context *mc = pcre2_match_context_create(NULL);
  pcre2_jit_stack *js = NULL;
  int rc;
  /* jit_if_available: when the JIT cannot compile the pattern, the crate silently matches
     with the interpreter */
  if (jit && pcre2_jit_compile(re, PCRE2_JIT_COMPLETE) == 0) {
    js = pcre2_jit_stack_create(32 * 1024, 10 * (1 << 20), NULL);
    pcre2_jit_stack_assign(mc, NULL, js);
    rc = pcre2_match(re, subj, slen, start, mopts, md, mc); /* the pcre2 crate's call: it runs the JIT */
  } else {
    rc = pcre2_match(re, subj, slen, start, mopts, md, mc);
  }
  if (rc == PCRE2_ERROR_NOMATCH) {
    printf("N\n");
  } else if (rc < 0) {
    uint8_t msg[256];
    int n = pcre2_get_error_message(rc, msg, sizeof msg);
    printf("X %d ", rc);
    puthex(msg, n < 0 ? 0 : (size_t)n);
    putchar('\n');
  } else {
    PCRE2_SIZE *ov = pcre2_get_ovector_pointer(md);
    uint32_t pairs = pcre2_get_ovector_count(md);
    printf("R %d", rc);
    for (uint32_t i = 0; i < pairs; i++) {
      if (ov[2 * i] == PCRE2_UNSET) printf(" -1 -1");
      else printf(" %zu %zu", (size_t)ov[2 * i], (size_t)ov[2 * i + 1]);
    }
    putchar('\n');
  }
  if (js) pcre2_jit_stack_free(js);
  pcre2_match_context_free(mc);
  pcre2_match_data_free(md);
}

/* the end of the valid UTF-8 character that holds p, if p is inside one (as Odin's
   utf8.decode_rune accepts it: no overlong forms, surrogates or values past U+10FFFF) */
static size_t next_char_boundary(const uint8_t *s, size_t n, size_t p) {
  if (p == 0 || p >= n || (s[p] & 0xc0) != 0x80) return p;
  size_t lead = p - 1;
  while (lead > 0 && p - lead < 4 && (s[lead] & 0xc0) == 0x80) lead--;
  uint8_t b = s[lead];
  size_t len;
  uint8_t lo = 0x80, hi = 0xbf;
  if (b >= 0xc2 && b <= 0xdf) len = 2;
  else if (b >= 0xe0 && b <= 0xef) { len = 3; if (b == 0xe0) lo = 0xa0; if (b == 0xed) hi = 0x9f; }
  else if (b >= 0xf0 && b <= 0xf4) { len = 4; if (b == 0xf0) lo = 0x90; if (b == 0xf4) hi = 0x8f; }
  else return p;
  if (lead + len > n) return p;
  if (s[lead + 1] < lo || s[lead + 1] > hi) return p;
  for (size_t i = 2; i < len; i++) if ((s[lead + i] & 0xc0) != 0x80) return p;
  return lead + len <= p ? p : lead + len;
}

/* I <options> <extra> <pattern> <subject> <mode>: every match, as the pcre2 crate's find_iter
   finds them (an empty match moves the next search one byte on, and one right after a match
   is skipped). mode 1 is ripgrep: the JIT, one byte on. mode 0 is grepper: the interpreter,
   a start inside a valid character moved to its end.
     -> L <s0> <e0> <s1> <e1> ...      the matches, then " X <code>" if a match error ended it */
static void iterate(char **tok, pcre2_code *re) {
  static uint8_t subj[1 << 21];
  size_t slen = unhex(tok[4], subj);
  int mode = atoi(tok[5]);
  int utf = (((pcre2_real_code *)re)->overall_options & PCRE2_UTF) != 0;
  pcre2_match_data *md = pcre2_match_data_create_from_pattern(re, NULL);
  pcre2_match_context *mc = pcre2_match_context_create(NULL);
  pcre2_jit_stack *js = NULL;
  if (mode == 1 && pcre2_jit_compile(re, PCRE2_JIT_COMPLETE) == 0) {
    js = pcre2_jit_stack_create(32 * 1024, 10 * (1 << 20), NULL);
    pcre2_jit_stack_assign(mc, NULL, js);
  }
  printf("L");
  size_t last_end = 0;
  long long last_match = -1;
  while (last_end <= slen) {
    size_t start = last_end;
    if (mode == 0 && utf) start = next_char_boundary(subj, slen, start);
    int rc = pcre2_match(re, subj, slen, start, 0, md, mc);
    if (rc == PCRE2_ERROR_NOMATCH) break;
    if (rc < 0) { printf(" X %d", rc); break; }
    PCRE2_SIZE *ov = pcre2_get_ovector_pointer(md);
    size_t s = ov[0], e = ov[1];
    if (s == e) {
      last_end = e + 1;
      if ((long long)e == last_match) continue;
    } else {
      last_end = e;
    }
    last_match = (long long)e;
    printf(" %zu %zu", s, e);
  }
  putchar('\n');
  if (js) pcre2_jit_stack_free(js);
  pcre2_match_context_free(mc);
  pcre2_match_data_free(md);
}

int main(void) {
  struct sigaction sa;
  memset(&sa, 0, sizeof sa);
  sa.sa_handler = on_crash;
  sa.sa_flags = SA_NODEFER;
  sigaction(SIGSEGV, &sa, NULL);
  sigaction(SIGBUS, &sa, NULL);
  while (fgets(line, sizeof line, stdin)) {
    if (sigsetjmp(crash_jmp, 1) != 0) {
      printf("S\n");
      fflush(stdout);
      continue;
    }
    char *tok[8] = {0};
    int n = 0;
    for (char *p = strtok(line, " \r\n"); p && n < 8; p = strtok(NULL, " \r\n")) tok[n++] = p;
    if (n == 0) continue;
    int failed = 0;
    if (tok[0][0] == 'C' && n == 4) {
      pcre2_code *re = compile(tok, &failed);
      if (!failed) { show(re); pcre2_code_free(re); }
    } else if (tok[0][0] == 'M' && n == 8) {
      pcre2_code *re = compile(tok, &failed);
      if (!failed) { match(tok, re); pcre2_code_free(re); }
    } else if (tok[0][0] == 'I' && n == 6) {
      pcre2_code *re = compile(tok, &failed);
      if (!failed) { iterate(tok, re); pcre2_code_free(re); }
    } else {
      printf("? bad request\n");
    }
    fflush(stdout);
  }
  return 0;
}
