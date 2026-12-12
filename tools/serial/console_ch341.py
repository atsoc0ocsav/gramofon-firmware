"""Userspace CH341 UART console (USB 1a86:5523) over libusb, for macOS where
no serial driver binds that ID. Register setup follows Linux drivers/usb/serial/ch341.c.

Logs everything received to console.log and sends anything appended to tx.txt.
Reconnects by itself if the adapter drops off USB (e.g. a glitch when the target is
power-cycled). With SCAN=1 it cycles baud rates until one gives readable text.

Run: [SCAN=1] uv run --with pyusb console_ch341.py [baud]
"""
import os
import sys
import time

import usb.backend.libusb1
import usb.core

HERE = os.path.dirname(os.path.abspath(__file__))
# shared session files live in <repo>/.serial (gitignored); override with GRAMOFON_SERIAL_DIR
SERIAL_DIR = os.environ.get("GRAMOFON_SERIAL_DIR", os.path.join(HERE, "..", "..", ".serial"))
os.makedirs(SERIAL_DIR, exist_ok=True)
LOG = os.path.join(SERIAL_DIR, "console.log")
TX = os.path.join(SERIAL_DIR, "tx.txt")

VID, PID = 0x1A86, 0x5523
REQ_READ_VERSION, REQ_WRITE_REG, REQ_SERIAL_INIT, REQ_MODEM_CTRL = 0x5F, 0x9A, 0xA1, 0xA4
LCR_8N1 = 0x80 | 0x40 | 0x03  # enable RX, enable TX, CS8; no parity, 1 stop bit
CLKRATE = 48_000_000
RATES = [115200, 57600, 38400, 19200, 9600, 230400, 72000, 74880, 250000, 460800]
PRINTABLE = set(range(0x20, 0x7F)) | {9, 10, 13}
BACKEND = usb.backend.libusb1.get_backend(find_library=lambda _: "/opt/homebrew/lib/libusb-1.0.dylib")


def divisor(baud):
    """Return (prescaler, divisor) per ch341_get_divisor (without the fact-2 tweak)."""
    for ps in (3, 2, 1, 0):
        fact = 1 << (12 - 3 * ps)
        div = round(CLKRATE / (fact * baud))
        if 2 <= div <= 256:
            return ps, 256 - div
    raise ValueError(f"unsupported baud {baud}")


class Ch341:
    def __init__(self):
        dev = None
        while dev is None:
            dev = usb.core.find(idVendor=VID, idProduct=PID, backend=BACKEND)
            if dev is None:
                time.sleep(0.2)
        dev.set_configuration()
        self.dev = dev
        self.version = dev.ctrl_transfer(0xC0, REQ_READ_VERSION, 0, 0, 2, 1000)[0]
        self._out(REQ_SERIAL_INIT, 0, 0)
        self._out(REQ_MODEM_CTRL, (~0x60) & 0xFFFF, 0)  # assert DTR and RTS

    def _out(self, req, val, idx):
        self.dev.ctrl_transfer(0x40, req, val, idx, None, 1000)

    def set_baud(self, baud):
        ps, div = divisor(baud)
        idx = (div << 8) | ps | (0x80 if self.version > 0x27 else 0)
        self._out(REQ_WRITE_REG, 0x1312, idx)
        self._out(REQ_WRITE_REG, 0x2518, LCR_8N1)
        return CLKRATE / ((1 << (12 - 3 * ps)) * (256 - div))

    def read(self):
        try:
            return bytes(self.dev.read(0x82, 64, 100))
        except usb.core.USBTimeoutError:
            return b""

    def write(self, data):
        self.dev.write(0x02, data, 1000)


def stamp():
    return time.strftime("%H:%M:%S")


def main():
    baud = int(sys.argv[1]) if len(sys.argv) > 1 else 115200
    scanning = os.environ.get("SCAN") == "1"
    open(LOG, "a").close()
    open(TX, "a").close()
    tx_pos = os.path.getsize(TX)
    print(f"logging to {LOG}", flush=True)
    with open(LOG, "ab", buffering=0) as log:
        r = 0
        while True:
            try:
                port = Ch341()
                if not scanning:
                    actual = port.set_baud(baud)
                log.write(f"\n=== {stamp()} opened CH341 (version 0x{port.version:02x})"
                          f"{' scanning' if scanning else f' at {baud} 8N1 (actual {actual:.0f})'} ===\n".encode())
                while scanning:
                    b = RATES[r % len(RATES)]
                    port.set_baud(b)
                    buf, end = b"", time.time() + 1.5
                    while time.time() < end:
                        buf += port.read()
                    score = sum(c in PRINTABLE for c in buf) / len(buf) if buf else 0
                    log.write(f"\n[{stamp()} scan {b}: {len(buf)} bytes, {score:.0%} printable]\n".encode())
                    if len(buf) >= 40 and score > 0.9:
                        scanning, baud = False, b
                        log.write(f"[locked at {b}]\n".encode())
                    log.write(buf)
                    r += 1
                while True:
                    data = port.read()
                    if data:
                        log.write(data)
                    size = os.path.getsize(TX)
                    if size > tx_pos:
                        with open(TX, "rb") as f:
                            f.seek(tx_pos)
                            payload = f.read()
                        tx_pos = size
                        port.write(payload)
                        log.write(b"\n[TX " + repr(payload).encode() + b"]\n")
                    elif size < tx_pos:
                        tx_pos = size
            except usb.core.USBError as e:
                log.write(f"\n=== {stamp()} adapter lost ({e}); reconnecting ===\n".encode())
                time.sleep(0.2)


if __name__ == "__main__":
    main()
