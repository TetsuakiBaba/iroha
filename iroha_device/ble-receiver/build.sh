#!/bin/sh
# -target を付けないと、この Mac では必要な OS の版が 28.0 になって起動できない
cd "$(dirname "$0")" && swiftc -O -target arm64-apple-macosx14.0 -o BLEReceiver.app/Contents/MacOS/ble-receiver main.swift keytest.swift talk.swift && codesign -s - --force BLEReceiver.app
