# OJD integration and ownership

KeyCat settings now manage OJD startup, status, controller ownership, and virtual profiles. No separate OJD window or terminal is needed for routine use after one-time installation and permission grants. The official signed OJD app still runs in the user session (and may retain its menu-bar icon); KeyCat does not hide or impersonate it.

## Source dependency

The independent source tree is pinned at `93d79f3973f05828f742b8e9bea1c67a4502ddd9` (the user's tested 0.6.0-alpha.2).
```sh
git submodule update --init third_party/OpenJoystickDriver
```
This is optional for reading/building upstream source; KeyCat's build does not compile, embed, download or re-sign it. OJD alpha.2 is licensed under PolyForm Noncommercial 1.0.0, not MIT. Preserve the upstream LICENSE and required notices. The source has its own license and is not relicensed by this repository.
Required Notice: Copyright (c) 2026 Krystian J. (https://github.com/xsyetopz/OpenJoystickDriver)
License: https://polyformproject.org/licenses/noncommercial/1.0.0

OJD's [signing documentation](https://github.com/OpenJoystickDriver/OpenJoystickDriver/blob/93d79f3973f05828f742b8e9bea1c67a4502ddd9/docs/development/signing.md) requires an Apple-issued virtual HID entitlement in the signed host app. A locally compiled fork does not inherit that grant. No entitlement bypass or unsigned driver bundle is included. Install the official signed app and CLI from upstream. Do not build the source expecting a functional signed driver without your own authorized provisioning.

## Steam diagnosis

Quit the old experimental relay. In KeyCat settings choose OJD subscription, start the service, then use “交给 OJD 驱动” and “Steam / SDL” when needed. These are explicit operations that change the OJD configuration for the controller model; selecting the input source alone does not claim the device. Read the status, virtual show, and controller show results; restart Steam after a profile change. SDL-compatible should publish 045E:0B0C; the Apple GameController profile is not the recommended Steam profile. An OJD input animation does not prove virtual publication or Steam recognition. If OJD publishes but Steam still does not detect it, try the generic profile as an isolated test and report the diagnostic output. Do not run multiple virtual feeds.

Auto-start is opt-in, only when the OJD input source is selected, and stops being enabled if the user explicitly stops the service. OJD stays running when KeyCat exits so games are not interrupted. KeyCat's original USB source remains independent. No automatic claiming or auto Steam process termination. No changes to the Xbox DriverKit extension, SIP or AMFI.

Reference: [upstream game compatibility](https://github.com/OpenJoystickDriver/OpenJoystickDriver/blob/93d79f3973f05828f742b8e9bea1c67a4502ddd9/wiki/Playing-Games.md).
