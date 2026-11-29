# Experimental wired full battery

This source-only patch targets pinned OJD 93d79f3973f05828f742b8e9bea1c67a4502ddd9. Not applied to the submodule, not compiled or installed by KeyCat. It adds a constant synthetic Xbox report 04 03, makes initial delivery eligible, and responds to report 4 input queries. SDL HIDAPI interprets the low two bits 3 as 100% and source bits 0 as USB/charging; Apple's GameController backend interpretation and Steam UI remain unverified. This does not measure or alter physical battery or charging. It affects all XboxSeriesBluetooth virtual devices in an explicitly patched build, not just Nintendo. Do not distribute it as real telemetry. Tests are supplied but not executed.

A patched OJD binary needs its own authorized Apple signing/provisioning. Do not modify or re-sign the installed official app with ad-hoc signatures. The installed OJD CLI has no battery override. For the current working signed build, disable Steam Settings > Notifications > When a controller's battery is low (toast); this suppresses warnings, not the reported percentage. The patch is a candidate for upstream review, not a deployment instruction.

Upstream license: https://polyformproject.org/licenses/noncommercial/1.0.0
Required Notice: Copyright (c) 2026 Krystian J. (https://github.com/xsyetopz/OpenJoystickDriver)
SDL interpretation: https://github.com/libsdl-org/SDL/blob/main/src/joystick/hidapi/SDL_hidapi_xboxone.c
