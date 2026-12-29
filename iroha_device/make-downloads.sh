#!/bin/sh
# 作り方のページ（docs/mic-build.html）で配るファイルを docs/assets/mic/ に写す。
# 基板・ケース・ファームウェアのどれかを作り直したら実行し、docs/ の変更と一緒にコミットする。
# ファームウェアのライセンスの文書は、ビルド環境（~/iroha-keyboard-build。README.md の「ビルド環境」）から集める
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=$HERE/../docs/assets/mic
ENVDIR=$HOME/iroha-keyboard-build
UF2=$HERE/firmware/iroha-mic.uf2
# 調べるためのセンサーの記録を入れた版を配らない
if grep -q '^CONFIG_IROHA_POINTER_LOG=y' "$ENVDIR/build-mic/zephyr/.config"; then
  echo "センサーの記録を入れた版です。firmware/build.sh mic -p で作り直してください" >&2; exit 1
fi
cmp -s "$ENVDIR/build-mic/zephyr/zmk.uf2" "$UF2" || { echo "$UF2 が最後のビルドと違います" >&2; exit 1; }

mkdir -p "$OUT"
cp "$HERE/hardware/iroha-mic/pcb/iroha-mic-gerber.zip" "$HERE/hardware/iroha-mic/pcb/iroha-mic.kicad_pcb" "$UF2" "$OUT/"
for part in top bottom; do cp "$HERE/hardware/iroha-mic/case/iroha-mic-$part.stl" "$HERE/hardware/iroha-mic/case/iroha-mic-$part.step" "$OUT/"; done

{
  echo "iroha mic のファームウェア（iroha-mic.uf2）に入っているソフトウェアのライセンス"
  echo
  echo "iroha mic の部分（iroha_device/firmware/）は MIT License、Copyright (c) 2026 Tetsuaki Baba。"
  echo "ほかに次のソフトウェアが入っている。それぞれの条文を下に写す。"
  echo "  ZMK Firmware（MIT）、Zephyr（Apache-2.0）、nrfx（BSD-3-Clause）、Mbed TLS（Apache-2.0）、CMSIS（Apache-2.0）、picolibc（BSD ほか）、"
  echo "  libgcc（GPL-3.0 と GCC Runtime Library Exception）"
  section() { printf '\n\n======== %s ========\n\n' "$1"; }
  section "iroha mic"; cat "$HERE/../LICENSE"
  section "ZMK Firmware (https://github.com/zmkfirmware/zmk)"; cat "$ENVDIR/zmk/LICENSE"
  section "Zephyr (https://github.com/zmkfirmware/zephyr)"; cat "$ENVDIR/zmk/zephyr/LICENSE"
  section "nrfx (https://github.com/NordicSemiconductor/nrfx)"
  sed -n '1,/\*\//p' "$ENVDIR/zmk/modules/hal/nordic/nrfx/nrfx.h"
  section "Mbed TLS (https://github.com/Mbed-TLS/mbedtls)"; cat "$ENVDIR/zmk/modules/crypto/mbedtls/LICENSE"
  section "CMSIS (https://github.com/ARM-software/CMSIS_5)"; cat "$ENVDIR/zmk/modules/hal/cmsis/LICENSE.txt"
  section "picolibc (https://github.com/picolibc/picolibc)"
  cat "$ENVDIR/zephyr-sdk-0.17.0/arm-zephyr-eabi/share/licenses/picolibc/COPYING.picolibc"
} > "$OUT/iroha-mic-firmware-licenses.txt"
if grep -n '/Users/' "$OUT/iroha-mic-firmware-licenses.txt"; then echo "手元のパスが入っている" >&2; exit 1; fi
ls -l "$OUT"
