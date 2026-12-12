#!/bin/sh
# Small helpers for the board: mkhash (salted MD5-crypt for /etc/httpd.conf).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
WORK=${WORK:-/tmp/gfz/work}
BIN=$WORK/bin
export PATH="$BIN:$PATH"
mkdir -p "$HERE/../device/opt/gramofon/bin"
mips-cc -Os -static -Wall -o "$WORK/mkhash" "$HERE/../player/mkhash.c"
/opt/homebrew/opt/llvm/bin/llvm-strip -o "$HERE/../device/opt/gramofon/bin/mkhash" "$WORK/mkhash"
ls -l "$HERE/../device/opt/gramofon/bin/mkhash"
