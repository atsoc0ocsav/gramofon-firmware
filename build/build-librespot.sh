#!/bin/sh
# Cross-build librespot (Spotify Connect receiver) for the Gramofon: Rust nightly with
# build-std for the tier-3 target mips-unknown-linux-musl (MIPS32r2, big-endian, soft-float),
# linked with zig's musl. Features: rustls with compiled-in roots (no OS cert store on the
# board), libmdns discovery, and the passthrough decoder, which hands the encrypted-then-
# decrypted Ogg Vorbis stream to an external integer decoder because this CPU has no FPU.
# Usage: build-librespot.sh <librespot source tree>
set -eu
SRC=${1:?path to a librespot checkout (tag v0.8.0)}
HERE=$(cd "$(dirname "$0")" && pwd)
BIN=${WORK:-/tmp/gfz/work}/bin
mkdir -p "$BIN"
# cc-rs and rustc add --target=<rust triple>, which zig cannot parse; drop it
cat > "$BIN/mips-cc-rs" <<'EOF'
#!/bin/sh
for a in "$@"; do
	shift
	case "$a" in --target=*) ;; *) set -- "$@" "$a" ;; esac
done
exec zig cc -target mips-linux-musleabi -mcpu=mips32r2 "$@"
EOF
printf '#!/bin/sh\nexec zig ar "$@"\n' > "$BIN/mips-ar"
chmod +x "$BIN/mips-cc-rs" "$BIN/mips-ar"
export PATH="/opt/homebrew/opt/rustup/bin:$BIN:$PATH"
export CARGO_TARGET_MIPS_UNKNOWN_LINUX_MUSL_LINKER=mips-cc-rs
export CC_mips_unknown_linux_musl=mips-cc-rs AR_mips_unknown_linux_musl=mips-ar
export RUSTFLAGS="-C target-feature=+crt-static -C link-self-contained=no -Z location-detail=none -Z fmt-debug=shallow"
export CARGO_PROFILE_RELEASE_OPT_LEVEL=z CARGO_PROFILE_RELEASE_LTO=fat \
	CARGO_PROFILE_RELEASE_CODEGEN_UNITS=1 CARGO_PROFILE_RELEASE_PANIC=abort CARGO_PROFILE_RELEASE_STRIP=symbols
cd "$SRC"
# Linux 3.3 has no IPv6 here and no SO_REUSEPORT: patch librespot's discovery server
# (IPv4 fallback, and [patch.crates-io] pointing libmdns at a patched copy) and libmdns.
PATCHES="$HERE/../patches"
if git apply --check "$PATCHES/librespot-0.8.0-old-kernel.patch" 2>/dev/null; then
	git apply "$PATCHES/librespot-0.8.0-old-kernel.patch" && echo "applied librespot-0.8.0-old-kernel.patch"
fi
if [ ! -d vendor-patched/libmdns-0.10.1 ]; then
	cargo +nightly fetch >/dev/null 2>&1 || true
	REG=$(ls -d "$HOME"/.cargo/registry/src/*/libmdns-0.10.1 | head -1)
	mkdir -p vendor-patched && cp -R "$REG" vendor-patched/
	patch -p1 -d vendor-patched/libmdns-0.10.1 < "$PATCHES/libmdns-0.10.1-reuseport-optional.patch"
fi
cargo +nightly build --release \
	-Z build-std=std,panic_abort \
	--target mips-unknown-linux-musl --no-default-features \
	--features "rustls-tls-webpki-roots,with-libmdns,passthrough-decoder"
OUT="$HERE/../device/opt/spotify"
mkdir -p "$OUT"
# 6.9 MB raw; stored xz-compressed (about 1.95 MB) and unpacked to /tmp by /etc/init.d/spotify.
# UPX is not an option: its stubs use memfd_create, which Linux 3.3 lacks (they trap).
xz --format=xz --check=crc32 --lzma2=preset=9e,dict=8MiB -c target/mips-unknown-linux-musl/release/librespot > "$OUT/librespot.xz"
ls -l target/mips-unknown-linux-musl/release/librespot "$OUT/librespot.xz"
