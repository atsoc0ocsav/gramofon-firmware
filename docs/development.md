# How this was built

The project ran over three days, 11 to 13 December 2026, on a single unit. The author did the hardware work (photos, chip markings, meter readings, wiring the serial adapter, the network and Wi-Fi changes) and worked with an AI coding agent (Kiro CLI, running Anthropic's Claude Opus 5.5 model) that wrote the build scripts, drove the board over serial and SSH, and ran most of the diagnosis. This page is the order things happened in and why each decision was taken. The short list of traps is in the [README](../README.md#traps-worth-knowing).

## Starting point

The unit had come from an ISP as a Wi-Fi access point. The goal was to feed a Bang & Olufsen Beomaster 4000 amplifier through an existing 3.5 mm to DIN cable, from an iPhone (AirPlay) and from the Spotify app. Fon's cloud is gone and the 2014 Spotify embedded SDK on the stock firmware is the kind Spotify has retired, so nothing on the original firmware was expected to work.

## Reading the board

Photos of both sides and the chip markings gave this parts list:

| Part | Detail |
| --- | --- |
| SoC | Atheros AR9341 (MIPS 74Kc, 533 MHz, big-endian, **no FPU**), 2.4 GHz 2x2 Wi-Fi |
| RAM / flash | 64 MB DDR2 / 16 MB SPI NOR (Macronix MX25L12835F on the author's unit, [datasheet](https://www.mxic.com.tw/Lists/Datasheet/Attachments/9173/MX25L12835F,%203V,%20128Mb,%20v1.7.pdf); some listings say 8 MB) |
| Audio | AKM AK4430 DAC on the SoC's I2S port, 3.5 mm line out |
| Ports | 2x 10/100 Ethernet (WAN `eth0`, LAN `eth1`), one button, one RGB LED |
| Serial | 4-pin row on the solder side (J2), 115200 8N1, 3.3 V; see [Serial console](../README.md#serial-console) in the README |
| Stock firmware | Fon "Coccinellidae" 1.2.26 (OpenWrt ar71xx, Linux 3.3.8, uClibc 0.9.33, BusyBox 1.19.4), root shell on the serial console without a password |

Two findings shaped everything after:

- **The flash is 16 MB** (Macronix MX25L12835F), not the 8 MB in the public device databases, so space was less tight than feared.
- **The audio path is the SoC's I2S port wired straight into an AKM AK4430 DAC**, which is pin-configured and has no control bus. There is no USB audio chip. Mainline Linux and OpenWrt's `ath79` target have no AR934x I2S driver, so a current OpenWrt image would boot but have no sound.

That left two routes: keep Fon's kernel and replace the userland (route A), or port OpenWrt properly, including an I2S DMA driver (route B, weeks of work).

<p align="center"><img src="images/board-component-side.jpg" alt="Component side" width="520"></p>

<p align="center"><img src="images/board-solder-side.jpg" alt="Solder side, with the serial header marked" width="360"></p>

## Getting a console

The 4-pin row on the solder side (silkscreen J2) turned out to be the UART: VCC, GND, RX, TX from the square pad, 115200 8N1 at 3.3 V. The pinout is in the [README](../README.md#serial-console).

The first problem was that the board would not boot with the adapter attached: the LEDs stayed red instead of cycling red, yellow and blue. The TX pin doubles as a boot strap, and the adapter's RXD pull-up held it in the wrong state, even through a 4.7 kOhm resistor. Attaching that wire a second after power-on works, which is why the U-Boot output has never been captured.

The second problem was macOS. A CH341A in UART mode enumerates as `1a86:5523`, and macOS binds no driver to it, so no serial port appears. `tools/serial/console_ch341.py` drives the chip directly over libusb instead, logging the console to a file and sending whatever is appended to another.

<p align="center"><img src="images/serial-test-setup.jpg" alt="Test setup: CH341A with clip leads on the serial header" width="360"></p>

The console gave a passwordless root shell, and the boot log settled the route. The line that mattered was `asoc: ak4430-hifi <-> ath79-i2s mapping ok`: Fon's Linux 3.3.8 kernel already carries a working ASoC I2S driver and an AK4430 codec driver. That code is GPL, but no public copy of the source was found. Route A was chosen: keep the stock kernel and its sound driver, and replace everything above it.

## Backing up the flash

Nothing was written before a full flash backup existed. Reading the chip in circuit with a SOIC-8 clip failed: the programmer's 3.3 V on the flash's VCC pin powers the whole board, the SoC boots and drives the SPI bus itself, and flashrom reads all `0xff`. A dump over the serial line would have taken about 40 minutes, and BusyBox `nc` on the board cannot listen. The partitions were instead streamed over the board's own Wi-Fi through a temporary uhttpd CGI that read `/dev/mtdNro`, and each was checked against an MD5 taken on the board first. The CGI was removed afterwards. The `art` partition holds the Wi-Fi calibration and is the one piece that cannot be recreated.

## A toolchain for a 2014 kernel

The stock userland is uClibc 0.9.33 with GCC 4.6, which nothing current builds against. zig 0.17's `mips-linux-musleabi` target produces fully static, soft-float MIPS32r2 binaries that need nothing from the board's libc and run on Linux 3.3.8. The scripts in `build/` cross-compile everything on a Mac this way. The old kernel set the limits:

- No IPv6 in this build and no `SO_REUSEPORT` (added in Linux 3.9), so software that opens dual-stack sockets or insists on port reuse needed patches.
- UPX-packed binaries crash, because the UPX stubs use `memfd_create` (Linux 3.17).
- The SoC has no FPU, so floating-point code runs emulated and decoders had to be integer builds where one exists.

## AirPlay, SSH and the page

shairport-sync 5.8.2 came first, with FFmpeg cut down to the `alac` and `pcm_s16be` decoders. The PCM accepts only 32-bit samples, so it plays S32 on `hw:0,0`. The stock mDNSResponder has a broken client library and no client socket, so a small `dns-sd` shim turns shairport-sync's registration into the uci service entries the stock responder reads.

Then dropbear 2026.95, static, with password authentication compiled out, and a Lua management page on the stock uhttpd. Network changes on the page roll back after 120 s unless confirmed, because a wrong Wi-Fi setting on a headless box otherwise means opening the case again.

Taking over from Fon's daemons was where most of the time went. Disabling them sent the board into a silent reset loop about a minute after each boot: Fon's `ideafixd` holds `/dev/watchdog` and stops feeding it when its siblings disappear. It also turned out to be Fon's procd stand-in, so the services it used to launch stopped starting. `wdfeed` now feeds the watchdog and `/etc/init.d/web` runs uhttpd itself. A third surprise was in Fon's `rc.common`: `restart()` runs `trap '' TERM` before `start`, so every daemon started by a restart ignores SIGTERM and survives the next `stop`. That one showed up as duplicate mDNS responders announcing the same name with different addresses.

Tag `v0.1.0` is that state: AirPlay, SSH, the page, LED, button, clock and watchdog.

## Spotify, take one: librespot on the board

librespot 0.8.0 (an open-source Spotify Connect receiver) was built for MIPS with a Tremor integer Vorbis decoder, since the SoC has no FPU. It appeared in the Spotify app and logged in, then every track failed with `error audio key 0 1`. Spotify refuses the audio decryption keys to librespot for accounts created after an unstated cutoff, on every librespot version, with no known workaround ([librespot#1649](https://github.com/librespot-org/librespot/issues/1649)). Getting round it would mean circumventing Spotify's DRM, which was not an option. librespot was removed after tag `v0.2.0`, which also freed most of the flash it had taken.

## Spotify, take two: a relay

Spotify's own headless receiver, Soloist, does play for those accounts, but it is closed source and ships only for x86_64 and ARM. It now runs on a small Debian 13 container on the author's home server and relays its audio to the Gramofon. See [soloist-relay.md](soloist-relay.md).

The first relay used AirPlay: PipeWire's RAOP sink sending to the Gramofon's shairport-sync. PipeWire 1.4.2 in Debian 13 omits the ALAC end tag, and the Gramofon rejected every packet, so the container takes PipeWire 1.6.9 from `trixie-backports`. Even then playback was choppy. The receiver asked for about 50 resends a second while only 65 packets had actually gone missing, and needed about 2,700 ppm of clock correction, while the packets the relay sent were evenly timed. The two ends disagreed about time, which points at PipeWire's RAOP sender, and AirPlay 1 over TCP is not an option because shairport-sync refuses it.

The relay moved to [Snapcast](https://github.com/badaix/snapcast): Soloist plays into a PipeWire fifo sink, snapserver encodes it to FLAC and sends it over TCP, and a static snapclient 0.31.0 plays it on the Gramofon. Building snapclient for this target needed a shim for 64-bit atomics that zig does not provide on MIPS32, and a patch to drop the Boost.Process script mixer (broken by Boost 1.92) and OpenSSL. With Snapcast the client stays within a millisecond of the server and corrects about 26 ppm. `tools/stream-metrics.sh` and the page's Music tab report those figures.

## A side effect on the home network

While the AirPlay relay played, smart switches on the same 2.4 GHz network kept dropping out of Home Assistant. The Gramofon was not at fault: playing audio locally, sending the same UDP packet rate, or flooding pings from the board caused no drops. The switches run a fallback script that changes their operating mode after a single 5 s timeout on a check of Home Assistant, and the stream's extra airtime was enough to push that check past 5 s. Each mode change made Home Assistant reload the device. The fix was in the switches' own scripts, not here; it is mentioned because anyone streaming over a busy 2.4 GHz network may meet the same thing.

## Dropouts

Two causes of dropouts were found. Neither was in the audio code.

- **Every DHCP renewal deleted the default route.** The Gramofon kept losing everything beyond its own subnet, and the losses fell exactly 30 minutes apart, which is the lease renewal interval on the author's network. Forcing a renewal reproduced it on the spot: Fon's 2014 netifd removes the kernel route when a renewal re-sends the same lease and never adds it back. `/lib/netifd/dhcp.script` now ignores renewals that change nothing, and `gramofond` still re-adds a missing route within 2 s as a safety net.
- **Snapcast underruns.** When Wi-Fi delivery stalled for longer than the buffer, snapclient ran out of audio and fell into a loop of reopening the ALSA device several times a second, heard as crackle. `/opt/snapcast/bin/snapstats` now watches the client's log, keeps an event log in RAM and restarts the client when the loop starts. The buffer went from 1 s to 3 s, at the cost of play, pause, skip and volume acting about 3 s late.

## Still open

- Whether 3 s of buffer is enough for unnoticeable playback over a long session.
- The U-Boot output and its autoboot prompt, which need a way to attach the serial adapter without holding the boot strap.
- A slimmer read-only image and YouTube casting, both on the [roadmap](../README.md#roadmap).
