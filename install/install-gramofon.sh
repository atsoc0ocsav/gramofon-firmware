#!/bin/sh
# Install the Gramofon management software from an unpacked package in the current dir.
# Idempotent. Keeps an existing /etc/config/gramofon.
set -e
cp -R opt/gramofon /opt/
cp etc/init.d/gramofon etc/init.d/wdfeed etc/init.d/web /etc/init.d/
# DHCP client script that does not pass unchanged renewals on to netifd (see the script)
cp lib/netifd/dhcp.script /lib/netifd/dhcp.script && chmod 755 /lib/netifd/dhcp.script
# Snapcast client (only runs once gramofon.main.snapcast_server is set)
if [ -x opt/snapcast/bin/snapclient ]; then
	mkdir -p /opt/snapcast/bin && cp opt/snapcast/bin/snapclient opt/snapcast/bin/snapstats /opt/snapcast/bin/
	cp etc/init.d/snapclient /etc/init.d/ && chmod 755 /etc/init.d/snapclient && /etc/init.d/snapclient enable
fi
mkdir -p /etc/hotplug.d/button /etc/hotplug.d/iface
cp etc/hotplug.d/button/10-gramofon /etc/hotplug.d/button/
cp etc/hotplug.d/iface/90-gramofon /etc/hotplug.d/iface/
[ -f /etc/config/gramofon ] || cp etc/config/gramofon /etc/config/gramofon
# a recognisable name on the network (DHCP, mDNS) instead of Fon's "fonera"
uci set system.system.hostname=gramofon; uci commit system; echo gramofon > /proc/sys/kernel/hostname
chmod 755 /opt/gramofon/bin/* /opt/gramofon/www/manage.lua /etc/init.d/gramofon /etc/init.d/wdfeed /etc/init.d/web \
	/etc/hotplug.d/button/10-gramofon /etc/hotplug.d/iface/90-gramofon
# Fon's web UI lives in the read-only image (/rom/www); deleting it through the overlay
# hides it (whiteouts) at no flash cost. / then redirects to the management page.
for e in /www/*; do
	case "$e" in /www/cgi-bin) ;; *) rm -rf "$e" ;; esac
done
cp www/index.html /www/index.html
mkdir -p /www/cgi-bin
rm -f /www/cgi-bin/manage
ln -s /opt/gramofon/www/manage.lua /www/cgi-bin/manage
/etc/init.d/rpcd disable >/dev/null 2>&1 || true
uci -q delete mDNSResponder.HTTPDRPCPriv; uci commit mDNSResponder
# Fon's ideafixd is its procd stand-in: it launches uhttpd, rpcd, dnsmasqhelper and mdnshelper,
# holds /dev/watchdog, and resets the board once the daemons it supervises are gone.
# 1. Web server and rpcd move to /etc/init.d/web (own respawn loop, full uhttpd arguments).
for s in uhttpd rpcd dnsmasqhelper mdnshelper; do /etc/init.d/$s disable >/dev/null 2>&1 || true; done
/etc/init.d/web enable
# 2. Hand the watchdog over: stop ideafixd, then start wdfeed at once.
/etc/init.d/wdfeed enable
if pidof ideafixd >/dev/null; then
	/etc/init.d/ideafixd disable >/dev/null 2>&1 || true
	killall ideafixd 2>/dev/null || true
	sleep 1
fi
/etc/init.d/wdfeed start
/etc/init.d/ideafixd disable >/dev/null 2>&1 || true
killall uhttpd rpcd mdnshelperd dnsmasqhelperd 2>/dev/null || true
sleep 1
/etc/init.d/web start
# Fon daemons this replaces (LED, button, network modes, Wi-Fi interface toggling,
# remote firmware upgrade, internet check, Fon's dead Spotify/audio, TR-069, hotspot,
# cronosd: NTP against Fon's dead servers every few minutes; gramofond sets the clock).
# Disabled, not deleted.
for s in ledd buttond anetd wifid configurator inetcheckd audiod freecwmp2 hotspotd hotspotd-preconf cronosd; do
	[ -x /etc/init.d/$s ] || continue
	/etc/init.d/$s stop >/dev/null 2>&1 || true
	/etc/init.d/$s disable >/dev/null 2>&1 || true
done
killall ledd buttond anetd wifid configurator inetcheckd audiod cronosd 2>/dev/null || true
# Spotify Connect via librespot was removed after v0.2.0 (Spotify refuses audio keys to
# librespot for newer accounts); take out what an older install left behind.
if [ -f /etc/init.d/spotify ]; then
	/etc/init.d/spotify stop >/dev/null 2>&1 || true
	/etc/init.d/spotify disable >/dev/null 2>&1 || true
	rm -rf /etc/init.d/spotify /opt/spotify /etc/spotify /tmp/spotify /tmp/spotify-* /var/run/spotify-loop.pid
	uci -q delete gramofon.main.spotify; uci -q delete gramofon.main.spotify_name; uci -q delete gramofon.main.spotify_bitrate
	uci commit gramofon
fi
# Fon's mDNS entries for its dead Spotify Connect and MPD services would show up as
# devices that never answer
for e in SpotifyPriv SpotifyPub SpotifyWan MPDPriv MPDPub; do uci -q delete mDNSResponder.$e; done
uci commit mDNSResponder
/etc/init.d/gramofon enable
/etc/init.d/gramofon stop >/dev/null 2>&1 || true
/etc/init.d/gramofon start
echo installed
