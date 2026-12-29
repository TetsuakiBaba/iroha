#!/bin/zsh
# キーボード（XIAO）の D0 につないだスイッチを押している間だけ話す。離すと、いろはと同じ音声認識の結果を出す。
# 使い方: ./talk.sh [回数（既定 10）]。途中でやめるときは Ctrl+C。音声は voice-results/ に残る（この Mac の中だけ）
cd "${0:A:h}"
N=${1:-10}
CLI=../../macos/.build/release/iroha-cli
APP=$PWD/ble-receiver/BLEReceiver.app
OUT=$PWD/voice-results/talk-$(date +%Y%m%d-%H%M%S); mkdir -p $OUT
open -n -W --stdout $OUT/receiver.txt --stderr $OUT/receiver.err $APP --args talk $N $OUT &
job=$!
finish() {
  pkill -f "ble-receiver talk $N $OUT"   # この試験で起動したものだけを止める
  # 声のキー（F13）は前面のこのウィンドウにも届くので、たまった文字を捨てて表示を戻す
  while read -t 0 -k 1 _; do :; done
  stty echo
}
trap 'finish; exit' INT TERM
trap finish EXIT
stty -echo
for i in {1..100}; do grep -q 待っている $OUT/receiver.txt 2>/dev/null && break; kill -0 $job 2>/dev/null || break; sleep 0.1; done
if ! grep -q 待っている $OUT/receiver.txt 2>/dev/null; then print "始められませんでした: $(tail -1 $OUT/receiver.txt 2>/dev/null)"; exit 1; fi
print "スイッチを押している間だけ話してください（青い LED が点きます）。$N 回で終わります。やめるときは Ctrl+C"
for n in {1..$N}; do
  w=$OUT/$(printf %02d $n)
  while [[ ! -s $w.wav ]]; do kill -0 $job 2>/dev/null || { [[ -s $w.wav ]] && break; print "受信が終わりました: $(tail -1 $OUT/receiver.txt)"; exit 1; }; sleep 0.05; done
  python3 pad_audio.py --one $w.wav $w.pad.wav
  $CLI voice $w.pad.wav 2>/dev/null > $w.result
  print "\n[$n] $(grep "発話 $n:" $OUT/receiver.txt | sed 's/^.*発話 [0-9]*: //')"
  print "    認識  : $(sed -n 's/^ *認識 *: *//p' $w.result)"
  print "    いろは: $(sed -n 's/^ *iroha *: *//p' $w.result)"
done
