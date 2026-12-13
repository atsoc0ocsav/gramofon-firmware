#!/bin/bash
# Provision the Soloist relay container (Debian 13): PipeWire from trixie-backports, a fifo
# sink feeding snapserver (the Gramofon's snapclient plays it), an AirPlay (RAOP) sink kept as a
# fallback, and Spotify Soloist as a user service of `soloist`.
#
# Run from this directory, with the Gramofon's address (for the fallback AirPlay sink):
#   GRAMOFON=192.168.30.112 ./provision-ct.sh root@relay.example [ssh options...]
# Idempotent. Downloads Soloist from Spotify's CDN on the container itself, because the
# binaries may not be redistributed. The API key is set afterwards with soloist-set-key
# (installed here; see docs/soloist-relay.md).
set -euo pipefail
HOST=${1:?usage: GRAMOFON=<address> $0 user@host [ssh options]}; shift
: "${GRAMOFON:?set GRAMOFON to the address or name of the Gramofon}"
DIR=$(cd "$(dirname "$0")" && pwd)
RAOP=$(mktemp)
trap 'rm -f "$RAOP"' EXIT
sed "s/@GRAMOFON@/$GRAMOFON/g" "$DIR/files/50-raop-gramofon.conf" > "$RAOP"

scp -q "$@" "$RAOP" "$HOST:/tmp/50-raop-gramofon.conf"
scp -q "$@" "$DIR/files/60-snapcast-fifo.conf" "$DIR/files/soloist.service" \
  "$DIR/files/snapserver.conf" "$DIR/files/soloist-set-key" "$HOST:/tmp/"
# shellcheck disable=SC2029
ssh "$@" "$HOST" 'bash -s' <<'EOF'
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
say() { printf '== %s\n' "$*"; }

# PipeWire >= 1.4.8: 1.4.2 (trixie) sends ALAC frames without the end tag, which
# shairport-sync's FFmpeg decoder rejects ("no end tag found"), so nothing plays.
cat > /etc/apt/sources.list.d/backports.sources <<'SRC'
Types: deb
URIs: http://deb.debian.org/debian
Suites: trixie-backports
Components: main
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
SRC
apt-get update -qq
apt-get install -y -qq --no-install-recommends curl ca-certificates dbus-user-session snapserver >/dev/null
apt-get install -y -qq --no-install-recommends -t trixie-backports \
  pipewire pipewire-bin pipewire-pulse libpipewire-0.3-modules libspa-0.2-modules wireplumber >/dev/null
say "$(pipewire --version | tail -1)"

id soloist >/dev/null 2>&1 ||
  useradd --system --create-home --home-dir /var/lib/soloist --shell /usr/sbin/nologin soloist
loginctl enable-linger soloist
H=/var/lib/soloist
install -d -o soloist -g soloist $H/.config $H/.config/pipewire $H/.config/pipewire/pipewire.conf.d \
  $H/.config/systemd $H/.config/systemd/user $H/data $H/cache
install -m 644 -o soloist -g soloist /tmp/50-raop-gramofon.conf $H/.config/pipewire/pipewire.conf.d/
install -m 644 -o soloist -g soloist /tmp/60-snapcast-fifo.conf $H/.config/pipewire/pipewire.conf.d/
install -m 644 -o soloist -g soloist /tmp/soloist.service $H/.config/systemd/user/
rm -f /tmp/50-raop-gramofon.conf /tmp/60-snapcast-fifo.conf /tmp/soloist.service

# Snapcast server: PipeWire's fifo sink (owned by soloist) -> snapserver -> TCP 1704
install -d -m 0750 -o soloist -g _snapserver /var/lib/snapfifo
[ -f /etc/snapserver.conf.dist ] || cp /etc/snapserver.conf /etc/snapserver.conf.dist
install -m 644 /tmp/snapserver.conf /etc/snapserver.conf && rm -f /tmp/snapserver.conf

# API key file: root writes it, the service reads it through the group
install -d -m 750 -o root -g soloist /etc/soloist
[ -f /etc/soloist/soloist.env ] || install -m 640 -o root -g soloist /dev/null /etc/soloist/soloist.env
install -m 755 /tmp/soloist-set-key /usr/local/sbin/soloist-set-key && rm -f /tmp/soloist-set-key

# Soloist itself; a newer build replaces an older one (exit code 10 = build expired)
curl -fsSL -o /tmp/soloist.tar.gz https://soloist-builds.spotifycdn.com/soloist_release_x86_64.tar.gz
rm -rf /tmp/soloist-x && mkdir /tmp/soloist-x && tar -xzf /tmp/soloist.tar.gz -C /tmp/soloist-x
if ! cmp -s /tmp/soloist-x/soloist /usr/local/bin/soloist; then
  install -m 755 /tmp/soloist-x/soloist /usr/local/bin/soloist
  say "installed $(soloist --version)"
else
  say "unchanged $(soloist --version)"
fi
rm -rf /tmp/soloist-x /tmp/soloist.tar.gz

U=$(id -u soloist)
sleep 1
R="runuser -u soloist -- env XDG_RUNTIME_DIR=/run/user/$U DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$U/bus"
$R systemctl --user daemon-reload
$R systemctl --user enable pipewire.service wireplumber.service pipewire-pulse.service soloist.service >/dev/null 2>&1
$R systemctl --user restart pipewire.service wireplumber.service pipewire-pulse.service
sleep 4
$R wpctl status | sed -n '/Sinks:/,/Sources:/p' | grep -q 'Gramofon (Snapcast)' && say "Snapcast sink present" ||
  say "Snapcast sink MISSING"
systemctl enable --now snapserver >/dev/null 2>&1; systemctl restart snapserver; sleep 3
ss -ltn | grep -q ':1704 ' && say "snapserver listening on 1704" || say "snapserver NOT listening"
$R systemctl --user restart soloist.service || true
$R systemctl --user is-active soloist.service >/dev/null && say "soloist running" ||
  say "soloist not running (no API key yet? run: ssh -t <this container> soloist-set-key)"
EOF
