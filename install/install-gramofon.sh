#!/bin/sh
# Install the Gramofon management software from an unpacked package in the current dir.
# Idempotent. Keeps an existing /etc/config/gramofon.
set -e
cp -R opt/gramofon /opt/
cp etc/init.d/gramofon etc/init.d/wdfeed /etc/init.d/
mkdir -p /etc/hotplug.d/button /etc/hotplug.d/iface
cp etc/hotplug.d/button/10-gramofon /etc/hotplug.d/button/
cp etc/hotplug.d/iface/90-gramofon /etc/hotplug.d/iface/
[ -f /etc/config/gramofon ] || cp etc/config/gramofon /etc/config/gramofon
chmod 755 /opt/gramofon/bin/* /opt/gramofon/www/manage.lua /etc/init.d/gramofon /etc/init.d/wdfeed \
	/etc/hotplug.d/button/10-gramofon /etc/hotplug.d/iface/90-gramofon
mkdir -p /www/cgi-bin
rm -f /www/cgi-bin/manage
ln -s /opt/gramofon/www/manage.lua /www/cgi-bin/manage
# Fon's ideafixd holds /dev/watchdog and resets the board once the daemons it supervises
# are gone. Hand the watchdog over first: stop ideafixd, then start wdfeed at once.
/etc/init.d/wdfeed enable
if pidof ideafixd >/dev/null; then
	/etc/init.d/ideafixd disable >/dev/null 2>&1 || true
	killall ideafixd 2>/dev/null || true
	sleep 1
fi
/etc/init.d/wdfeed start
/etc/init.d/ideafixd disable >/dev/null 2>&1 || true
# Fon daemons this replaces (LED, button, network modes, Wi-Fi interface toggling,
# remote firmware upgrade, internet check, Fon's dead Spotify/audio, TR-069, hotspot).
# Disabled, not deleted.
for s in ledd buttond anetd wifid configurator inetcheckd audiod freecwmp2 hotspotd hotspotd-preconf; do
	[ -x /etc/init.d/$s ] || continue
	/etc/init.d/$s stop >/dev/null 2>&1 || true
	/etc/init.d/$s disable >/dev/null 2>&1 || true
done
killall ledd buttond anetd wifid configurator inetcheckd audiod 2>/dev/null || true
/etc/init.d/gramofon enable
/etc/init.d/gramofon stop >/dev/null 2>&1 || true
/etc/init.d/gramofon start
echo installed
