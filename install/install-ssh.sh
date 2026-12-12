#!/bin/sh
# Install the static dropbear (key-only SSH). Run on the board from a directory holding
# dropbearmulti (build/build-dropbear.sh), dropbear.init (device/etc/init.d/dropbear) and
# authorized_keys (your public key).
set -e
cp ./dropbearmulti /usr/sbin/dropbearmulti
chmod 755 /usr/sbin/dropbearmulti
ln -sf dropbearmulti /usr/sbin/dropbear
ln -sf ../sbin/dropbearmulti /usr/bin/dropbearkey
ln -sf ../sbin/dropbearmulti /usr/bin/scp
mkdir -p /etc/dropbear /root/.ssh
chmod 700 /root /root/.ssh
cp ./authorized_keys /root/.ssh/authorized_keys
chmod 600 /root/.ssh/authorized_keys
[ -f /etc/dropbear/dropbear_ed25519_host_key ] || dropbearkey -t ed25519 -f /etc/dropbear/dropbear_ed25519_host_key >/dev/null
[ -f /etc/dropbear/dropbear_ecdsa_host_key ] || dropbearkey -t ecdsa -s 256 -f /etc/dropbear/dropbear_ecdsa_host_key >/dev/null
cp ./dropbear.init /etc/init.d/dropbear
chmod 755 /etc/init.d/dropbear
/etc/init.d/dropbear enable
/etc/init.d/dropbear restart
sleep 1
netstat -ltn | grep ':22 '
for k in /etc/dropbear/dropbear_*_host_key; do dropbearkey -y -f "$k" | grep -i fingerprint; done
df -h /overlay | tail -1
