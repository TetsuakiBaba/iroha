#!/bin/sh
# ボタンを押さずに書き込む: 1200bps で開いて書き込みの状態にし、ドライブに書く。使い方: flash-serial.sh mic|key
HERE=$(cd "$(dirname "$0")" && pwd)
UF2="$HERE/iroha-${1:-}.uf2"
# 自分でビルドしていなければ、作り方のページで配っているものを使う（iroha mic だけ）
[ -f "$UF2" ] || UF2="$HERE/../../docs/assets/mic/iroha-${1:-}.uf2"
[ -f "$UF2" ] || { echo "使い方: $0 mic|key（先に build.sh で作る）" >&2; exit 2; }
ls /dev/cu.usbmodem* >/dev/null 2>&1 || { echo "USB のシリアルが見つからない。USB-C のケーブル（データを送れるもの）でつなぐ" >&2; exit 1; }
echo "書き込むファイル: $UF2"
# 書き込みの合図（1200bps で開く）は、USB のシリアルの口が 2 つあるときにどちらが受けるか決まっていないので、
# ドライブが出るまで口を順に試す（1 つ目だけに送っていて、書き込めていないのに気づかなかった。2026-12-18）
for port in /dev/cu.usbmodem*; do
  python3 - "$port" <<'P'
import os, sys, termios, time
p = sys.argv[1]
fd = os.open(p, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK); a = termios.tcgetattr(fd); a[4] = a[5] = termios.B1200
termios.tcsetattr(fd, termios.TCSANOW, a); time.sleep(1.5)
try: os.close(fd)
except OSError: pass
P
  i=0; while [ $i -lt 8 ]; do
    for v in /Volumes/*; do [ -f "$v/INFO_UF2.TXT" ] && { sleep 1; cp -X "$UF2" "$v/"; echo "ドライブに書いた $?（$port）"; sleep 6; ioreg -p IOUSB -w0 | grep -iE 'iroha|xiao'; exit 0; }; done
    sleep 1; i=$((i+1)); done
done
echo "ドライブが出ない"; ioreg -p IOUSB -w0 | grep -iE 'iroha|xiao'; exit 1
