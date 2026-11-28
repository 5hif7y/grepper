#!/bin/sh
# Builds the PCRE2 oracle (oracle.c) against the PCRE2 10.43 sources that pcre2-sys 0.2.9
# bundles, with pcre2-sys's defines. Usage: build.sh <pcre2 upstream dir> <output binary>
set -e
up="$1"
out="$2"
here=$(dirname "$0")
srcs=""
for f in "$up"/src/*.c; do
  case "$f" in
    *pcre2_jit_match.c|*pcre2_jit_misc.c|*pcre2_ucptables.c) ;;
    *) srcs="$srcs $f" ;;
  esac
done
cc -O1 -w -DPCRE2_CODE_UNIT_WIDTH=8 -DHAVE_STDLIB_H=1 -DHAVE_MEMMOVE=1 -DHAVE_CONFIG_H=1 \
  -DPCRE2_STATIC=1 -DSTDC_HEADERS=1 -DSUPPORT_PCRE2_8=1 -DSUPPORT_UNICODE=1 -DSUPPORT_JIT=1 \
  -I"$up/src" -I"$up/include" $srcs "$here/oracle.c" -o "$out"
