#!/bin/sh
# Builds a universal (Apple silicon + Intel) build/DeskCat.app at the repo root. Usage: sh mac/build.sh
# macOS 13 is the floor: the x86_64 Swift compatibility libraries are not shipped for 12.
set -eu
cd "$(dirname "$0")/.."
APP=build/DeskCat.app
rm -rf "$APP" build/arch
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/web" build/arch
for arch in arm64 x86_64; do
    xcrun swiftc -O -swift-version 5 -target "$arch-apple-macosx13.0" \
        -framework Cocoa -framework WebKit -framework IOKit -framework CoreAudio -framework Carbon -framework Vision -lsqlite3 -o "build/arch/DeskCat-$arch" mac/*.swift
done
lipo -create build/arch/DeskCat-arm64 build/arch/DeskCat-x86_64 -output "$APP/Contents/MacOS/DeskCat"
cp mac/Info.plist "$APP/Contents/Info.plist"
cp mac/DeskCat.icns "$APP/Contents/Resources/DeskCat.icns"
ditto web "$APP/Contents/Resources/web"
sh mac/sign.sh "$APP"
echo "built $APP"
