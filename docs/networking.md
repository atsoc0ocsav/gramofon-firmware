# Running the Gramofon on its own VLAN or subnet

The Gramofon works out of the box when the phones that play to it are on the same layer-2
network. When it sits on a separate VLAN or subnet (an IoT network, say) and the phones are
on another, the router or firewall between them has to carry two things across: service
discovery (mDNS) and the streams themselves. This page lists exactly what, then shows it on
OPNsense as an example.

Placeholders used below:

| Placeholder | Meaning |
| --- | --- |
| `GRAMOFON` | the Gramofon's address on its network; give it a fixed DHCP lease |
| `PHONES` | the network the phones, tablets and computers are on |
| `IOT` | the network the Gramofon is on |
| `ADMIN` | the hosts allowed to open the management page and SSH |

## What crosses the boundary

### 1. Discovery: mDNS

AirPlay and Spotify Connect find speakers with multicast DNS (UDP 5353 to `224.0.0.251`),
which never leaves its own network. Run an **mDNS repeater (reflector)** on the router for
`PHONES` and `IOT`. The Gramofon advertises:

| Service | Type | Port |
| --- | --- | --- |
| AirPlay | `_raop._tcp` | 5000 |
| Spotify Connect | `_spotify-connect._tcp` | 4070 |

A reflector passes every service between the two networks, not only these two. If the
reflector you use supports filtering, limit it to these service types.

### 2. Streams

| Direction | Protocol | Ports | Why |
| --- | --- | --- | --- |
| `PHONES` to `GRAMOFON` | TCP | 5000 | AirPlay control (RTSP) |
| `PHONES` to `GRAMOFON` | UDP | 6001 to 6010 | AirPlay audio, control and timing (pinned in `shairport-sync.conf`) |
| `GRAMOFON` to `PHONES` | UDP | 1024 to 65535 | AirPlay timing requests and resend requests, sent to ports the phone picks per session. A stateful firewall sees these as new flows, so this rule is needed |
| `PHONES` to `GRAMOFON` | TCP | 4070 | Spotify Connect discovery and the first login from the app |
| `GRAMOFON` to internet | TCP | 443, 4070, 80 | Spotify streams from Spotify's servers (access points on 4070/443/80, HTTPS APIs on 443) |
| `GRAMOFON` to router | UDP | 53, 123 | DNS and time (the Gramofon tries its gateway for NTP first) |
| `ADMIN` to `GRAMOFON` | TCP | 80, 22 | management page and SSH; keep these to your own hosts |

Not needed: SSDP (UDP 1900; UPnP/DLNA discovery, which neither AirPlay nor librespot's
Spotify Connect uses, and the Gramofon runs no UPnP service), AirPlay 2 ports (this is an
AirPlay 1 receiver; iPhones fall back to AirPlay 1 on their own), and `GRAMOFON` to `PHONES`
over TCP (DACP remote control, unused here).

Spotify Connect needs the LAN path only to find the speaker and hand it the login. After
that, the app and the Gramofon talk through Spotify's servers. Once the Gramofon has logged
in, it may stay in the app's device list even without mDNS, but that is not guaranteed.

### 3. The Gramofon's own side

Nothing to configure. The Wi-Fi client and the wired port sit in the Gramofon's accepting
firewall zone, and its services listen on all addresses.

## Example: OPNsense

OPNsense filters on the interface where a packet enters, first match wins. Put these rules
above any rule that blocks traffic between the two networks.

1. **Fixed address.** Services > ISC DHCPv4 (or Kea) > `IOT` > add a static mapping for the
   Gramofon's Wi-Fi client MAC (shown under `uci get wireless.wcli.macaddr`), then use that
   address as `GRAMOFON`. Optionally add a host alias `gramofon` under Firewall > Aliases.
2. **mDNS repeater.** System > Firmware > Plugins: install `os-mdns-repeater`. Services >
   mDNS Repeater: enable it, select the `PHONES` and `IOT` interfaces, save.
3. **Let mDNS reach the repeater.** The firewall filters packets as they arrive on an
   interface, before the repeater sees them, so each side needs an inbound pass rule:

    | Interface | Source | Destination | Protocol / port |
    | --- | --- | --- | --- |
    | `PHONES` | `PHONES net` | `224.0.0.251` (single host) | UDP, destination port 5353, source port any |
    | `IOT` | `gramofon` (or `IOT net`) | `224.0.0.251` (single host) | UDP, destination port 5353, source port any |

    Phones send their queries from `PHONES net`, and the Gramofon answers by multicast from its
    own address. Using `gramofon` rather than `IOT net` as the source on the `IOT` side means
    only the Gramofon's announcements are repeated to the phones, so the other IoT devices
    stay invisible from `PHONES`. Leave the source port as any: mDNS clients do not always
    send from 5353. The repeater's own outgoing copies need no rule. Skip a row if a broader
    rule already allows it.
4. **Rules on the `PHONES` interface** (source `PHONES net`, destination `gramofon`):
    - TCP, destination port 5000 (AirPlay)
    - UDP, destination ports 6001 to 6010 (AirPlay)
    - TCP, destination port 4070 (Spotify Connect)
5. **Rules on the `IOT` interface** (source `gramofon`):
    - UDP to `PHONES net`, destination ports 1024 to 65535 (AirPlay timing and resends)
    - TCP to any (internet), destination ports 443, 4070, 80 (Spotify), if `IOT` does not
      already reach the internet
    - UDP to the `IOT` gateway, ports 53 and 123, if not already allowed
6. **Rules for management** on your admin interface: TCP from `ADMIN` to `gramofon`, ports
   80 and 22.

## Checking it

| Check | Expected |
| --- | --- |
| On a Mac on `PHONES`: `dns-sd -B _raop._tcp` | `<id>@Gramofon` appears |
| On a Mac on `PHONES`: `dns-sd -B _spotify-connect._tcp` | `Gramofon` appears |
| `curl http://GRAMOFON:4070/?action=getInfo` from `PHONES` | JSON with `"remoteName"` |
| iPhone on `PHONES`: AirPlay picker | Gramofon listed, plays |
| Android on `PHONES`: Spotify > devices | Gramofon listed, plays |

When AirPlay connects but stays silent, or the sender drops after a few seconds, the
`GRAMOFON` to `PHONES` UDP rule is usually the missing piece: the session sets up over TCP,
then timing never synchronises. The receiver log shows "Sync packet received before we got
a timing packet back" (Music tab > recent log, or `logread | grep shairport`).
