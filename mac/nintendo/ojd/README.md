# KeyCat → OpenJoystickDriver (experimental)

The independently installed OJD service owns virtual device creation; KeyCat only reads its tested Nintendo USB 0x09 reports and emits public JSON feed frames. No OJD source/binaries bundled, no entitlement bypass, no root or SIP changes, no modification of KeyCat.app. OJD must be a trusted installed build with a working service and `virtual feed` CLI; the upstream branch may be ahead of downloadable releases. Do not build an unsigned OJD fork expecting its original authorization.

Upstream API reviewed at commit [7c152a67](https://github.com/OpenJoystickDriver/OpenJoystickDriver/tree/7c152a67f34894fc6f75880173969603dfa0fd12):
- [Frame contract](https://github.com/OpenJoystickDriver/OpenJoystickDriver/blob/7c152a67f34894fc6f75880173969603dfa0fd12/Sources/OpenJoystickDriverKit/ApplicationService/Payloads/VirtualFeedPayloads.swift)
- [CLI documentation](https://github.com/OpenJoystickDriver/OpenJoystickDriver/blob/7c152a67f34894fc6f75880173969603dfa0fd12/wiki/Command-Reference.md)
- [Physical parser](https://github.com/OpenJoystickDriver/OpenJoystickDriver/blob/7c152a67f34894fc6f75880173969603dfa0fd12/Sources/OpenJoystickDriverKit/Protocol/Drivers/Nintendo/Switch2Driver.swift) expects 0x05; KeyCat's actual tested hardware emits 0x09. A 057e:2069 catalog record already exists. A new record alone does not fix parser differences.

## Test
Install OJD only from its official [release page](https://github.com/OpenJoystickDriver/OpenJoystickDriver/releases), if a compatible signed build is available. Launch it and install the CLI through its Settings. Check `ojd status` and `ojd virtual feed --help`. If no compatible release/feed is available, stop here.

From KeyCat root:
```sh
zsh mac/nintendo/ojd/build.sh
zsh mac/nintendo/ojd/run.sh probe
```
The probe presents only a neutral frame for 45 seconds (no button injection). Check Steam Settings → Controller. Try `probe game-controller-compatible` for native GameController consumers. No guarantee either profile works.

Then keep KeyCat running and plug the physical controller in; check that OJD is not independently serving it (use `ojd controller list` and `ojd virtual show`; if there is a duplicate device, stop and use OJD's documented settings to resolve it). Run:
```sh
zsh mac/nintendo/ojd/run.sh relay
```
The existing shared HID reader filters only USB 057e:2069 and never seizes the device. KeyCat does activation. A 250ms input timeout and physical removal return the feed to neutral; EOF closes it. OJD's service also has a 2s idle client timeout. Ctrl-C stops the foreground pipeline. No rumble relay. If the Y axes are reversed, use `relay sdl-compatible --native-y`.

ABXY maps by physical position to South/East/West/North. D-pad diagonals, triggers and both sticks are independent. GL/GR/C map to LeftPaddle1/RightPaddle1/Auxiliary1, but OJD's virtual output ignores these, and Capture/Guide depend on the selected profile. KeyCat still counts all 21 physical inputs separately. The relay samples the newest changed full state at <=100Hz, not lossless for sub-10ms taps, and cannot establish end-to-end latency; OJD plays frames for at least 8ms. No stale event queue is intentionally built in KeyCat. A blocked stdout aborts instead of accumulating frames. This is a standalone compatibility experiment, not a production driver. macOS runtime, OJD authorization and Steam recognition are unverified.
