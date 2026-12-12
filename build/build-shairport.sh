#!/bin/sh
# Cross-build a static, soft-float MIPS32r2 (big-endian) shairport-sync for the Gramofon
# (AR9341, Linux 3.3.8, uClibc userland) with zig's musl. AirPlay 1 only, ALSA output,
# mbedtls, a minimal FFmpeg (ALAC decoder + swresample), external dns-sd for mDNS.
# Sources are expected in $SRC; everything is built under $WORK.
set -eu
SRC=${SRC:-$(cd "$(dirname "$0")" && pwd)}
WORK=${WORK:-/tmp/gfz/work}
SYSROOT=$WORK/sysroot
BIN=$WORK/bin
J=8
mkdir -p "$WORK" "$SYSROOT/usr" "$BIN"

# compiler wrappers, so no tool ever sees a multi-word CC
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
export CC=mips-cc CXX=mips-c++ AR=mips-ar RANLIB=mips-ranlib
export CFLAGS="-Os -ffunction-sections -fdata-sections"
export CPPFLAGS="-I$SYSROOT/usr/include"
export LDFLAGS="-L$SYSROOT/usr/lib -Wl,--gc-sections -static"
export PKG_CONFIG_PATH= PKG_CONFIG_LIBDIR="$SYSROOT/usr/lib/pkgconfig" PKG_CONFIG_SYSROOT_DIR="$SYSROOT"
HOST=mips-linux-musl

step() { echo "=== $(date +%H:%M:%S) $*"; }

step alsa-lib
cd "$WORK" && rm -rf alsa-lib-1.2.16.1 && tar xjf "$SRC/alsa-lib-1.2.16.1.tar.bz2" && cd alsa-lib-1.2.16.1
./configure --host=$HOST --prefix=/usr --enable-static --disable-shared --disable-python \
  --disable-ucm --disable-topology --disable-alisp --disable-old-symbols --disable-seq \
  --disable-rawmidi --disable-hwdep --with-configdir=/opt/airplay/share/alsa >../alsa.log 2>&1
make -j$J >>../alsa.log 2>&1 && make install DESTDIR="$SYSROOT" >>../alsa.log 2>&1

step popt
cd "$WORK" && rm -rf popt-1.19 && tar xzf "$SRC/popt-1.19.tar.gz" && cd popt-1.19
./configure --host=$HOST --prefix=/usr --enable-static --disable-shared --disable-nls >../popt.log 2>&1
make -j$J >>../popt.log 2>&1 && make install DESTDIR="$SYSROOT" >>../popt.log 2>&1

step libconfig
cd "$WORK" && rm -rf libconfig-1.8.3 && tar xzf "$SRC/libconfig-1.8.3.tar.gz" && cd libconfig-1.8.3
autoreconf -fi >../libconfig.log 2>&1
./configure --host=$HOST --prefix=/usr --enable-static --disable-shared --disable-cxx \
  --disable-examples --disable-tests >>../libconfig.log 2>&1
make -j$J -C lib >>../libconfig.log 2>&1 && make -C lib install DESTDIR="$SYSROOT" >>../libconfig.log 2>&1

step mbedtls
cd "$WORK" && rm -rf mbedtls-3.6.8 && tar xjf "$SRC/mbedtls-3.6.8.tar.bz2" && cd mbedtls-3.6.8
make -j$J lib CC=mips-cc AR=mips-ar CFLAGS="$CFLAGS" >../mbedtls.log 2>&1
cp -R include/mbedtls include/psa "$SYSROOT/usr/include/"
cp library/libmbedtls.a library/libmbedx509.a library/libmbedcrypto.a "$SYSROOT/usr/lib/"

step ffmpeg
cd "$WORK" && rm -rf ffmpeg-9.1 && tar xJf "$SRC/ffmpeg-9.1.tar.xz" && cd ffmpeg-9.1
./configure --prefix=/usr --enable-cross-compile --arch=mips --target-os=linux \
  --cc=mips-cc --cxx=mips-c++ --ar=mips-ar --ranlib=mips-ranlib \
  --nm=/opt/homebrew/opt/llvm/bin/llvm-nm --strip=/opt/homebrew/opt/llvm/bin/llvm-strip \
  --extra-cflags="$CFLAGS" --enable-static --disable-shared --disable-asm --disable-programs \
  --disable-doc --disable-network --disable-autodetect --disable-everything --enable-small \
  --enable-decoder=alac,pcm_s16be --enable-swresample --disable-avdevice --disable-avfilter --disable-swscale \
  --pkg-config=pkg-config >../ffmpeg.log 2>&1
make -j$J >>../ffmpeg.log 2>&1 && make install DESTDIR="$SYSROOT" >>../ffmpeg.log 2>&1

step shairport-sync
cd "$WORK" && rm -rf shairport-sync-5.8.2 && tar xzf "$SRC/shairport-sync-5.8.2.tar.gz" && cd shairport-sync-5.8.2
autoreconf -fi >../shairport.log 2>&1
LIBS="-lavformat -lavcodec -lswresample -lavutil -lasound -lconfig -lpopt -lmbedtls -lmbedx509 -lmbedcrypto -lm -lpthread" \
./configure --host=$HOST --prefix=/opt/airplay --sysconfdir=/opt/airplay/etc --with-os=linux \
  --with-alsa --with-ssl=mbedtls --with-ffmpeg --with-external-mdns --without-avahi \
  --without-dns_sd --without-tinysvcmdns >>../shairport.log 2>&1
make -j$J >>../shairport.log 2>&1
/opt/homebrew/opt/llvm/bin/llvm-strip -o "$WORK/shairport-sync" shairport-sync
mkdir -p "$WORK/alsa-share" && cp -R "$SYSROOT/opt/airplay/share/alsa/." "$WORK/alsa-share/"
# drop the build outputs into the device tree (gitignored there)
DEV=$(cd "$(dirname "$0")/../device" && pwd)
mkdir -p "$DEV/opt/airplay/bin" "$DEV/opt/airplay/share"
cp "$WORK/shairport-sync" "$DEV/opt/airplay/bin/shairport-sync"
rm -rf "$DEV/opt/airplay/share/alsa" && cp -R "$WORK/alsa-share" "$DEV/opt/airplay/share/alsa"
step done
file "$WORK/shairport-sync"
ls -l "$WORK/shairport-sync"
