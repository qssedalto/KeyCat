# Switch 2 Pro Controller — direct USB

KeyCat and Steam use the physical USB device 057E:2069. No third-party service, virtual gamepad, custom driver or separate SDL installation is required. KeyCat observes 64-byte HID report 0x09 in shared mode and decodes all 21 buttons and four 12-bit axes. Steam uses its own SDL. Launch Steam from KeyCat after fully quitting it: the process inherits HIDAPI=1, HIDAPI_SWITCH2=1, MFI=0 and the complete tested SDL mapping in SDL_GAMECONTROLLERCONFIG. The user's Steam log preserved the three extra mappings on 2026-11-29, and its test page showed GL, GR and C. Independently verify button release, individual game binding, simultaneous observation, hot-plug and idle behavior on real hardware. The first-generation illustration is a Steam UI choice, not evidence of failed input. Battery, rumble, gyro and Bluetooth have not been validated.

The native observer retries after helper exit/open failure. The existing bounded interface-1 activation fallback is permitted only when Steam is not detected running and no valid report has arrived; no repeated USB commands per attachment. Steam remains responsible for initialization when running. If needed, quit Steam and reconnect USB. Stop any previously installed OJD service once before switching; KeyCat no longer controls or depends on that service and does not uninstall it. No Steam VDF files or global environment settings are edited. Old statistics and app preferences remain intact.

## Offline regression test

Run `sh mac/nintendo/switch2/build.sh`. The report encoder is test-only and is not compiled into KeyCat; it creates no virtual device. Tests cover all button bits, four axes, invalid values and 4096 deterministic round trips. The decoder layout agrees with the pinned [SDL Switch 2 consumer](https://github.com/libsdl-org/SDL/blob/3b9070fc1a47c4dffc0d60ebad7868e227510b1b/src/joystick/hidapi/SDL_hidapi_switch2.c). Unknown status/header/motion/battery bytes in fixtures are not hardware semantics.

The previous OJD/virtual experiments are recoverable in Git history (7d6d447), not in the runtime or current settings.

Hot-plug recovery: removal rebuilds the shared HID manager after 0.5 seconds. A matching device with no valid reports for 8 seconds rebuilds the reader after 1 second. Activation is guarded by the attachment registry ID across reader restarts and is disallowed while Steam is detected running. Recovery cannot override exclusive HID ownership or make Steam initialize an inactive device. Verify on the actual Mac after unplug/replug, both with Steam idle and in-game.
