#!/bin/sh
# Download the third-party sources the build scripts expect next to them, and check
# each against the SHA-256 recorded when the shipped binaries were built (2026-12-11).
set -eu
cd "$(dirname "$0")"
fetch() { # fetch <file> <url> <sha256>
	[ -f "$1" ] || curl -fsSL -o "$1" "$2"
	got=$(shasum -a 256 "$1" | cut -d' ' -f1)
	[ "$got" = "$3" ] && echo "ok   $1" || { echo "BAD  $1 ($got)"; exit 1; }
}
fetch alsa-lib-1.2.16.1.tar.bz2 https://www.alsa-project.org/files/pub/lib/alsa-lib-1.2.16.1.tar.bz2 f740db7f488255944ffd4428416ee3390a96742856916433df468c281436480e
fetch dropbear-2026.95.tar.bz2 https://matt.ucc.asn.au/dropbear/releases/dropbear-2026.95.tar.bz2 931b8ed5e8f5493951af656bf0e52164e7cc49a073f8942fabb580472680ad36
fetch ffmpeg-9.1.tar.xz https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz 1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433
fetch libconfig-1.8.3.tar.gz https://github.com/hyperrealm/libconfig/archive/refs/tags/v1.8.3.tar.gz 683f723d647befcdb36e1a4a61a83ae8c89dc7959ca872a7407b6c8152104162
fetch mbedtls-3.6.8.tar.bz2 https://github.com/Mbed-TLS/mbedtls/releases/download/mbedtls-3.6.8/mbedtls-3.6.8.tar.bz2 bc54b818e87f49c0b3281dd85d24adaede0e63b4e822e3fbd49c005a38b9595b
fetch popt-1.19.tar.gz https://ftp.osuosl.org/pub/rpm/popt/releases/popt-1.x/popt-1.19.tar.gz c25a4838fc8e4c1c8aacb8bd620edb3084a3d63bf8987fdad3ca2758c63240f9
fetch snapcast-0.31.0.tar.gz https://github.com/badaix/snapcast/archive/refs/tags/v0.31.0.tar.gz d38d576f85bfa936412413b6860875ba3b462a8e67405f3984a0485778f2fdac
fetch flac-1.4.3.tar.xz https://downloads.xiph.org/releases/flac/flac-1.4.3.tar.xz 6c58e69cd22348f441b861092b825e591d0b822e106de6eb0ee4d05d27205b70
fetch shairport-sync-5.8.2.tar.gz https://github.com/mikebrady/shairport-sync/archive/refs/tags/5.8.2.tar.gz 076aa6f2231a48d7b88687ae9c083028eec357bdad7031e736282b5f1d061b84
