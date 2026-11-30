# OJD read-only coexistence

DeskCat defaults to automatic input selection. The bundled helper probes the installed signed OJD CLI using only `status --plain`, `controller show ... --plain` and `controller watch --all --json`. It does not start or stop OJD, publish a controller, write vibration, or alter Steam. The prior experimental enhancement remains in git history only.

When OJD is confirmed running, DeskCat stops its native HID reader and uses physical Watch events for animation and statistics. If OJD is confirmed stopped, the original native reader and its guarded USB initialization are available. An ambiguous or failed status waits rather than taking ownership. If OJD is running without this controller, automatic mode waits for the OJD controller; it does not attempt native activation. Manual native mode also waits while OJD is running or uncertain.

A source transition clears held keys and axes; the first input snapshot never counts as a new press. Only the selected source can submit edges. Keyboard compatibility and AB/XY swaps remain available on native mode, not on the OJD route. The prior statistics source label is preserved. The current observer selects a single matching 057E:2069 controller; multiple identical units require explicit future selection.

Run the build self-test and verify on macOS: OJD already running, OJD launch/exit while DeskCat is open, unplug/replug, quick taps, GL/GR/C, unchanged game controls/rumble, no duplicate counts. Native one-shot activation already in flight during OJD launch may complete its bounded transaction; the existing helper refuses exclusive ownership. The service check is periodic, not instantaneous. No macOS or hardware verification is implied by source-level changes.
