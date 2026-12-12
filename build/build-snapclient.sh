#!/bin/sh
# Cross-build a static, soft-float MIPS32r2 (big-endian) snapclient for the Gramofon
# (AR9341, Linux 3.3.8) with zig's musl: Snapcast 0.31.0 client only, ALSA output,
# FLAC and PCM decoding (libFLAC is integer-only, which suits a CPU without an FPU).
# patches/snapcast-0.31.0-gramofon.patch: no OpenSSL for a client-only build (only the server's
# JWT code uses it), and an opt-out of the volume-script mixer (Boost.Process v1).
# Needs build-shairport.sh first (its sysroot holds alsa-lib), and Homebrew's boost headers.
# Sources are expected in $SRC; everything is built under $WORK.
set -eu
SRC=${SRC:-$(cd "$(dirname "$0")" && pwd)}
HERE=$(cd "$(dirname "$0")" && pwd)
WORK=${WORK:-/tmp/gfz/work}
SYSROOT=$WORK/sysroot
BIN=$WORK/bin
J=8
[ -f "$SYSROOT/usr/lib/libasound.a" ] || { echo "run build-shairport.sh first (alsa-lib)"; exit 1; }
mkdir -p "$BIN"

cat > "$BIN/mips-cc" <<'EOF'
#!/bin/sh
exec zig cc -target mips-linux-musleabi -mcpu=mips32r2 "$@"
EOF
cat > "$BIN/mips-c++" <<'EOF'
#!/bin/sh
exec zig c++ -target mips-linux-musleabi -mcpu=mips32r2 "$@"
EOF
printf '#!/bin/sh\nexec zig ar "$@"\n' > "$BIN/mips-ar"
printf '#!/bin/sh\nexec zig ranlib "$@"\n' > "$BIN/mips-ranlib"
chmod +x "$BIN"/mips-*
export PATH="$BIN:$PATH"
export PKG_CONFIG_PATH= PKG_CONFIG_LIBDIR="$SYSROOT/usr/lib/pkgconfig" PKG_CONFIG_SYSROOT_DIR="$SYSROOT"
HOST=mips-linux-musl

step() { echo "=== $(date +%H:%M:%S) $*"; }
trap 'echo "FAILED; see the logs in $WORK (flac.log, snapclient.log)"' EXIT

step libFLAC
cd "$WORK" && rm -rf flac-1.4.3 && tar xJf "$SRC/flac-1.4.3.tar.xz" && cd flac-1.4.3
CC=mips-cc AR=mips-ar RANLIB=mips-ranlib CFLAGS="-Os -ffunction-sections -fdata-sections" \
./configure --host=$HOST --prefix=/usr --enable-static --disable-shared --disable-cpplibs \
  --disable-programs --disable-examples --disable-doxygen-docs --disable-ogg \
  --disable-asm-optimizations --disable-stack-smash-protection --disable-fortify-source \
  >../flac.log 2>&1
make -j$J -C src/libFLAC >>../flac.log 2>&1 && make -C src/libFLAC install DESTDIR="$SYSROOT" >>../flac.log 2>&1
make -C include install DESTDIR="$SYSROOT" >>../flac.log 2>&1
install -m 644 src/libFLAC/flac.pc "$SYSROOT/usr/lib/pkgconfig/flac.pc"

step atomic shim
# zig lacks __atomic_is_lock_free for MIPS32 (64-bit std::atomic). zig also treats -latomic
# as part of its own runtime and ignores any libatomic.a, so the object goes on the link line.
mips-cc -Os -c "$HERE/atomic_is_lock_free.c" -o "$WORK/atomic_is_lock_free.o"

step snapclient
cd "$WORK" && rm -rf snapcast-0.31.0 && tar xzf "$SRC/snapcast-0.31.0.tar.gz" && cd snapcast-0.31.0
patch -p1 -s < "$HERE/../patches/snapcast-0.31.0-gramofon.patch"
# boost is header-only here; expose only boost/, so no other Homebrew header leaks in
mkdir -p "$WORK/boost-inc" && ln -sfn /opt/homebrew/include/boost "$WORK/boost-inc/boost"
cat > "$WORK/mips.cmake" <<EOF
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR mips)
set(CMAKE_C_COMPILER $BIN/mips-cc)
set(CMAKE_CXX_COMPILER $BIN/mips-c++)
set(CMAKE_AR $BIN/mips-ar)
set(CMAKE_RANLIB $BIN/mips-ranlib)
set(CMAKE_FIND_ROOT_PATH $SYSROOT)
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE BOTH)
EOF
cmake -S . -B build -DCMAKE_TOOLCHAIN_FILE="$WORK/mips.cmake" -DCMAKE_BUILD_TYPE=MinSizeRel \
  -DCMAKE_C_FLAGS="-ffunction-sections -fdata-sections" \
  -DCMAKE_CXX_FLAGS="-ffunction-sections -fdata-sections -DNO_VOLUME_SCRIPT -I$SYSROOT/usr/include" \
  -DCMAKE_EXE_LINKER_FLAGS="-static -Wl,--gc-sections -L$SYSROOT/usr/lib $WORK/atomic_is_lock_free.o" \
  -DBoost_INCLUDE_DIR="$WORK/boost-inc" -DBoost_NO_SYSTEM_PATHS=ON \
  -DBUILD_SERVER=OFF -DBUILD_CLIENT=ON -DBUILD_SHARED_LIBS=OFF -DBUILD_TESTS=OFF \
  -DBUILD_WITH_FLAC=ON -DBUILD_WITH_VORBIS=OFF -DBUILD_WITH_TREMOR=OFF -DBUILD_WITH_OPUS=OFF \
  -DBUILD_WITH_AVAHI=OFF -DBUILD_WITH_EXPAT=OFF -DBUILD_WITH_PULSE=OFF -DBUILD_WITH_JACK=OFF \
  >../snapclient.log 2>&1
cmake --build build -j$J >>../snapclient.log 2>&1
OUT=$(find build bin -name snapclient -type f 2>/dev/null | head -1)
/opt/homebrew/opt/llvm/bin/llvm-strip -o "$WORK/snapclient" "$OUT"
DEV="$HERE/../device/opt/snapcast/bin"
mkdir -p "$DEV" && cp "$WORK/snapclient" "$DEV/snapclient"
trap - EXIT
step done
file "$WORK/snapclient"
ls -l "$WORK/snapclient"
