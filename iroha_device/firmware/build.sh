#!/bin/sh
# 検証用のファームウェアをビルドする。ビルド環境は ~/iroha-keyboard-build（README.md 参照）。
# 使い方: build.sh mic|key [west build の引数…]。mic と key はファームウェアが同じで、機器の名前と種類だけが違う
# ビルドの設定を足すときは CMAKE_EXTRA="-DCONFIG_…=y" build.sh mic -p
set -e
KIND=${1:-}
case "$KIND" in mic|key) shift ;; *) echo "使い方: $0 mic|key [-p]" >&2; exit 2 ;; esac
UPPER=$(echo "$KIND" | tr a-z A-Z)
# iroha mic は専用のシールド（声と Enter の 2 つ）。iroha key の基板ができるまでは、key はブレッドボードの iroha_probe で作る
[ "$KIND" = mic ] && SHIELD=iroha_mic || SHIELD=iroha_probe
HERE=$(cd "$(dirname "$0")" && pwd)
ENVDIR=$HOME/iroha-keyboard-build
export PATH=$ENVDIR/.venv/bin:$PATH ZEPHYR_TOOLCHAIN_VARIANT=zephyr ZEPHYR_SDK_INSTALL_DIR=$ENVDIR/zephyr-sdk-0.17.0
cd "$ENVDIR/zmk/app"
west build -d "$ENVDIR/build-$KIND" -b xiao_ble//zmk -S zmk-usb-logging "$@" -- \
  -DSHIELD=$SHIELD -DZMK_EXTRA_MODULES="$HERE" -DCONFIG_IROHA_$UPPER=y $CMAKE_EXTRA
cp "$ENVDIR/build-$KIND/zephyr/zmk.uf2" "$HERE/iroha-$KIND.uf2"
ls -la "$HERE/iroha-$KIND.uf2"
