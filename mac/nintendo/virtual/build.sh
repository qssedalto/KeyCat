#!/bin/zsh
set -euo pipefail
here="${0:A:h}"
root="${here:h:h:h}"
out="$root/build/virtual-gamepad"
mkdir -p "$out"
arch="$(uname -m)"
case "$arch" in arm64|x86_64) ;; *) print -u2 "Unsupported architecture: $arch"; exit 1;; esac
# This experiment is separate from mac/build.sh and mac/install.sh.
# No restricted entitlement is embedded and no security settings are changed.
xcrun swiftc -swift-version 5 -O -target "$arch-apple-macosx15.0" \
  "$here/VirtualGamepadReport.swift" "$here/VirtualGamepadProbe.swift" \
  "$root/mac/NintendoUSB09Decoder.swift" -framework CoreHID -o "$out/KeyCatVirtualGamepad"
xcrun clang -O2 -std=c11 -Wall -Wextra "$here/../helpers/NintendoHIDStream.c" \
  -framework IOKit -framework CoreFoundation -o "$out/NintendoHIDStream"
"$out/KeyCatVirtualGamepad" --self-test
print "Built standalone probe: $out/KeyCatVirtualGamepad"
