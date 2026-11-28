# KeyCat Virtual Gamepad experiment

This is an opt-in, standalone macOS 15+ CoreHID experiment. It does not modify the installed KeyCat application, the main build, the persistent signing identity, the database, or the USB activation protocol. It does not install a driver, request root, change SIP/AMFI, or add an unapproved entitlement.

## Build and test
From the repository root:

```sh
zsh mac/nintendo/virtual/build.sh
./build/virtual-gamepad/KeyCatVirtualGamepad --probe
```

While the neutral-only 45-second probe is running, in another terminal run:

```sh
hidutil list | grep -i 'KeyCat Virtual Gamepad'
```

Also open Steam Settings > Controller. A successful dispatch is not proof that Steam or GameController.framework can see the device. If creation is denied, stop; the Apple entitlement may require approved signing/provisioning. See https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.hid.virtual.device and https://developer.apple.com/forums/thread/812774.

## Live relay
Only if the neutral probe succeeds, keep the existing KeyCat running to perform its already-tested physical USB activation, attach the controller, and run:

```sh
./build/virtual-gamepad/KeyCatVirtualGamepad --relay
```

The bundled standalone reader opens only USB 057E:2069 in shared mode. No automatic activation from this experiment, no exclusive seizure, no keyboard/mouse injection, no haptics. It sends changed full-state reports directly to CoreHID independent of WebKit. The 250 ms report timeout and disconnect/EOF paths send neutral. Ctrl-C ends the foreground process and its virtual device; the child shares the terminal process group. If Steam sees both devices, stop the test to avoid duplicate input. The queue is bounded; a slow consumer can lose intermediate states, so this is not a latency benchmark. Default Y inversion is a hypothesis to test against actual hardware; use --relay --native-y if both vertical axes are reversed.

## Generic descriptor
No report ID. 13-byte packet: 16 button bits (15 assigned), 4-bit hat plus padding, four signed 16-bit stick axes X/Y/Rx/Ry, two unsigned 8-bit triggers Z/Rz. ZL/ZR are digital 0/255. Physical south/east/west/north B/A/Y/X maps to generic buttons 1/2/3/4; additional buttons L/R/-/+/L3/R3/Home/Capture/GL/GR/C map to 5–15. All 21 physical inputs represented, but an individual game may not map the extras. The local test VID/PID is not for distribution. Do not spoof a commercial controller identity.

No guarantee of GameController framework recognition, Steam Input mapping, game compatibility, or production authorization. macOS compile/runtime testing is required on the user's Mac.
