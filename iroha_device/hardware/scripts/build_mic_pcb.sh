#!/bin/sh
# iroha mic の基板を作り直し、DRC をかけて製造用のファイルを書き出す
set -e
cd "$(dirname "$0")/.."
PY=/Applications/KiCad/KiCad.app/Contents/Frameworks/Python.framework/Versions/3.9/bin/python3
KC=/Applications/KiCad/KiCad.app/Contents/MacOS/kicad-cli
P=iroha-mic/pcb/iroha-mic.kicad_pcb
$PY scripts/make_mic_pcb.py 2>&1 | grep -v "wxApp\|memory leak" || true
$KC pcb drc --refill-zones --save-board --severity-all --format report -o iroha-mic/pcb/drc-report.txt $P >/dev/null
grep -E "^\[|Found" iroha-mic/pcb/drc-report.txt | sort | uniq -c | sort -rn
rm -rf iroha-mic/pcb/gerber iroha-mic/pcb/iroha-mic-gerber.zip
mkdir -p iroha-mic/pcb/gerber
$KC pcb export gerbers --layers F.Cu,B.Cu,F.Mask,B.Mask,F.SilkS,B.SilkS,F.Paste,B.Paste,Edge.Cuts -o iroha-mic/pcb/gerber/ $P >/dev/null
$KC pcb export drill --format excellon --excellon-separate-th -o iroha-mic/pcb/gerber/ $P >/dev/null
(cd iroha-mic/pcb/gerber && zip -q ../iroha-mic-gerber.zip *)
echo "iroha-mic/pcb/iroha-mic-gerber.zip"
