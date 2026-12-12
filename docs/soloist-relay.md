# Spotify through a Soloist relay

librespot on the Gramofon logs in but cannot play for accounts that Spotify refuses audio keys
to (`error audio key 0 1`). Spotify's own Linux receiver,
[Spotify Soloist](https://developer.spotify.com/documentation/soloist/tutorials/getting-started),
does play for those accounts, but it ships only for x86_64 and ARM, needs glibc 2.38 or later
and PipeWire or PulseAudio, and is closed source, so it cannot run on the Gramofon's MIPS CPU.

The relay runs Soloist on a small x86_64 container and sends its audio to the Gramofon over
AirPlay:

```
phone (Spotify app) --Spotify Connect--> Soloist (container) --PipeWire RAOP sink--> Gramofon
                                                                (AirPlay 1, UDP)     shairport-sync
                                                                                     -> AK4430 -> amplifier
```

The phone sees a Spotify Connect device (named `Beomaster` in the author's setup). The
Gramofon's own librespot receiver was removed after tag `v0.2.0`.

## Files

| File | What it does |
|---|---|
| `relay/proxmox-create-ct.sh` | Creates the container on Proxmox VE: unprivileged Debian 13, 1 vCPU, 512 MB, 4 GB, network settings copied from a container already on the target subnet |
| `relay/provision-ct.sh` | Installs PipeWire from `trixie-backports`, the AirPlay sink, Soloist (downloaded from Spotify's CDN on the container) and the `soloist` user service. Idempotent; re-run it to update Soloist |
| `relay/files/50-raop-gramofon.conf` | PipeWire RAOP sink pointed at the Gramofon by address (no mDNS discovery across VLANs) |
| `relay/files/soloist.service` | systemd user unit for Soloist, reading the API key from `/etc/soloist/soloist.env` |

## Setup

1. Create the container (on the Proxmox host): `bash proxmox-create-ct.sh`.
2. Provision it (from this directory): `./provision-ct.sh root@<container> [ssh options]`.
3. Generate a **Spotify Soloist API key** in the Spotify for Developers dashboard. It is
   personal to the account that generated it. Write it on the container without putting it
   in the chat, shell history or a command line:

   ```
   ssh -t root@<container> 'read -rsp "Soloist API key: " K && printf "SOLOIST_API_KEY=%s\n" "$K" > /etc/soloist/soloist.env && unset K && echo && runuser -u soloist -- env XDG_RUNTIME_DIR=/run/user/$(id -u soloist) systemctl --user restart soloist && sleep 3 && runuser -u soloist -- env XDG_RUNTIME_DIR=/run/user/$(id -u soloist) systemctl --user is-active soloist'
   ```

   The file is `0640 root:soloist`. Soloist takes the key only as `--api-key`, so it is
   visible in the container's own process list; nothing else runs there.
4. In the Spotify app, open the device picker and choose the Soloist device. The first pairing
   uses local discovery (mDNS plus an HTTP call from the phone to the container), so the phone
   must be able to reach it, see below.

## Traps

- **PipeWire 1.4.2 (Debian 13's own) cannot feed shairport-sync.** Its RAOP sink sends ALAC
  frames without the end tag; shairport-sync's FFmpeg ALAC decoder rejects every packet
  (`no end tag found. incomplete packet`, `error -1094995529 during decoding`) and the DAC
  never opens, while the RTSP session reports success. Fixed in PipeWire 1.4.8; the provision
  script installs 1.6.9 from `trixie-backports`. Setting `raop.audio.codec = "PCM"` on 1.4.2
  does not help: it still announced `AppleLossless`.
- **RSA encryption failed on 1.4.2** with OpenSSL 3.5 (`rsa_encrypt: output buffer too small`,
  then a broken pipe after `OPTIONS`). The sink uses `raop.encryption.type = "none"`, which
  the Gramofon accepts (`et=0,1`). Not retested on 1.6.9.
- **Proof of playback is the DAC, not RTSP.** `cat /proc/asound/card0/pcm0p/sub0/status` on the
  Gramofon reads `state: RUNNING` while audio plays; RTSP `200 OK` replies and UDP packets
  arriving prove nothing on their own.
- Soloist exits with code 10 when its build has expired; the unit does not restart it then.
  Re-run `provision-ct.sh` to fetch a newer build.

## Network

When the container, the Gramofon and the phones sit on different VLANs, these flows have to
pass (author's setup: phones on PHONES `192.168.11.0/24`, container on SERVERS
`192.168.20.25`, Gramofon on IOT `192.168.13.112`):

| From | To | Port | Why |
|---|---|---|---|
| Container | Gramofon | TCP 5000 | AirPlay RTSP control |
| Container | Gramofon | UDP 6001-6010 | AirPlay audio, control and timing (pinned in `shairport-sync.conf`) |
| Gramofon | Container | UDP 1024-65535 | timing and control replies to the sender's ports |
| Container | internet | TCP 443 (and 80, 4070) | Spotify |
| Phones | Container | TCP 1024-65535 | pairing from the app (`/zc` getInfo/addUser over HTTP); Soloist picks a new port at every start |
| mDNS repeater | PHONES and SERVERS | UDP 5353 to 224.0.0.251 | the app finds `_spotify-connect._tcp` |

Limit the mDNS rule on the server network to the container's address, as for the Gramofon on
the IoT network. Soloist has no option for its discovery port and chose a different one at
each start (42585, then 58617, on 2.0.0.24), so the phones-to-container rule has to cover the
ephemeral range. Its advertisement is `_spotify-connect._tcp` with `CPath=/zc`; check from a
phone's network with `dns-sd -B _spotify-connect._tcp` and
`curl "http://<container>:<port>/zc?action=getInfo"`.
