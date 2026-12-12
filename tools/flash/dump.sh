#!/bin/sh
# Probe, then read the Gramofon SPI flash twice and compare. Run with sudo.
cd "$(dirname "$0")" || exit 1
flashrom -p ch341a_spi || { echo "PROBE FAILED"; exit 1; }
echo "--- probe OK; if several chip names were listed above, re-run with: sudo ./dump.sh <exact name>"
C=${1:+-c "$1"}
flashrom -p ch341a_spi $C -r stock-read1.bin || exit 1
flashrom -p ch341a_spi $C -r stock-read2.bin || exit 1
chown "${SUDO_USER:-$USER}" stock-read*.bin
shasum -a 256 stock-read1.bin stock-read2.bin
cmp -s stock-read1.bin stock-read2.bin && echo "READS MATCH" || echo "READS DIFFER"
