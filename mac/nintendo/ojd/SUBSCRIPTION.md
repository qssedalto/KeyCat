# OJD input subscription (experimental)

Install a trusted OJD build and its official CLI at /usr/local/bin/ojd. Tested data format: OJD 0.6.0-alpha.2 (93d79f3973f0), not a guarantee of full hardware compatibility.

Quit the old relay. Let OJD own the physical USB controller and publish its normal virtual controller. In KeyCat choose 游戏手柄 → 输入来源 → OpenJoystickDriver 订阅. This stops KeyCat's native HID reader and skips USB activation. No virtual feed is opened; OJD owns game output. KeyCat only consumes public watch --all --json snapshots for USB 057E:2069. Select native USB to restore the original reader (release OJD ownership first).

The input state, never the remapped output, drives animation and statistics. Initial held buttons are snapshots. The watcher polls at roughly 16ms plus IPC overhead; fast taps between polls may be missed. OJD emits changes, not heartbeats; no inactivity timeout for an unchanged held control. DELETED or watcher termination clears state. The watcher retries after 3s if the service exits. No network, no driver installation, no entitlement changes.

OJD's signed 16-bit stick coordinates are converted to the nominal 12-bit KeyCat coordinate system, with Y reversed once; menu labels these converted values. Native deadzone processing remains. All 21 logical button mappings exist but actual GL/GR/C, d-pad, trigger and stick direction reports need hardware validation. Statistics source is nintendo_ojd. No guarantee of Steam input before a game test.
