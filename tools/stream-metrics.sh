#!/bin/bash
# Quality metrics for the Snapcast stream to the Gramofon, sampled for N seconds while it plays.
#
#   tools/stream-metrics.sh [seconds]          (default 60; run it while music is playing)
#
# Environment: RELAY (ssh target of the snapserver host, required), GRAMOFON (ssh target of the
# Gramofon, default "gramofon"), RELAY_SSH_OPTS (extra ssh options for the relay).
#
# For the sample window snapclient is run by hand with its per-second sync statistics on
# (Stats:debug), then the service is started again. Playback continues, with a gap of about
# a second at each end of the window.
set -euo pipefail
SECS=${1:-60}
G=${GRAMOFON:-gramofon}
R=${RELAY:?set RELAY to the ssh target of the snapserver host, e.g. root@relay.example}
read -r -a ROPTS <<<"${RELAY_SSH_OPTS:-}"
GIP=$(ssh "$G" 'ip -4 -o addr show wcli 2>/dev/null | awk "{print \$4}" | cut -d/ -f1')
[ -n "$GIP" ] || { echo "cannot read the Gramofon's Wi-Fi address over ssh ($G)" >&2; exit 1; }

echo "== sampling ${SECS} s (Gramofon $GIP)"
# relay side: TCP state of the client connection, once a second
# shellcheck disable=SC2029 # SECS and GIP are meant to expand here
ssh ${ROPTS[@]+"${ROPTS[@]}"} "$R" "for i in \$(seq 1 $SECS); do ss -tinH state established '( sport = :1704 )' dst $GIP | tr '\n' ' '; echo; sleep 1; done" > /tmp/stream-metrics.ss &
SSPID=$!
# Gramofon side: stop the service, run snapclient with statistics, restore the service
# shellcheck disable=SC2029
ssh "$G" "SECS=$SECS sh -s" > /tmp/stream-metrics.client <<'EOF'
SERVER=$(uci -q get gramofon.main.snapcast_server)
w0=$(iw dev wcli station dump | awk '/tx retries/{r=$3} /tx packets/{p=$3} END{print p, r}')
/etc/init.d/snapclient stop >/dev/null 2>&1
export ALSA_CONFIG_DIR=/opt/airplay/share/alsa
/opt/snapcast/bin/snapclient --host "$SERVER" --port 1704 --soundcard default --hostID gramofon \
	--logsink stderr --logfilter '*:info,Stats:debug' </dev/null >/tmp/sm.log 2>&1 &
P=$!
sleep 2
t0=$(awk '{print $14 + $15}' /proc/$P/stat)
sleep $((SECS - 2))
t1=$(awk '{print $14 + $15}' /proc/$P/stat 2>/dev/null || echo "$t0")
kill $P 2>/dev/null; sleep 1; kill -9 $P 2>/dev/null
/etc/init.d/snapclient start >/dev/null 2>&1
w1=$(iw dev wcli station dump | awk '/tx retries/{r=$3} /tx packets/{p=$3} END{print p, r}')
echo "CPU $(( (t1 - t0) )) $((SECS - 2))"
echo "WIFI $w0 $w1"
cat /tmp/sm.log
rm -f /tmp/sm.log
EOF
wait $SSPID || true

python3 - "$SECS" <<'PY'
import re, statistics, sys
secs = int(sys.argv[1])
log = open('/tmp/stream-metrics.client').read().splitlines()
ss = [l for l in open('/tmp/stream-metrics.ss').read().splitlines() if l.strip()]

fmt = next((l.split('sampleformat: ')[-1] for l in log if 'sampleformat' in l.lower()), None)
codec = next((re.search(r'[Cc]odec[: ]+(\w+)', l).group(1) for l in log if re.search(r'[Cc]odec[: ]+\w+', l)), None)
stats = []
for l in log:
    # age, mini/short/long median offset (0.1 ms units), buffer size, DAC delay (ms), frames corrected
    m = re.search(r'Chunk: (-?\d+)\t(-?\d+)\t(-?\d+)\t(-?\d+)\t(\d+)\t([\d.]+)(?:ms)?\t(-?\d+)', l)
    if m: stats.append([float(x) for x in m.groups()])
hard = [l for l in log if re.search(r'abs\(|->full\(\)', l)]
xruns = [l for l in log if 'XRUN' in l]
cpu = next((l.split() for l in log if l.startswith('CPU ')), None)
wifi = next((l.split() for l in log if l.startswith('WIFI ')), None)

print("== stream")
print("  format: %s, codec: %s" % (fmt or "?", codec or "?"))
print("== playback sync (client, %d one-second samples)" % len(stats))
if stats:
    age = [s[0] / 10 for s in stats]           # ms, + = late
    short = [s[2] / 10 for s in stats]
    delta = [s[6] for s in stats]             # frames inserted (+) or dropped (-) per second
    print("  offset from the exact play time: median %.2f ms, 95th pct |offset| %.2f ms, max %.2f ms"
          % (statistics.median(age), sorted(abs(a) for a in age)[int(0.95 * (len(age) - 1))], max(abs(a) for a in age)))
    print("  soft corrections: %d frames over the window (%.0f ppm of 44.1 kHz)"
          % (sum(abs(d) for d in delta), 1e6 * sum(abs(d) for d in delta) / (44100 * len(delta))))
    print("  DAC buffer: median %.0f ms" % statistics.median(s[5] for s in stats))
else:
    print("  no statistics (nothing playing?)")
print("  hard syncs (audible skips): %d%s" % (len(hard), "".join("\n    " + h.split("] ", 1)[-1][:90] for h in hard)))
print("  ALSA underruns (XRUN): %d" % len(xruns))
if cpu:
    ticks, span = int(cpu[1]), int(cpu[2])
    print("== Gramofon\n  snapclient CPU: %.1f %%" % (100.0 * ticks / 100 / max(span, 1)))
if wifi and len(wifi) == 5:
    p0, r0, p1, r1 = map(int, wifi[1:])
    dp, dr = p1 - p0, r1 - r0
    print("  Wi-Fi tx (acks, requests): %d packets, %d retries (%.1f %%)" % (dp, dr, 100.0 * dr / max(dp, 1)))
print("== network (relay -> Gramofon, TCP)")
def num(pat, l, cast=float):
    m = re.search(pat, l); return cast(m.group(1)) if m else None
# the window replaces the service's connection with a new one: keep the busiest client port
import collections
byport = collections.defaultdict(list)
for l in ss:
    for part in re.split(r'(?=\d+\s+\d+\s+[\d.]+:1704 )', l):
        m = re.search(r':1704 [\d.]+:(\d+)', part)
        if m: byport[m.group(1)].append(part)
ss = max(byport.values(), key=len) if byport else []
rtt = [num(r'rtt:([\d.]+)/', l) for l in ss]; rtt = [x for x in rtt if x is not None]
acked = [num(r'bytes_acked:(\d+)', l, int) for l in ss]; acked = [x for x in acked if x is not None]
retr = [num(r'retrans:\d+/(\d+)', l, int) for l in ss]; retr = [x for x in retr if x is not None]
if len(acked) > 1:
    kbps = 8 * (acked[-1] - acked[0]) / 1000 / (len(acked) - 1)
    print("  bitrate on air: %.0f kbit/s (PCM would be 1411)" % kbps)
if rtt:
    print("  RTT: median %.1f ms, max %.1f ms" % (statistics.median(rtt), max(rtt)))
if retr:
    print("  TCP retransmissions in window: %d" % (retr[-1] - retr[0]))
if not ss:
    print("  no connection seen (is the client connected?)")
PY
