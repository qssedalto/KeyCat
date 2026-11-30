#!/bin/sh
# Builds a universal (Apple silicon + Intel) build/DeskCat.app at the repo root. Usage: sh mac/build.sh
# Requires macOS 26 SDK or newer; deployment target is macOS 26.
set -eu
cd "$(dirname "$0")/.."
APP=build/DeskCat.app
rm -rf "$APP" build/arch
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/web" build/arch
for arch in arm64 x86_64; do
    xcrun swiftc -O -swift-version 5 -target "$arch-apple-macosx26.0" \
        -framework Cocoa -framework WebKit -framework IOKit -framework CoreAudio -framework Carbon -framework Vision -framework ScreenCaptureKit -framework CoreServices -lsqlite3 -o "build/arch/DeskCat-$arch" mac/*.swift
done
lipo -create build/arch/DeskCat-arm64 build/arch/DeskCat-x86_64 -output "$APP/Contents/MacOS/DeskCat"
cp mac/Info.plist "$APP/Contents/Info.plist"
cp mac/DeskCat.icns "$APP/Contents/Resources/DeskCat.icns"
ditto web "$APP/Contents/Resources/web"
zsh mac/nintendo/build-helpers.sh "$APP/Contents/MacOS"
for arch in arm64 x86_64; do
    xcrun swiftc -O -swift-version 5 -target "$arch-apple-macosx26.0" \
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
