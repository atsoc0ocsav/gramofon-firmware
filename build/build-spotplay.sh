#!/bin/sh
# Build spotplay (player/spotplay.c): static libogg + Tremor (integer Vorbis) + alsa-lib.
# Reuses the alsa-lib sysroot from build-shairport.sh. Output: device/opt/spotify/bin/spotplay
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
SRC=${SRC:-$HERE}
WORK=${WORK:-/tmp/gfz/work}
SYSROOT=$WORK/sysroot
BIN=$WORK/bin
[ -f "$SYSROOT/usr/lib/libasound.a" ] || { echo "run build-shairport.sh first (alsa-lib)"; exit 1; }
export PATH="$BIN:$PATH"
export CC=mips-cc AR=mips-ar RANLIB=mips-ranlib
export CFLAGS="-Os -ffunction-sections -fdata-sections"
export CPPFLAGS="-I$SYSROOT/usr/include" LDFLAGS="-L$SYSROOT/usr/lib -Wl,--gc-sections -static"
export PKG_CONFIG_PATH= PKG_CONFIG_LIBDIR="$SYSROOT/usr/lib/pkgconfig" PKG_CONFIG_SYSROOT_DIR="$SYSROOT"
HOST=mips-linux-musl

echo "=== libogg"
cd "$WORK" && rm -rf libogg-1.3.6 && tar xJf "$SRC/libogg-1.3.6.tar.xz" && cd libogg-1.3.6
./configure --host=$HOST --prefix=/usr --enable-static --disable-shared >../libogg.log 2>&1
make -j8 >>../libogg.log 2>&1 && make install DESTDIR="$SYSROOT" >>../libogg.log 2>&1

echo "=== tremor"
cd "$WORK" && rm -rf tremor-master && tar xzf "$SRC/tremor-master.tar.gz" && cd tremor-master
ACLOCAL_PATH="$SYSROOT/usr/share/aclocal" autoreconf -fi >../tremor.log 2>&1
./configure --host=$HOST --prefix=/usr --enable-static --disable-shared >>../tremor.log 2>&1
make -j8 >>../tremor.log 2>&1 && make install DESTDIR="$SYSROOT" >>../tremor.log 2>&1

echo "=== xzminidec (unpacks the xz-compressed binaries on the board)"
XZE=${XZE:-$SRC/xz-embedded}
mkdir -p "$HERE/../device/opt/spotify/bin"
mips-cc -Os -static -I"$XZE/linux/include/linux" -I"$XZE/userspace" -DXZ_DEC_ANY_CHECK -DXZ_USE_CRC64 \
	-DXZ_USE_SHA256 -DXZ_DEC_CONCATENATED -o "$WORK/xzminidec" "$XZE/userspace/xzminidec.c" \
	"$XZE"/linux/lib/xz/xz_crc32.c "$XZE"/linux/lib/xz/xz_crc64.c "$XZE"/linux/lib/xz/xz_sha256.c \
	"$XZE"/linux/lib/xz/xz_dec_stream.c "$XZE"/linux/lib/xz/xz_dec_lzma2.c "$XZE"/linux/lib/xz/xz_dec_bcj.c
/opt/homebrew/opt/llvm/bin/llvm-strip -o "$HERE/../device/opt/spotify/bin/xzminidec" "$WORK/xzminidec"

echo "=== spotplay"
mkdir -p "$HERE/../device/opt/spotify/bin"
mips-cc $CFLAGS $CPPFLAGS -Wall -Wextra -o "$WORK/spotplay" "$HERE/../player/spotplay.c" \
	$LDFLAGS -lvorbisidec -logg -lasound -lm -lpthread
/opt/homebrew/opt/llvm/bin/llvm-strip -o "$WORK/spotplay.stripped" "$WORK/spotplay"
# stored compressed in flash; the decoder dictionary must stay small (board RAM)
xz --format=xz --check=crc32 --lzma2=preset=9e,dict=8MiB -c "$WORK/spotplay.stripped" > "$HERE/../device/opt/spotify/spotplay.xz"
ls -l "$HERE/../device/opt/spotify/spotplay.xz" "$HERE/../device/opt/spotify/bin/xzminidec"
