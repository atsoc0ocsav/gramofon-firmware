#!/bin/sh
# Pull each flash partition from the Gramofon's temporary /cgi-bin/mtd CGI, check it
# against the md5 computed on the board over serial, and assemble the full 16 MB image.
cd "$(dirname "$0")" || exit 1
mkdir -p dump
ok=1
for spec in "0 u-boot 2484fb4db71cf80f4337f7d1fdbaff49" \
            "1 firmware 7ba1e774f37ba90edcb1320b21cf6012" \
            "4 fon_data 55b7b73ff9a7e8d24047363428e17e17" \
            "5 art 866693136dcb8180a8b8d5ee99a8a907"; do
  set -- $spec
  out="dump/mtd$1-$2.bin"
  curl -sS --max-time 300 -o "$out" "http://192.168.10.1/cgi-bin/mtd?$1" || { echo "FETCH FAILED mtd$1"; ok=0; continue; }
  got=$(md5 -q "$out")
  if [ "$got" = "$3" ]; then echo "OK   mtd$1 $2 $(stat -f %z "$out") bytes"; else echo "BAD  mtd$1 $2 got $got want $3"; ok=0; fi
done
if [ "$ok" = 1 ]; then
  cat dump/mtd0-u-boot.bin dump/mtd1-firmware.bin dump/mtd4-fon_data.bin dump/mtd5-art.bin > dump/full-16m.bin
  echo "FULL $(stat -f %z dump/full-16m.bin) bytes, sha256 $(shasum -a 256 dump/full-16m.bin | cut -d' ' -f1)"
fi
