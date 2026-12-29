#!/bin/sh
# 使い方: trial.sh <名前> <受信プログラムの引数>… 。ログを取りながら受信プログラムを動かす
D=$(cd "$(dirname "$0")/../ble-receiver" && pwd); cd ~/iroha-keyboard-build; n=$1; shift
python3 serlog.py ${LOGSEC:-45} > log-$n.txt 2>&1 & L=$!
sleep 4; rm -f $D/results/$n.txt $D/results/$n.err
perl -e 'alarm shift; exec @ARGV' ${MAXSEC:-60} open -W --stdout $D/results/$n.txt --stderr $D/results/$n.err $D/BLEReceiver.app --args "$@"
cat $D/results/$n.txt $D/results/$n.err; wait $L
echo "--- XIAO のログ"; sed 's/\x1b\[[0-9;]*m//g' log-$n.txt | grep -vE 'bvd|usb_get_conn|battery' | grep -A400 -m1 -E 'Connected' | head -${LINES_MAX:-50}
