# Gramofon revived

Turns a **Fon Gramofon (FON2415)**, a 2014 Wi-Fi music streamer whose Spotify Connect and cloud services are dead, into a working **AirPlay receiver** with SSH access and a local management page. It keeps Fon's stock Linux kernel, because that kernel carries the only existing driver for the board's audio path, and replaces the userland services with current, statically linked builds.

**Status (December 2026):** AirPlay, Spotify (through the relay below), SSH, the management page, LED and clock work on the author's unit.

## Contents

- [The solution](#the-solution)
  - [Architecture](#architecture)
  - [What runs on the Gramofon](#what-runs-on-the-gramofon)
  - [Spotify relay](#spotify-relay)
  - [Management page](#management-page): [LED](#led), [Button](#button)
  - [Security notes](#security-notes)
  - [Networking](#networking)
- [The project](#the-project)
  - [Repository layout](#repository-layout)
  - [Building](#building)
  - [Installing](#installing): [Serial console](#serial-console)
  - [Traps worth knowing](#traps-worth-knowing)
  - [Roadmap](#roadmap)
- [Documentation](#documentation)
- [Licence](#licence)
  - [Third-party software](#third-party-software)

## The solution

### Architecture

<p align="center"><img src="docs/images/architecture.png" alt="Architecture: AirPlay straight to the Gramofon, Spotify through the relay container and Snapcast, both into ALSA, the AK4430 DAC and the amplifier" width="680"></p>

Green lines carry Spotify audio, blue lines AirPlay audio, purple the analogue output, and grey lines control and management (source: [docs/diagrams/architecture.drawio](docs/diagrams/architecture.drawio), editable in draw.io). AirPlay goes straight from the phone to the Gramofon. Spotify goes through the relay, because Spotify's receiver does not run on MIPS.

### What runs on the Gramofon

| Component | Version | Notes |
| --- | --- | --- |
| AirPlay 1 receiver | shairport-sync 5.8.2 | ALSA `hw:0,0` (the PCM only takes S32), software volume, FFmpeg 9.1 reduced to the `alac` and `pcm_s16be` decoders, mbedtls 3.6.8, alsa-lib 1.2.16.1 |
| Snapcast client | snapclient 0.31.0 | static, ALSA `default` (plug to the S32 PCM), FLAC via integer libFLAC 1.4.3; started when `gramofon.main.snapcast_server` is set; yields the DAC to AirPlay during a session |
| SSH | dropbear 2026.95 | static, public-key only (password auth compiled out) |
| Management page | Lua CGI on the stock uhttpd (Fon's web UI and its `rpcd` JSON-RPC API on `/api` are removed; `/` redirects to the page) | tabs for overview, Wi-Fi (scan with signal bars, connect, disconnect), music (AirPlay name, restart, test tone), network (wired port, rescue access point) and device (page password, LED, clock, restart) |
| `gramofond` | shell daemon | LED from real state, keeps the radio on the home network's channel, NTP, mDNS on the live uplinks, and the rescue access point: by default it broadcasts only while there is no home connection (Wi-Fi or wired), stopping and starting `hostapd` alone so the Wi-Fi client stays connected |
| `wdfeed` | init script | feeds the hardware watchdog (replaces Fon's `ideafixd`) |
| `dns-sd` shim | shell | registers AirPlay with Fon's mDNSResponder, whose client library is broken |

Fon daemons disabled (not deleted): `ledd`, `buttond`, `anetd`, `wifid`, `configurator` (remote firmware upgrade), `inetcheckd`, `ideafixd`, `audiod`, `freecwmp2` (TR-069 remote management), `hotspotd`.

### Spotify relay

Spotify's official headless receiver, Soloist, ships only for x86_64 and ARM, so it runs on a small Debian container next to the Gramofon. It plays into a PipeWire fifo sink, snapserver encodes that to FLAC and streams it over TCP, and the Gramofon's static snapclient plays it. The phone sees an ordinary Spotify Connect device. Setup, files and firewall flows: [docs/soloist-relay.md](docs/soloist-relay.md).

Up to tag `v0.2.0` the Gramofon also ran Spotify Connect itself (librespot 0.8.0 with a Tremor decoder). It was removed: Spotify refuses librespot the audio decryption keys for accounts created after an unstated cutoff (`error audio key 0 1`), for every librespot version and with no known workaround ([librespot#1649](https://github.com/librespot-org/librespot/issues/1649)), and it took most of the free flash. The build scripts and patches are in that tag.

### Management page

`http://<device>/cgi-bin/manage`, HTTP basic auth (`/etc/httpd.conf`). On a fresh install the device answers on `192.168.10.1` over its own access point and its LAN port; that "rescue" network stays up even when the home Wi-Fi settings are wrong.

- Network changes (home Wi-Fi, wired/Wi-Fi addressing, rescue network) are applied by `net-apply` and **rolled back after 120 s unless you click "Keep these settings"**, so a mistake cannot lock you out.
- CSRF protection is a per-boot token embedded in the page plus a same-host Referer check. This uhttpd does not pass custom request headers to CGI, so a header check does not work.
- Wi-Fi passwords are never sent back to the browser.

#### LED

The LED is three on/off GPIO lines, so it cannot be dimmed (and the 100 Hz kernel tick makes software PWM flicker).

| Colour | Meaning |
| --- | --- |
| green | AirPlay is playing |
| off (or a chosen idle colour) | online, idle |
| red | no uplink |
| yellow | a network change is waiting for confirmation |

#### Button

Measured from the script's own press timestamp (never the kernel's `SEEN`), so stray events at boot cannot trigger anything.

| Hold | Action |
| --- | --- |
| under 2 s | stop playback (AirPlay restarts and drops the stream) |
| 3 to 8 s | reconnect the network |
| 10 to 20 s | reboot |

Powering on with the button held is the bootloader's own recovery and is untouched.

### Security notes

- The management page is plain HTTP with basic auth on port 80, so the password crosses the network unencrypted. Keep the Gramofon on a network you trust, and allow port 80 and SSH (22) only from your own hosts at the router ([docs/networking.md](docs/networking.md) shows the rule).
- SSH accepts keys only; password login is compiled out of dropbear.
- Fon's remote management (`freecwmp2`, TR-069) and remote firmware upgrade (`configurator`) are disabled, so the operator's servers can no longer push configuration or firmware.
- The Snapcast stream on the relay (TCP 1704) has no authentication: anyone who can reach that port can listen. Allow it only from the Gramofon.

### Networking

To run the Gramofon on a different VLAN or subnet from the phones (an IoT network, for example), see [docs/networking.md](docs/networking.md): the mDNS repeater, the ports in each direction and an OPNsense walk-through. For the Spotify relay's flows (container, Gramofon, phones), see [docs/soloist-relay.md](docs/soloist-relay.md#network).

## The project

### Repository layout

```
build/      build scripts (zig cross-compiler, static musl, soft-float MIPS32r2) and fetch-sources.sh
device/     files as they land on the board (/etc, /opt); build outputs are gitignored
install/    on-board install scripts
tools/      serial console (CH341 over libusb), flash dump helpers, test-tone generator, stream metrics
relay/      Spotify Soloist + snapserver container (Proxmox LXC) and its provisioning
patches/    source patches applied by the build scripts (Snapcast)
player/     small C helpers for the board (mkhash: salted MD5-crypt for the page password)
docs/       networking, the Spotify relay, how this was built, board photos, diagrams (draw.io sources in docs/diagrams/)
```

### Building

On macOS with Homebrew: `brew install zig llvm automake gnupg xz cmake boost`.

```sh
build/fetch-sources.sh            # downloads sources, checks pinned SHA-256
build/build-shairport.sh          # alsa-lib, popt, libconfig, mbedtls, FFmpeg, shairport-sync
build/build-dropbear.sh <dropbear-2026.95 tree>
build/build-snapclient.sh         # libFLAC + snapclient (needs build-shairport.sh first; brew boost)
python3 tools/make-tone.py        # device/opt/airplay/share/tone.wav
```

zig 0.17's `mips-linux-musleabi` target gives static soft-float binaries that run on the 2014 kernel. `zig objcopy` cannot strip big-endian ELF; the scripts use `llvm-strip`.

### Installing

Tested on one unit only: a FON2415 rev A1 (board `21514FON24151A1`) running Fon firmware 1.2.26. Other board revisions, or ISP builds of the firmware, may differ. Everything installs into the writable overlay; the stock firmware stays in the read-only image underneath.

1. Get a root shell: serial console (see [Serial console](#serial-console)), press Enter.
2. Back up the whole flash first (`tools/flash/`); keep the `art` partition (Wi-Fi calibration).
3. Install SSH (`install/install-ssh.sh`), then copy the `device/` tree and run `install/install-gramofon.sh` on the board (`scp -O`: dropbear has no SFTP).
4. Create `/etc/httpd.conf` with `/cgi-bin/manage:admin:<md5crypt hash>` (`openssl passwd -1`).
5. Open the management page on the rescue network (`http://192.168.10.1/cgi-bin/manage`), join the home Wi-Fi on the Wi-Fi tab, and change the rescue access point's password on the Network tab (it ships with Fon's per-unit key).
6. For Spotify, set up the relay ([docs/soloist-relay.md](docs/soloist-relay.md)), then point the Gramofon at it over SSH:

    ```sh
    uci set gramofon.main.snapcast_server=<relay address>
    uci commit gramofon
    /etc/init.d/snapclient restart
    ```

#### Serial console

The UART is the 4-pin row of through-holes on the solder side, silkscreen J2, next to the flash chip. Count from the square pad:

| Pin | Signal | Connect to the adapter |
| --- | --- | --- |
| 1 (square pad) | VCC, 3.3 V | nothing (the board has its own supply) |
| 2 | GND | GND |
| 3 | RX (board input) | TXD |
| 4 | TX (board output) | RXD, through a 1 to 10 kOhm resistor (4.7 kOhm used), **only after power-on** |

115200 8N1, 3.3 V logic. Use a 3.3 V adapter or a CH341A set to 3.3 V; 5 V on the data lines can damage the SoC.

<p align="center"><img src="docs/images/serial-header-pinout.jpg" alt="Serial header pinout" width="420"></p>

The board only boots if the adapter's RXD wire is attached to the TX pin **after** power-on: that pin is a boot strap, and the adapter's pull-up (even through 4.7 kOhm) stops the boot. For the same reason, do not reboot with that wire attached.

A CH341A in UART mode enumerates as USB `1a86:5523`, which macOS binds no driver to. `tools/serial/console_ch341.py` drives it directly through libusb (`uv run --with pyusb tools/serial/console_ch341.py 115200`), logs to `.serial/console.log` and sends whatever is appended to `.serial/tx.txt`; `tools/serial/run.py '<cmd>'` sends one command and prints the reply.

Photos of the header on the board and of the adapter wired to it are in [docs/development.md](docs/development.md#getting-a-console); more board photos: [component side](docs/images/board-component-side.jpg), [component side, upper half](docs/images/board-component-side-top.jpg).

### Traps worth knowing

- **Fon's `ideafixd` is its procd stand-in and holds `/dev/watchdog`.** It stops feeding the watchdog when Fon's other daemons disappear, so disabling them without replacing it gives a silent reset loop. It also launches the services whose init scripts use `procd_*` (uhttpd, rpcd, dnsmasqhelper, mdnshelper): with it gone they no longer start, so `/etc/init.d/web` runs uhttpd and rpcd itself. The stock `/etc/init.d/watchdog` cannot take over the watchdog (`/sbin/watchdog` is missing, BusyBox has no applet).
- `busybox ps` truncates command lines; read `/proc/<pid>/cmdline` before copying a daemon's arguments (uhttpd's listen address was cut off).
- The stock mDNSResponder init script reads its interface lists with `config_list_foreach`, so they must be uci lists (`add_list`); a plain `uci set` silently stops the responder.
- SSH is key-only (password authentication is compiled out of dropbear). Keys can be added and removed on the page (Device tab) or in `/root/.ssh/authorized_keys`.
- `uhttpd -m` hashes with an empty salt; `mkhash` (`player/mkhash.c`) makes a salted MD5-crypt from stdin. uhttpd only reads `/etc/httpd.conf` at start, and kills a CGI's children when the response ends, so the page restarts it through `start-stop-daemon -b`.
- `/usr/lib/libdns_sd.so` points into Fon's build tree, and mDNSResponder runs in static-file mode with no client socket; services are uci `*-service` sections.
- Unused Wi-Fi sections have the type `wifi-iface-off`; the client section becomes `wifi-iface` when configured.
- The access point stays up while the Wi-Fi client fails to associate, and follows the client's channel (one radio).
- shairport-sync exits on some stream errors, so its init script respawns it.
- **Every DHCP renewal deleted the kernel's default route** while netifd kept listing it, so the Gramofon lost everything beyond its own subnet at each renewal (every 30 min on the author's IoT network); a Snapcast stream then stalled and the client fell into an ALSA reopen loop (crackle, blue LED). `/lib/netifd/dhcp.script` now drops renewals that change nothing; `gramofond` still re-adds a missing route within 2 s as a safety net.
- Fon's `rc.common` `restart()` runs `trap '' TERM` before `start`, so a daemon started by a restart inherits SIGTERM as ignored and survives the next `stop`. The Gramofon init scripts override `restart()`; mDNSResponder is stopped with SIGINT.

### Roadmap

- **Slim read-only image**: rebuild the squashfs without Fon's unused stack (Python 2.7, GStreamer, GLib, libxml2, mopidy, the old web UI, hotspot), keeping the stock kernel, to free several MB for the writable overlay (about 2.2 MB free now). Needs a reflash of the firmware partition; keep a full flash backup and serial access ready.
- **Cast from the YouTube and YouTube Music apps**: run a YouTube cast receiver on the relay next to Soloist (for example [yt-cast-receiver](https://github.com/patrickkfkan/yt-cast-receiver), the Node.js library behind Volumio's [YouTube Cast Receiver](https://github.com/patrickkfkan/volumio-ytcr) plugin), play the audio of the cast video into the same PipeWire sink, and let Snapcast carry it to the Gramofon. The phone finds the receiver over DIAL (SSDP, UDP 1900 to 239.255.255.250), so across VLANs the router has to repeat SSDP as well as mDNS. It is an unofficial protocol that YouTube changes from time to time, so expect breakage between updates.
- **Build on Linux**: the build scripts are written for macOS with Homebrew. zig targets the board the same way from Linux, so the work is the host packages and paths (llvm-strip, autotools, Boost); not tried yet.
- **Current kernel**: a full OpenWrt port needs a device tree and a port of the `ath79-i2s`/`ath79-pcm`/`ak4430` ASoC drivers from the GPL source of the stock kernel.

## Documentation

| Document | What it covers |
| --- | --- |
| [docs/development.md](docs/development.md) | The hardware (parts list, board photos) and how the firmware was built, in the order things happened and why |
| [docs/soloist-relay.md](docs/soloist-relay.md) | The Spotify relay: container setup, API key, files, stream quality, why not AirPlay, firewall flows |
| [docs/networking.md](docs/networking.md) | Running the Gramofon on its own VLAN or subnet: mDNS repeater, ports in each direction, an OPNsense example |
| [docs/diagrams/](docs/diagrams/) | draw.io sources of the diagrams |

## Licence

This work is licensed under [CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/) (full text in [LICENSE](LICENSE), summary and exceptions in [NOTICE](NOTICE)). It is source-available, not OSI open source.

- **Allowed:** use, copy, modify and share it for non-commercial purposes.
- **Required:** credit the author, and release adaptations under the same licence.
- **Not allowed without written permission:** commercial use, including selling devices, firmware or services built on it.

Two files derived from third-party code keep their original licence: `device/lib/netifd/dhcp.script` (OpenWrt, GPL-2.0-only) and `patches/snapcast-0.31.0-gramofon.patch` (Snapcast, GPL-3.0-or-later).

### Third-party software

Built from upstream sources (fetched by `build/fetch-sources.sh`, not vendored): shairport-sync (MIT), FFmpeg (LGPL-2.1+), alsa-lib (LGPL-2.1+), mbedtls (Apache-2.0), popt (MIT), libconfig (LGPL-2.1+), dropbear (MIT-style), Snapcast (GPL-3.0+), libFLAC (BSD-3-Clause), Boost headers (BSL-1.0). Distributing the binaries carries those licences' obligations.
