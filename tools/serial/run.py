"""Send one shell command to the Gramofon console and print what comes back.

Usage: python3 run.py 'command' [wait_seconds]
Appends the command to tx.txt (picked up by console_ch341.py) and prints the
console.log bytes that arrive after it, until output is idle for 1.5 s or the wait ends.
"""
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
# shared session files live in <repo>/.serial (gitignored); override with GRAMOFON_SERIAL_DIR
SERIAL_DIR = os.environ.get("GRAMOFON_SERIAL_DIR", os.path.join(HERE, "..", "..", ".serial"))
os.makedirs(SERIAL_DIR, exist_ok=True)
LOG = os.path.join(SERIAL_DIR, "console.log")
TX = os.path.join(SERIAL_DIR, "tx.txt")

cmd = sys.argv[1]
wait = float(sys.argv[2]) if len(sys.argv) > 2 else 10
start = os.path.getsize(LOG)
with open(TX, "a") as f:
    f.write(cmd + "\n")
deadline, last_size, last_change = time.time() + wait, start, time.time()
while time.time() < deadline:
    time.sleep(0.3)
    size = os.path.getsize(LOG)
    if size != last_size:
        last_size, last_change = size, time.time()
    elif size > start and time.time() - last_change > 1.5:
        break
with open(LOG, "rb") as f:
    f.seek(start)
    sys.stdout.write(f.read().decode("utf-8", "replace"))
