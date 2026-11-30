#!/bin/zsh
set -euo pipefail
root="${0:A:h}"
if (( $# != 1 )); then print -u2 'Usage: build-helpers.sh /path/to/DeskCat.app/Contents/MacOS'; exit 2; fi
out="$1"
mkdir -p "$out"
# Run before signing the containing .app, not after signing an installed app.
xcrun clang -arch arm64 -arch x86_64 -mmacosx-version-min=13.0 -std=c11 -O2 -Wall -Wextra "$root/helpers/NintendoHIDStream.c" -framework IOKit -framework CoreFoundation -o "$out/NintendoHIDStream"
xcrun clang -arch arm64 -arch x86_64 -mmacosx-version-min=13.0 -fobjc-arc -O2 -Wall -Wextra "$root/helpers/NintendoUSBInterface1.m" -framework Foundation -framework IOKit -framework IOUSBHost -o "$out/NintendoUSBInterface1"
