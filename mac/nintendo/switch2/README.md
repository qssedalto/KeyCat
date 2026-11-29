# Switch 2 Pro native protocol — experimental groundwork

Run `sh mac/nintendo/switch2/build.sh` on a system with Swift 5 or newer. The same encoder and tests are included in KeyCat's macOS build and exposed as an offline settings self-test. No virtual device is created, no hardware accessed, no official OJD app is modified. The currently working Xbox GameController path stays unchanged.

## Verified input layout

The existing KeyCat physical decoder and SDL's pinned [Switch 2 consumer](https://github.com/libsdl-org/SDL/blob/3b9070fc1a47c4dffc0d60ebad7868e227510b1b/src/joystick/hidapi/SDL_hidapi_switch2.c) agree on USB report 0x09 bytes 3..5 (21 button bits) and bytes 6..11 (four packed 12-bit axes). Byte 5 carries Home (1), Capture (2), GR (4), GL (8), C (16). The encoder preserves every bit and axis exactly. No ABXY swap; these are physical labels. Unknown header/status, motion and battery bytes are zero in offline fixtures, NOT validated hardware semantics. Tests cover fixed vectors, all single buttons, simultaneous buttons, release, invalid values and 4096 deterministic round trips.

## Critical consumer boundary

SDL's Switch 2 HIDAPI driver obtains a libusb device handle, requires real USB interface 1 bulk IN and OUT endpoints, claims it, requests serial/factory calibration, initializes the device and selects report 0x09. Its Bluetooth init at this pinned revision explicitly fails. CoreHID/IOHIDUserDevice publishes HID, not a USB device with a libusb interface. Renaming an Xbox persona or changing VID/PID to 057E:2069 will not implement that contract. Steam's bundled SDL version may differ, and actual native Steam binding remains unverified.

OJD alpha.2 only supports three report formats. The official signed runtime does not accept arbitrary report formats via its public CLI. Adding a native persona to a fork alone will not create the missing USB transport. A genuine USB gadget/bridge capable of presenting the required interfaces or a consumer-side supported native path would need separate development and authorization. No security bypass or fake protocol success.

Next gates: (1) collect consumer binding requirements for the actual Steam build, (2) choose an authorized transport that can satisfy the USB handshake, (3) validate native input, calibration, battery and sensors separately, (4) only then expose a selectable native output profile. Until then, do not advertise this encoder as a functional Switch 2 driver.

The experimental wired full-battery patch in ../ojd/patches is retained, not deployed. Neither it nor this encoder changes the signed runtime.

Reference: SDL source above (zlib licensed, code/logic contributed by Valve; this encoder is KeyCat's independently written inverse of its existing decoder, not a copied SDL implementation).

## Direct physical route experiment

Before developing a USB emulator, test the real USB interface with Steam as the initializer. KeyCat now offers a passive native input source: the existing shared HID observer reads 0x09 without opening Interface 1 or sending the activation command. On reader exit it retries after 3 seconds while selected; a running reader whose individual device open fails may require unplug/replug. It cannot override exclusive HID ownership. No OJD service changes happen on selection; explicitly stop OJD and restart Steam normally first. Switch back to OJD subscription if the test fails. This is a direct physical route, not a virtual Switch 2 implementation. The read-only registry check lists matching IOUSBHostDevice children and candidate IOHIDDevice nodes without opening them. A missing interface in direct children is inconclusive; a present interface does not prove Bulk access. The user's currently tested Xbox route is preserved. macOS hardware validation pending.

## Native Steam route observed on user hardware

On 2026-11-29 the real USB device was enumerated as 057E:2069 in Steam after launch with HIDAPI=1, HIDAPI_SWITCH2=1, MFI=0. An independent SDL3 probe returned 21 distinct raw down/up pairs. The user confirmed the subsequent clipboard mapping fix worked; this does not prove every extension is surfaced independently by Steam or simultaneous input in KeyCat, nor battery, motion, or rumble. KeyCat now exposes a launcher with those exact per-process hints, and an explicit clipboard-only copy of the mapping. Stop OJD separately, select passive source and quit Steam before launching. No Steam VDF writes, no global environment changes, no automatic OJD termination. Keep the Xbox path as fallback. Steam may display a first-generation controller illustration. Manual animation now renders a controller even with no input; automatic mode still requires a connected controller. This is physical direct input, not virtual USB emulation.
