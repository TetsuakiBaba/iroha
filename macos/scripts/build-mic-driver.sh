#!/bin/bash
# いろはの仮想マイク（オーディオ用プラグイン）driver/IrohaMic を .build/IrohaMic.driver に組み立てる。
# make-bundle.sh が .app の Contents/Resources に入れて署名し、設定画面から /Library/Audio/Plug-Ins/HAL に入れる。
#
#   ./scripts/build-mic-driver.sh          組み立てるだけ
#   ./scripts/build-mic-driver.sh --test   組み立てて、インストールせずに動きを確かめる
set -euo pipefail
cd "$(dirname "$0")/.."

SOURCE="driver/IrohaMic"
DRIVER=".build/IrohaMic.driver"
rm -rf "$DRIVER"
mkdir -p "$DRIVER/Contents/MacOS"
cp "$SOURCE/Info.plist" "$DRIVER/Contents/Info.plist"
FLAGS=(-std=gnu11 -O2 -Wall -Wextra -Wno-unused-parameter -Wno-four-char-constants -mmacosx-version-min=14.0)
clang "${FLAGS[@]}" -Werror -arch arm64 -arch x86_64 -bundle -fvisibility=hidden \
  -framework CoreFoundation -framework CoreAudio -o "$DRIVER/Contents/MacOS/IrohaMic" "$SOURCE/IrohaMic.c"

if [ "${1:-}" = "--test" ]; then
  codesign --force --sign - "$DRIVER"
  clang "${FLAGS[@]}" -framework CoreFoundation -framework CoreAudio -o .build/iroha-mic-test "$SOURCE/test.c"
  .build/iroha-mic-test "$DRIVER"
fi
