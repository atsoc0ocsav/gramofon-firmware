#!/bin/bash
# Create the Spotify Soloist relay container on a Proxmox VE host.
#
# Run as root on the Proxmox host. It copies the bridge/VLAN settings from a
# running container that already has an address in the target subnet, so it
# does not need to know how the host's bridges are laid out.
#
# Override any of these from the environment, e.g. CT_IP=192.168.20.26 ./proxmox-create-ct.sh
set -euo pipefail

CT_NAME=${CT_NAME:-soloist}
CT_IP=${CT_IP:-192.168.20.25}
CT_PREFIX=${CT_PREFIX:-24}
CT_GW=${CT_GW:-192.168.20.1}
SUBNET_RE=${SUBNET_RE:-' 192\.168\.20\.'}
STORAGE=${STORAGE:-local-lvm}
TMPL_STORAGE=${TMPL_STORAGE:-local}
SSH_KEY=${SSH_KEY:-'ssh-ed25519 AAAA...your-public-key...'}

say() { printf '== %s\n' "$*"; }
die() { printf '!! %s\n' "$*" >&2; exit 1; }

# 1. Thin pool headroom: a full pool takes every guest read-only.
read -r D M < <(lvs --noheadings -o data_percent,metadata_percent pve/data)
say "pve/data: data ${D}% metadata ${M}%"
awk -v d="$D" -v m="$M" 'BEGIN { exit !(d < 80 && m < 80) }' \
  || die "thin pool above 80%; free space first"

# 2. Address must be free.
if ping -c 2 -W 1 "$CT_IP" >/dev/null 2>&1; then
  die "$CT_IP answers ping; pick another with CT_IP=..."
fi
say "$CT_IP does not answer ping"

# 3. Network settings from a running CT already in the subnet.
REF=""
for c in $(pct list | awk 'NR > 1 && $2 == "running" { print $1 }'); do
  ADDRS=$(pct exec "$c" -- ip -4 -o addr show 2>/dev/null || true)
  if grep -q "inet$SUBNET_RE" <<<"$ADDRS"; then
    REF=$c; break
  fi
done
[ -n "$REF" ] || die "no running CT has an address matching$SUBNET_RE; paste: grep net0 /etc/pve/lxc/*.conf"
NET=$(sed -n 's/^net0: //p' "/etc/pve/lxc/$REF.conf")
BR=$(sed -n 's/.*bridge=\([^,]*\).*/\1/p' <<<"$NET")
TAG=$(sed -n 's/.*tag=\([0-9]*\).*/\1/p' <<<"$NET")
FW=$(sed -n 's/.*firewall=\([01]\).*/\1/p' <<<"$NET")
[ -n "$BR" ] || die "could not read bridge from CT $REF net0: $NET"
NET0="name=eth0,bridge=$BR${TAG:+,tag=$TAG}${FW:+,firewall=$FW},ip=$CT_IP/$CT_PREFIX,gw=$CT_GW"
say "reference CT $REF: $NET"
say "new net0: $NET0"

# 4. Debian 13 template (Soloist needs glibc >= 2.38).
pveam update >/dev/null
TMPL=$(pveam available --section system | awk '$2 ~ /^debian-13-standard/ { print $2 }' | sort -V | tail -1)
[ -n "$TMPL" ] || die "no debian-13-standard template offered by pveam"
HAVE=$(pveam list "$TMPL_STORAGE")
grep -q "$TMPL" <<<"$HAVE" || pveam download "$TMPL_STORAGE" "$TMPL"
say "template $TMPL"

# 5. Create and start.
ID=$(pvesh get /cluster/nextid)
KEYFILE=$(mktemp)
trap 'rm -f "$KEYFILE"' EXIT
printf '%s\n' "$SSH_KEY" >"$KEYFILE"
pct create "$ID" "$TMPL_STORAGE:vztmpl/$TMPL" \
  --hostname "$CT_NAME" \
  --description "Spotify Soloist, relayed over AirPlay to gramofon.lan" \
  --unprivileged 1 --features nesting=1 \
  --cores 1 --memory 512 --swap 256 \
  --rootfs "$STORAGE:4" \
  --net0 "$NET0" \
  --ssh-public-keys "$KEYFILE" \
  --onboot 1 --start 1
say "created CT $ID"

# 6. Prove the network from inside.
sleep 5
pct exec "$ID" -- ip -4 -o addr show eth0
if pct exec "$ID" -- ping -c 2 -W 2 "$CT_GW" >/dev/null 2>&1; then say "gateway reachable"; else say "gateway NOT reachable"; fi
if pct exec "$ID" -- getent hosts deb.debian.org >/dev/null; then say "DNS works"; else say "DNS does NOT work"; fi
say "done: CT $ID $CT_NAME at $CT_IP"
