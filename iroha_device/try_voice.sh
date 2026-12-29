#!/bin/zsh
# キーボード（XIAO）の内蔵マイクで話した声を、いろはと同じ音声認識にかける。
# 使い方: ./try_voice.sh [文の数（既定 5）] [1 文の秒数（既定 6）]
# 文を読み上げる。青い LED が点いている間だけ録音する。結果は voice-results/<日時>/ に残る（この Mac の中だけ）
cd "${0:A:h}"
N=${1:-5}; SEC=${2:-6}
CLI=../../macos/.build/release/iroha-cli
OUT=$PWD/voice-results/$(date +%Y%m%d-%H%M%S); mkdir -p $OUT
i=0
head -$N sentences.txt | while read -r line; do
  i=$((i+1)); w=$OUT/$(printf %02d $i).wav
  print "\n[$i/$N] 次の文を読んでください:\n    $line"
  print -n "Return を押すと録音します（青い LED が点いてから話す・$SEC 秒）"
  read -r _ </dev/tty
  open -W --stdout ${w%.wav}.txt --stderr ${w%.wav}.err ble-receiver/BLEReceiver.app --args mic $SEC $w
  if [[ ! -s $w ]]; then print "録音できませんでした: $(tail -1 ${w%.wav}.txt)"; continue; fi
  print "    $(grep -E '届いた' ${w%.wav}.txt | sed 's/^\[[0-9.]*\] *//')"
  print "    $(grep -E '実効値' ${w%.wav}.txt | sed 's/^\[[0-9.]*\] *//')"
  python3 pad_audio.py --one $w ${w%.wav}.pad.wav
  $CLI voice ${w%.wav}.pad.wav 2>/dev/null > ${w%.wav}.result
  r=$(sed -n 's/^ *認識 *: *//p' ${w%.wav}.result)
  print "    認識: ${r:-（何も認識されなかった）}"
  print -r -- "$line	$r" >> $OUT/summary.tsv
done
python3 - $OUT/summary.tsv <<'P'
import sys, re, os, unicodedata
if not os.path.exists(sys.argv[1]): sys.exit()
n = lambda s: re.sub(r'[\s、。，．,.！？!?「」]', '', unicodedata.normalize('NFKC', s))
e = t = 0
for l in open(sys.argv[1], encoding='utf-8'):
    a, b = (n(x) for x in (l.rstrip('\n') + '\t').split('\t')[:2])
    d = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        p, d[0] = d[0], i
        for j, y in enumerate(b, 1): p, d[j] = d[j], min(d[j] + 1, d[j-1] + 1, p + (x != y))
    e += d[-1]; t += len(a)
print(f'\n文字の誤り {e} / {t}（{100*e/max(t,1):.1f}%、句読点と空白を除く）\n記録: {os.path.dirname(sys.argv[1])}')
P
