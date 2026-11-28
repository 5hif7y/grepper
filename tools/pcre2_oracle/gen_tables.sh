#!/bin/sh
# Writes PCRE2's data tables as Odin (gen_tables.c) to stdout.
# Usage: gen_tables.sh <pcre2 upstream dir> > src/pcre2/tables.odin
set -e
up="$1"
here=$(dirname "$0")
tmp=$(mktemp)
cc -w -DPCRE2_CODE_UNIT_WIDTH=8 -DHAVE_STDLIB_H=1 -DHAVE_MEMMOVE=1 -DHAVE_CONFIG_H=1 \
  -DPCRE2_STATIC=1 -DSTDC_HEADERS=1 -DSUPPORT_PCRE2_8=1 -DSUPPORT_UNICODE=1 -DSUPPORT_JIT=1 \
  -I"$up/src" -I"$up/include" "$here/gen_tables.c" -o "$tmp"
"$tmp"
rm -f "$tmp"
