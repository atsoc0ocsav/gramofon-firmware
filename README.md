# Gramofon revived

Turns a **Fon Gramofon (FON2415)**, a 2014 Wi-Fi music streamer whose Spotify Connect and cloud services are dead, into a working **AirPlay receiver** with SSH access and a local management page. It keeps Fon's stock Linux kernel, because that kernel carries the only existing driver for the board's audio path, and replaces the userland services with current, statically linked builds.

Status (December 2026): AirPlay, SSH, the management page, LED and clock work on the author's unit. Spotify plays through a relay: [docs/soloist-relay.md](docs/soloist-relay.md) runs Spotify's official Soloist receiver on a small x86_64 container and sends its audio to the Gramofon with Snapcast (FLAC over TCP); the Gramofon runs a static snapclient.

Up to tag `v0.2.0` the Gramofon also ran Spotify Connect itself (librespot 0.8.0 with a Tremor decoder). It was removed: Spotify refuses librespot the audio decryption keys for accounts created after an unstated cutoff (`error audio key 0 1`), for every librespot version and with no known workaround ([librespot#1649](https://github.com/librespot-org/librespot/issues/1649)), and it took most of the free flash. The build scripts and patches are in that tag.

## Architecture

```mermaid
flowchart TB
  accTitle: Gramofon architecture
  accDescr: AirPlay goes from the phone straight to the Gramofon. Spotify goes from the app to Soloist on a relay container, then over Snapcast to the Gramofon. Both play through ALSA into the AK4430 DAC and the amplifier.

  subgraph clients["📱 Phones and computers"]
    direction LR
    app(["Spotify app"])
    ios(["iPhone or Mac"])
    laptop(["Laptop"])
  end

  subgraph relay["🖥️ Relay container · x86_64, Debian 13"]
    direction LR
    soloist["<b>Spotify Soloist</b><br/>Spotify Connect receiver"]
    fifo["<b>PipeWire</b><br/>fifo sink"]
    snapserver["<b>snapserver 0.31</b><br/>FLAC, 3 s buffer"]
  end

  cloud[("Spotify")]

  subgraph gramofon["📻 Gramofon FON2415 · stock Linux 3.3.8 kernel"]
    direction LR
    snapclient["<b>snapclient 0.31</b>"]
    shairport["<b>shairport-sync 5.8</b><br/>AirPlay 1 receiver"]
    alsa["<b>ALSA</b> hw:0,0<br/>stock ath79-i2s driver"]
    mgmt["<b>Management</b><br/>web page (uhttpd + Lua)<br/>dropbear SSH, keys only<br/>gramofond: LED, button,<br/>NTP, mDNS, rescue AP"]
  end

  subgraph analog["🔊 Analogue"]
    direction LR
    dac["<b>AK4430 DAC</b><br/>3.5 mm line out"]
    amp(["Amplifier"])
  end

  app -- "Spotify Connect" --> soloist
  soloist <-. "HTTPS" .-> cloud
  soloist ==> fifo ==> snapserver
  snapserver == "Snapcast<br/>TCP 1704" ==> snapclient
  snapclient ==> alsa
  ios == "AirPlay<br/>TCP 5000, UDP 6001-6010" ==> shairport
  shairport ==> alsa
  shairport -. "pauses it during<br/>an AirPlay session" .-> snapclient
  alsa ==> dac ==> amp
  laptop -- "HTTP 80, SSH 22" --> mgmt

  classDef client fill:#e7f0fb,stroke:#2f6fb3,stroke-width:1.5px,color:#0b2545
  classDef relaynode fill:#e3f6ea,stroke:#1f8f4e,stroke-width:1.5px,color:#0f3d24
  classDef device fill:#fff1de,stroke:#d9822b,stroke-width:1.5px,color:#4a2a05
  classDef mgmtnode fill:#f5f5f5,stroke:#9a9a9a,stroke-width:1px,color:#333333
  classDef hw fill:#efe6fb,stroke:#7b3fb3,stroke-width:1.5px,color:#2e1450
  classDef spotify fill:#1db954,stroke:#14833b,stroke-width:1.5px,color:#ffffff
  class ios,app,laptop client
  class soloist,fifo,snapserver relaynode
  class shairport,snapclient,alsa device
  class mgmt mgmtnode
  class dac,amp hw
  class cloud spotify
  style clients fill:#f7faff,stroke:#2f6fb3,color:#0b2545
  style relay fill:#f4fbf6,stroke:#1f8f4e,color:#0f3d24
  style gramofon fill:#fffaf2,stroke:#d9822b,color:#4a2a05
  style analog fill:#faf6ff,stroke:#7b3fb3,color:#2e1450
  linkStyle 0,2,3,4,5 stroke:#1db954,stroke-width:3px
  linkStyle 6,7 stroke:#2f6fb3,stroke-width:3px
  linkStyle 9,10 stroke:#7b3fb3,stroke-width:3px
  linkStyle 1,8,11 stroke:#9a9a9a,stroke-width:1.5px
```

Green lines carry Spotify audio, blue lines AirPlay audio, purple the analogue output, and grey lines control and management. AirPlay goes straight from the phone to the Gramofon. Spotify goes through the relay, because Spotify's receiver does not run on MIPS (see [docs/soloist-relay.md](docs/soloist-relay.md)). The phone finds both receivers over mDNS; when the Gramofon or the relay sits on a different VLAN from the phones, the router repeats mDNS and passes the ports shown (see [docs/networking.md](docs/networking.md)). How the design got here is in [docs/development.md](docs/development.md).

## Hardware

| Part | Detail |
| --- | --- |
| SoC | Atheros AR9341 (MIPS 74Kc, 533 MHz, big-endian, **no FPU**), 2.4 GHz 2x2 Wi-Fi |
| RAM / flash | 64 MB DDR2 / 16 MB SPI NOR (Macronix MX25L12835F on the author's unit; some listings say 8 MB) |
| Audio | AKM AK4430 DAC on the SoC's I2S port, 3.5 mm line out |
| Ports | 2x 10/100 Ethernet (WAN `eth0`, LAN `eth1`), one button, one RGB LED |
| Serial | 4-pin row on the solder side (J2), 115200 8N1, 3.3 V; see [Serial console](#serial-console) |
| Stock firmware | Fon "Coccinellidae" 1.2.26 (OpenWrt ar71xx, Linux 3.3.8, uClibc 0.9.33, BusyBox 1.19.4), root shell on the serial console without a password |

## What it installs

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

## Management page

`http://<device>/cgi-bin/manage`, HTTP basic auth (`/etc/httpd.conf`). On a fresh install the device answers on `192.168.10.1` over its own access point and its LAN port; that "rescue" network stays up even when the home Wi-Fi settings are wrong.

- Network changes (home Wi-Fi, wired/Wi-Fi addressing, rescue network) are applied by `net-apply` and **rolled back after 120 s unless you click "Keep these settings"**, so a mistake cannot lock you out.
- CSRF protection is a per-boot token embedded in the page plus a same-host Referer check. This uhttpd does not pass custom request headers to CGI, so a header check does not work.
- Wi-Fi passwords are never sent back to the browser.

### LED

The LED is three on/off GPIO lines, so it cannot be dimmed (and the 100 Hz kernel tick makes software PWM flicker).

| Colour | Meaning |
| --- | --- |
| green | AirPlay is playing |
| off (or a chosen idle colour) | online, idle |
| red | no uplink |
| yellow | a network change is waiting for confirmation |

### Button

Measured from the script's own press timestamp (never the kernel's `SEEN`), so stray events at boot cannot trigger anything.

| Hold | Action |
| --- | --- |
| under 2 s | stop playback (AirPlay restarts and drops the stream) |
| 3 to 8 s | reconnect the network |
| 10 to 20 s | reboot |

Powering on with the button held is the bootloader's own recovery and is untouched.

## Layout

```
build/      build scripts (zig cross-compiler, static musl, soft-float MIPS32r2) and fetch-sources.sh
device/     files as they land on the board (/etc, /opt); build outputs are gitignored
install/    on-board install scripts
tools/      serial console (CH341 over libusb), flash dump helpers, test-tone generator, stream metrics
relay/      Spotify Soloist + snapserver container (Proxmox LXC) and its provisioning
patches/    source patches applied by the build scripts (Snapcast)
player/     small C helpers for the board (mkhash: salted MD5-crypt for the page password)
docs/       networking, the Spotify relay, how this was built, board photos
```

## Build

On macOS with Homebrew: `brew install zig llvm automake gnupg xz cmake boost`.

```sh
build/fetch-sources.sh            # downloads sources, checks pinned SHA-256
build/build-shairport.sh          # alsa-lib, popt, libconfig, mbedtls, FFmpeg, shairport-sync
build/build-dropbear.sh <dropbear-2026.95 tree>
build/build-snapclient.sh         # libFLAC + snapclient (needs build-shairport.sh first; brew boost)
python3 tools/make-tone.py        # device/opt/airplay/share/tone.wav
```

zig 0.17's `mips-linux-musleabi` target gives static soft-float binaries that run on the 2014 kernel. `zig objcopy` cannot strip big-endian ELF; the scripts use `llvm-strip`.

## Install

1. Get a root shell: serial console (see [Serial console](#serial-console)), press Enter.
2. Back up the whole flash first (`tools/flash/`); keep the `art` partition (Wi-Fi calibration).
3. Install SSH (`install/install-ssh.sh`), then copy the `device/` tree and run `install/install-gramofon.sh` on the board (`scp -O`: dropbear has no SFTP).
4. Create `/etc/httpd.conf` with `/cgi-bin/manage:admin:<md5crypt hash>` (`openssl passwd -1`).

## Serial console

The UART is the 4-pin row of through-holes on the solder side, silkscreen J2, next to the flash chip. Count from the square pad:

| Pin | Signal | Connect to the adapter |
| --- | --- | --- |
| 1 (square pad) | VCC, 3.3 V | nothing (the board has its own supply) |
| 2 | GND | GND |
| 3 | RX (board input) | TXD |
| 4 | TX (board output) | RXD, through a 1 to 10 kOhm resistor (4.7 kOhm used), **only after power-on** |

115200 8N1, 3.3 V logic. Use a 3.3 V adapter or a CH341A set to 3.3 V; 5 V on the data lines can damage the SoC.

![Serial header pinout](docs/images/serial-header-pinout.jpg)

![Solder side, serial header marked](docs/images/board-solder-side.jpg)

![Test setup: CH341A with clip leads on the header](docs/images/serial-test-setup.jpg)

The board only boots if the adapter's RXD wire is attached to the TX pin **after** power-on: that pin is a boot strap, and the adapter's pull-up (even through 4.7 kOhm) stops the boot. For the same reason, do not reboot with that wire attached.

A CH341A in UART mode enumerates as USB `1a86:5523`, which macOS binds no driver to. `tools/serial/console_ch341.py` drives it directly through libusb (`uv run --with pyusb tools/serial/console_ch341.py 115200`), logs to `.serial/console.log` and sends whatever is appended to `.serial/tx.txt`; `tools/serial/run.py '<cmd>'` sends one command and prints the reply.

More board photos: [component side](docs/images/board-component-side.jpg), [component side, upper half](docs/images/board-component-side-top.jpg).

## Traps worth knowing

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

## Networks

To run the Gramofon on a different VLAN or subnet from the phones (an IoT network, for example), see [docs/networking.md](docs/networking.md): the mDNS repeater, the ports in each direction and an OPNsense walk-through. For the Spotify relay's flows (container, Gramofon, phones), see [docs/soloist-relay.md](docs/soloist-relay.md#network).

## Roadmap

- **Slim read-only image**: rebuild the squashfs without Fon's unused stack (Python 2.7, GStreamer, GLib, libxml2, mopidy, the old web UI, hotspot), keeping the stock kernel, to free several MB for the writable overlay (about 2.2 MB free now). Needs a reflash of the firmware partition; keep a full flash backup and serial access ready.
- **Cast from the YouTube and YouTube Music apps**: run a YouTube cast receiver on the relay next to Soloist (for example [yt-cast-receiver](https://github.com/patrickkfkan/yt-cast-receiver), the Node.js library behind Volumio's [YouTube Cast Receiver](https://github.com/patrickkfkan/volumio-ytcr) plugin), play the audio of the cast video into the same PipeWire sink, and let Snapcast carry it to the Gramofon. The phone finds the receiver over DIAL (SSDP, UDP 1900 to 239.255.255.250), so across VLANs the router has to repeat SSDP as well as mDNS. It is an unofficial protocol that YouTube changes from time to time, so expect breakage between updates.
- **Current kernel**: a full OpenWrt port needs a device tree and a port of the `ath79-i2s`/`ath79-pcm`/`ak4430` ASoC drivers from the GPL source of the stock kernel.

## Licence

This work is licensed under [CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/) (full text in [LICENSE](LICENSE), summary and exceptions in [NOTICE](NOTICE)). It is source-available, not OSI open source.

- **Allowed:** use, copy, modify and share it for non-commercial purposes.
- **Required:** credit the author, and release adaptations under the same licence.
- **Not allowed without written permission:** commercial use, including selling devices, firmware or services built on it.

Two files derived from third-party code keep their original licence: `device/lib/netifd/dhcp.script` (OpenWrt, GPL-2.0-only) and `patches/snapcast-0.31.0-gramofon.patch` (Snapcast, GPL-3.0-or-later).

## Third-party software

Built from upstream sources (fetched by `build/fetch-sources.sh`, not vendored): shairport-sync (MIT), FFmpeg (LGPL-2.1+), alsa-lib (LGPL-2.1+), mbedtls (Apache-2.0), popt (MIT), libconfig (LGPL-2.1+), dropbear (MIT-style), Snapcast (GPL-3.0+), libFLAC (BSD-3-Clause), Boost headers (BSL-1.0). Distributing the binaries carries those licences' obligations.
