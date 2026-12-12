#!/usr/bin/env python3
"""Write the 3 s, 440 Hz, -30 dBFS stereo test tone used by the page's "Test tone" button."""
import math
import struct
import sys
import wave

out = sys.argv[1] if len(sys.argv) > 1 else "device/opt/airplay/share/tone.wav"
sr, secs, dbfs = 44100, 3, -30
amp = int(32767 * 10 ** (dbfs / 20))
with wave.open(out, "wb") as w:
    w.setnchannels(2)
    w.setsampwidth(2)
    w.setframerate(sr)
    w.writeframes(b"".join(
        struct.pack("<hh", s, s)
        for s in (int(amp * math.sin(2 * math.pi * 440 * n / sr)) for n in range(sr * secs))))
print(out)
