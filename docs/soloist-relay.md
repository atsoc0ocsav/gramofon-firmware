# Spotify through a Soloist relay

librespot on the Gramofon logs in but cannot play for accounts that Spotify refuses audio keys to (`error audio key 0 1`). Spotify's own Linux receiver, [Spotify Soloist](https://developer.spotify.com/documentation/soloist/tutorials/getting-started), does play for those accounts, but it ships only for x86_64 and ARM, needs glibc 2.38 or later and PipeWire or PulseAudio, and is closed source, so it cannot run on the Gramofon's MIPS CPU.

The relay runs Soloist on a small x86_64 container and sends its audio to the Gramofon with [Snapcast](https://github.com/badaix/snapcast) (FLAC over TCP):

```mermaid
flowchart TB
  accTitle: Soloist relay
  accDescr: The Spotify app controls Soloist on the relay container. Soloist fetches the audio from Spotify and plays it into a PipeWire fifo sink. snapserver reads the fifo, encodes FLAC and streams it over TCP 1704 to snapclient on the Gramofon, which plays it through the DAC to the amplifier. A PipeWire AirPlay sink to shairport-sync is kept as a fallback.

  app(["📱 Spotify app"])
  cloud[("Spotify")]

  subgraph relay["🖥️ Relay container · x86_64, Debian 13"]
    direction TB
    soloist["<b>Spotify Soloist</b><br/>user service <code>soloist</code>"]
    fifo["<b>PipeWire sink</b><br/><code>snapcast_fifo</code><br/>44.1 kHz S16 stereo"]
    raop["<b>PipeWire sink</b><br/><code>raop_sink.gramofon</code><br/>fallback, unused"]
    snapserver["<b>snapserver 0.31</b><br/>reads <code>/var/lib/snapfifo/spotify</code><br/>FLAC, 3 s buffer"]
    soloist ==> fifo ==> snapserver
    soloist -.-> raop
  end

  subgraph gramofon["📻 Gramofon"]
    direction TB
    snapclient["<b>snapclient 0.31</b>"]
    shairport["<b>shairport-sync</b>"]
    alsa["<b>ALSA</b> hw:0,0"]
    snapclient ==> alsa
    shairport -.-> alsa
  end

  dac["<b>AK4430 DAC</b><br/>3.5 mm line out"]
  amp(["🔊 Amplifier"])

  app -- "discovery: mDNS<br/>pairing: HTTP /zc" --> soloist
  app <-. "playback control" .-> cloud
  soloist <-- "audio and control<br/>HTTPS" --> cloud
  snapserver == "TCP 1704" ==> snapclient
  raop -. "AirPlay" .-> shairport
  alsa ==> dac ==> amp

  classDef client fill:#e7f0fb,stroke:#2f6fb3,stroke-width:1.5px,color:#0b2545
  classDef relaynode fill:#e3f6ea,stroke:#1f8f4e,stroke-width:1.5px,color:#0f3d24
  classDef device fill:#fff1de,stroke:#d9822b,stroke-width:1.5px,color:#4a2a05
  classDef idle fill:#f5f5f5,stroke:#9a9a9a,stroke-width:1px,stroke-dasharray:4 3,color:#555555
  classDef hw fill:#efe6fb,stroke:#7b3fb3,stroke-width:1.5px,color:#2e1450
  classDef spotify fill:#1db954,stroke:#14833b,stroke-width:1.5px,color:#ffffff
  class app client
  class soloist,fifo,snapserver relaynode
  class snapclient,alsa device
  class raop,shairport idle
  class dac,amp hw
  class cloud spotify
  style relay fill:#f4fbf6,stroke:#1f8f4e,color:#0f3d24
  style gramofon fill:#fffaf2,stroke:#d9822b,color:#4a2a05
  linkStyle 0,1,3,8 stroke:#1db954,stroke-width:3px
  linkStyle 2,4,9 stroke:#9a9a9a,stroke-width:1.5px
  linkStyle 5,7 stroke:#1db954,stroke-width:1.5px
  linkStyle 6 stroke:#9a9a9a,stroke-width:1.5px
  linkStyle 10,11 stroke:#7b3fb3,stroke-width:3px
```

Green lines carry the Spotify audio, grey dashed ones the unused AirPlay fallback.

The first version relayed over AirPlay (PipeWire's RAOP sink to shairport-sync). It played, but choppily, and while it played Shellys on the same Wi-Fi dropped out of Home Assistant; see [Why not AirPlay](#why-not-airplay). The RAOP sink is still configured on the container as a fallback (`raop_sink.gramofon`). The Gramofon's own AirPlay receiver stays for iPhones and Macs; it takes the DAC from snapclient for the length of a session.

The phone sees a Spotify Connect device (named `Beomaster` in the author's setup). The Gramofon's own librespot receiver was removed after tag `v0.2.0`.

## Files

| File | What it does |
|---|---|
| `relay/proxmox-create-ct.sh` | Creates the container on Proxmox VE: unprivileged Debian 13, 1 vCPU, 512 MB, 4 GB, network settings copied from a container already on the target subnet |
| `relay/provision-ct.sh` | Installs PipeWire from `trixie-backports`, snapserver, the fifo and AirPlay sinks, Soloist (downloaded from Spotify's CDN on the container) and the `soloist` user service. Idempotent; re-run it to update Soloist |
| `relay/files/60-snapcast-fifo.conf` | PipeWire sink `snapcast_fifo` that writes 44.1 kHz S16 stereo into `/var/lib/snapfifo/spotify` |
| `relay/files/snapserver.conf` | snapserver: that fifo as source `Spotify`, FLAC, 3 s buffer (1 s was not enough to ride out stalls on the Gramofon's Wi-Fi; the cost is that play, pause, skip and volume take effect about 3 s later); only TCP 1704 faces the network (JSON-RPC on loopback, web UI off) |
| `relay/files/50-raop-gramofon.conf` | Fallback: PipeWire RAOP sink pointed at the Gramofon by address (no mDNS discovery across VLANs) |
| `build/build-snapclient.sh` | Static MIPS snapclient 0.31.0 for the Gramofon (libFLAC, ALSA; patched to drop OpenSSL and the script mixer) |
| `device/etc/init.d/snapclient` | Runs it on the Gramofon when `gramofon.main.snapcast_server` is set |
| `relay/files/soloist.service` | systemd user unit for Soloist, reading the API key from `/etc/soloist/soloist.env` |
| `relay/files/soloist-set-key` | Prompts for the Soloist API key without echoing it, saves it to `/etc/soloist/soloist.env` and restarts Soloist (installed as `/usr/local/sbin/soloist-set-key`) |

## Setup

1. Create the container (on the Proxmox host): `CT_IP=<address> CT_GW=<gateway> SSH_KEY_FILE=<your .pub> bash proxmox-create-ct.sh`.
2. Provision it (from this directory): `GRAMOFON=<gramofon address> ./provision-ct.sh root@<container> [ssh options]`.
3. Give Soloist its API key:
    1. Generate a **Spotify Soloist API key** in the Spotify for Developers dashboard. It belongs to the account that generated it.
    2. Run the helper on the container: `ssh -t root@<container> soloist-set-key` (`-t` gives it a terminal to prompt in).
    3. Paste the key at the prompt and press Enter. The prompt does not echo it, so it never appears on screen, in a shell history or in a command line.

    `soloist-set-key` (installed by `provision-ct.sh`, source in `relay/files/soloist-set-key`) saves the key to `/etc/soloist/soloist.env` (owner root, group `soloist`, mode 0640), restarts Soloist and reports whether it came back up. Run it the same way to replace the key later.

    Soloist only accepts the key as a command-line option (`--api-key`), so it is visible in the container's own process list. Do not paste the output of `ps` or `top` from the container anywhere.
4. In the Spotify app, open the device picker and choose the Soloist device. The first pairing uses local discovery (mDNS plus an HTTP call from the phone to the container), so the phone must be able to reach it, see below.

## Stream quality

`tools/stream-metrics.sh [seconds]` samples both ends while something plays and prints: the stream format and codec; the client's offset from the exact play time (median, 95th percentile, maximum), soft corrections in ppm, hard syncs (each is a short audible skip) and ALSA underruns; snapclient's CPU and the Gramofon's Wi-Fi retry rate; and the TCP bitrate, RTT and retransmissions seen by snapserver. Pass the relay's ssh options in `RELAY_SSH_OPTS`.

## Why not AirPlay

Measured on 2026-12-12 with PipeWire 1.6.9's RAOP sink feeding shairport-sync 5.8.2:

- **Choppy sound.** Over a 3-minute stream the receiver applied about 2,700 ppm of sync correction with a sync window near 200 ms, and sent 9,365 resend requests (about 50 per second) for only 65 missing packets. The sender's packets themselves were regular (sequence and timestamp steps of 1 and 352, 7-9 ms apart), so the two ends disagreed about time.
- **Shellys dropping out of Home Assistant.** The extra airtime made the Shellys' HTTPS health check of Home Assistant exceed its 5 s timeout; their fallback script then changed mode and Home Assistant reloaded them. Plain UDP at the same packet rate, local playback and a failed RTSP session did not cause it.
- `raop.transport = "tcp"` is not an alternative: shairport-sync rejects it at SETUP.

Snapcast does its own clock sync and buffering over one TCP connection, so there are no resend storms, and FLAC halves the bytes on air compared with PCM.

## Traps

- **PipeWire 1.4.2 (Debian 13's own) cannot feed shairport-sync.** Its RAOP sink sends ALAC frames without the end tag; shairport-sync's FFmpeg ALAC decoder rejects every packet (`no end tag found. incomplete packet`, `error -1094995529 during decoding`) and the DAC never opens, while the RTSP session reports success. Fixed in PipeWire 1.4.8; the provision script installs 1.6.9 from `trixie-backports`. Setting `raop.audio.codec = "PCM"` on 1.4.2 does not help: it still announced `AppleLossless`.
- **RSA encryption failed on 1.4.2** with OpenSSL 3.5 (`rsa_encrypt: output buffer too small`, then a broken pipe after `OPTIONS`). The sink uses `raop.encryption.type = "none"`, which the Gramofon accepts (`et=0,1`). Not retested on 1.6.9.
- **Proof of playback is the DAC, not RTSP.** `cat /proc/asound/card0/pcm0p/sub0/status` on the Gramofon reads `state: RUNNING` while audio plays; RTSP `200 OK` replies and UDP packets arriving prove nothing on their own.
- Soloist exits with code 10 when its build has expired; the unit does not restart it then. Re-run `provision-ct.sh` to fetch a newer build.

## Network

When the container, the Gramofon and the phones sit on different VLANs, these flows have to pass (the author runs the phones, the container and the Gramofon on three separate VLANs):

| From | To | Port | Why |
|---|---|---|---|
| Gramofon | Container | TCP 1704 | Snapcast stream (the client connects to the server) |
| Container | Gramofon | TCP 5000, UDP 6001-6010 | only for the AirPlay fallback sink |
| Gramofon | Container | UDP 1024-65535 | only for the AirPlay fallback sink (timing and control replies) |
| Container | internet | TCP 443 (and 80, 4070) | Spotify |
| Phones | Container | TCP 1024-65535 | pairing from the app (`/zc` getInfo/addUser over HTTP); Soloist picks a new port at every start |
| mDNS repeater | phones' and container's networks | UDP 5353 to 224.0.0.251 | the app finds `_spotify-connect._tcp` |

Limit the mDNS rule on the server network to the container's address, as for the Gramofon on the IoT network. Soloist has no option for its discovery port and chose a different one at each start (42585, then 58617, on 2.0.0.24), so the phones-to-container rule has to cover the ephemeral range. Its advertisement is `_spotify-connect._tcp` with `CPath=/zc`; check from a phone's network with `dns-sd -B _spotify-connect._tcp` and `curl "http://<container>:<port>/zc?action=getInfo"`.
