#!/bin/sh
# Builds a universal (Apple silicon + Intel) build/KeyCat.app at the repo root. Usage: sh mac/build.sh
# macOS 13 is the floor: the x86_64 Swift compatibility libraries are not shipped for 12.
set -eu
cd "$(dirname "$0")/.."
APP=build/KeyCat.app
rm -rf "$APP" build/arch
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/web" build/arch
for arch in arm64 x86_64; do
    xcrun swiftc -O -swift-version 5 -target "$arch-apple-macosx13.0" \
        -framework Cocoa -framework WebKit -framework IOKit -framework CoreAudio -framework Carbon -lsqlite3 -o "build/arch/KeyCat-$arch" mac/*.swift
done
lipo -create build/arch/KeyCat-arm64 build/arch/KeyCat-x86_64 -output "$APP/Contents/MacOS/KeyCat"
cp mac/Info.plist "$APP/Contents/Info.plist"
cp mac/KeyCat.icns "$APP/Contents/Resources/KeyCat.icns"
ditto web "$APP/Contents/Resources/web"
zsh mac/nintendo/build-helpers.sh "$APP/Contents/MacOS"
for arch in arm64 x86_64; do
    xcrun swiftc -O -swift-version 5 -target "$arch-apple-macosx13.0" -framework GameController \
        -o "build/arch/NintendoOJDBridge-$arch" mac/nintendo/ojd-bridge/main.swift
done
lipo -create build/arch/NintendoOJDBridge-arm64 build/arch/NintendoOJDBridge-x86_64 -output "$APP/Contents/MacOS/NintendoOJDBridge"
"$APP/Contents/MacOS/NintendoOJDBridge" --self-test
for helper in NintendoHIDStream NintendoUSBInterface1 NintendoOJDBridge; do
    for arch in arm64 x86_64; do
        lipo -archs "$APP/Contents/MacOS/$helper" | grep -qw "$arch"
    done
done
mkdir -p "$APP/Contents/Resources/licenses"
cp mac/nintendo/JoyConDecoder-LICENSE.txt "$APP/Contents/Resources/licenses/"
sh mac/sign.sh "$APP"
echo "built $APP"
