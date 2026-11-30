#!/bin/sh
set -eu
cd "$(dirname "$0")/../../.."
mkdir -p build/switch2-protocol
swiftc -swift-version 5 -O mac/NintendoUSB09Decoder.swift mac/nintendo/switch2/NintendoSwitch2Report.swift mac/nintendo/switch2/SelfTest.swift -o build/switch2-protocol/DeskCatSwitch2SelfTest
build/switch2-protocol/DeskCatSwitch2SelfTest
