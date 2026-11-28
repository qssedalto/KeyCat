#!/bin/zsh
set -euo pipefail
here="${0:A:h}"
root="${here:h:h:h}"
out="$root/build/ojd-relay"
mkdir -p "$out"
xcrun swiftc -swift-version 5 -O "$here/KeyCatOJDRelay.swift" "$root/mac/NintendoUSB09Decoder.swift" -o "$out/KeyCatOJDRelay"
xcrun clang -O2 -std=c11 -Wall -Wextra "$here/../helpers/NintendoHIDStream.c" -framework IOKit -framework CoreFoundation -o "$out/NintendoHIDStream"
"$out/KeyCatOJDRelay" --self-test
print "Built: $out/KeyCatOJDRelay"
