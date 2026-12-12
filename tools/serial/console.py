"""Serial console logger for the Gramofon UART.

Logs everything received to console.log (raw bytes, flushed per read) and sends
anything appended to tx.txt, so an agent and a human can share one port:
the human watches `tail -f console.log`, either side appends to tx.txt.

Run: uv run --with pyserial console.py [/dev/cu.xxx] [baud]
"""
import glob
import os
import sys
import time

import serial

HERE = os.path.dirname(os.path.abspath(__file__))
# shared session files live in <repo>/.serial (gitignored); override with GRAMOFON_SERIAL_DIR
SERIAL_DIR = os.environ.get("GRAMOFON_SERIAL_DIR", os.path.join(HERE, "..", "..", ".serial"))
os.makedirs(SERIAL_DIR, exist_ok=True)
LOG = os.path.join(SERIAL_DIR, "console.log")
TX = os.path.join(SERIAL_DIR, "tx.txt")


def find_port():
    for pat in ("/dev/cu.wchusbserial*", "/dev/cu.usbserial*", "/dev/cu.usbmodem*"):
        hits = sorted(glob.glob(pat))
        if hits:
            return hits[0]
    return None


def main():
    port = sys.argv[1] if len(sys.argv) > 1 else None
    baud = int(sys.argv[2]) if len(sys.argv) > 2 else 115200
    open(LOG, "a").close()  # exists from the start, so `tail -f` works while waiting
    while port is None:
        port = find_port()
        if port is None:
            print("waiting for a USB serial device...", flush=True)
            time.sleep(2)
    open(TX, "a").close()
    tx_pos = os.path.getsize(TX)
    ser = serial.Serial(port, baud, bytesize=8, parity="N", stopbits=1, timeout=0.1)
    with open(LOG, "ab", buffering=0) as log:
        log.write(f"\n=== opened {port} at {baud} 8N1, {time.strftime('%Y-%m-%d %H:%M:%S')} ===\n".encode())
        print(f"logging {port} at {baud} to {LOG}", flush=True)
        while True:
            data = ser.read(4096)
            if data:
                log.write(data)
            size = os.path.getsize(TX)
            if size > tx_pos:
                with open(TX, "rb") as f:
                    f.seek(tx_pos)
                    out = f.read()
                tx_pos = size
                ser.write(out)
                log.write(b"\n[TX " + repr(out).encode() + b"]\n")
            elif size < tx_pos:
                tx_pos = size


if __name__ == "__main__":
    main()
