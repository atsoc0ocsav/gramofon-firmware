#!/bin/sh
# Static key-only dropbear for the Gramofon (built 2026-12-11 from dropbear-2026.95,
# signature checked against dropbear-key-2015.asc, key F7347EF2EE2E07A267628CA944931494F29C6773).
set -eu
cd "${1:?path to an unpacked dropbear-2026.95 tree}"
cp "$(dirname "$0")/dropbear-localoptions.h" localoptions.h
export CC="zig cc -target mips-linux-musleabi -mcpu=mips32r2" AR="zig ar" RANLIB="zig ranlib"
./configure --host=mips-linux-musl --disable-zlib --enable-static --disable-lastlog --disable-utmp \
  --disable-utmpx --disable-wtmp --disable-wtmpx --disable-pututline --disable-pututxline --disable-syslog
make -j8 PROGRAMS="dropbear dropbearkey scp" MULTI=1 STATIC=1
/opt/homebrew/opt/llvm/bin/llvm-strip -o dropbearmulti.stripped dropbearmulti
