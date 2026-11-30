# Screenshot hover performance

This revision uses one opaque, manually managed Core Animation layer-hosting view per display, rather than three AppKit-managed full-screen views. It preserves the frozen full-resolution image, the self-drawn black/white crosshair and two cached dashed guide strips. Direct event-driven updates read the latest pointer coordinate, skip duplicates and disable implicit animations. The existing AppKit mouse coalescing policy is saved/restored; coalescing is enabled during capture. No private CGS APIs or forced CATransaction.flush calls.

During capture, the 60 Hz pet frame loop no longer constructs animation JavaScript or polls system state. Mouse/scroll distance samples are buffered in bounded batches of 512 or one second, then submitted as one SQLite queue job with original millisecond keys; the physical motion statistics are also flushed and discarded cosmetic animation is not replayed. The normal path is unchanged. Existing feature/permission policies remain in force.

References (architecture only, no external code copied):
- User-supplied Shottr 1.10.0 read-only analysis, sections 4.1–4.5, 4.12–4.13, 7: immutable snapshot, persistent overlay layers, latest mouse position, no implicit actions. Its actual guides are CAShapeLayer, unlike our strips.
- https://developer.apple.com/documentation/appkit/nsview/wantslayer (layer-hosting setup)
- https://github.com/iSoldLeo/Mio/blob/main/Mio/Selection/SelectionPresenter.swift (direct panel content view and session cleanup)
- https://github.com/uuu4/shotty/blob/main/main.swift (one fullscreen overlay view, frozen screen, minimal capture architecture). Its draw method redraws the image; we do not adopt that path.
- https://github.com/ostoolkit/openscreenshot (separate capture/selection modules).

After dismissing a capture, log.txt contains a single aggregate line per active display with event count, actual layer updates, handler mean/max, count over 4ms, and event-age mean/max/count over 20ms. No pixels or coordinates are recorded. This is not GPU presentation latency.

Optional local A/B probes (quit DeskCat before changing; relaunch, move for several seconds and cancel):
```sh
defaults write com.local.keycat capture.hoverProbe -string no-guides
defaults write com.local.keycat capture.hoverProbe -string black-background
defaults delete com.local.keycat capture.hoverProbe
```
Only the named diagnostic element changes; the default has full image and guides. Black-background is for testing only; cancel rather than capture. Compare each run against normal. If event age is high, investigate input/main-thread contention; if handler and age are low but visible lag remains, inspect Core Animation/WindowServer with Instruments. No local macOS compilation or visual performance measurements are available here.

## Cursor isolation revision

The advanced selector temporarily becomes an activating panel and requests foreground activation. It uses one balanced CGDisplayHideCursor / CGDisplayShowCursor pair; if hide returns an error, it instead balances one NSCursor.hide / unhide pair. There is no transparent NSCursor image, cursor rect or repeated cursor.set on motion. On loss of activation, capture cancels; normal completion restores the previously foreground application only if DeskCat is still active. No system accessibility setting or private API is modified. Cursor result/activation state are logged. This does not guarantee the system shake animation cannot appear; verify on macOS.

The black/white center cross is now a single cached 23-point image in one layer, preserving the 21-point bars. The independent A/B probe `defaults write com.local.keycat capture.hoverProbe -string no-crosshair` keeps full background and guides, but omits the center marker. Delete the key and restart to return to normal. Neither this probe nor the bitmap establishes GPU presentation latency. The user's observations (both earlier probes lagged, guides without center marker were smooth, system shake cursor appeared) motivate the changes, not a proven causal diagnosis.

## Hybrid cursor revision

User reports the flattened software cursor still lags; the guide-only view is smooth. Default ordinary 1x motion and ordinary dragging now use the same custom black/white bitmap as an NSCursor, with hotspot at its center. The independent moving center CALayer is hidden in this state. Guides remain unchanged. Only zoom, keyboard offsets, Command slowing and space translation use the software cursor and balanced system cursor hiding. The prior fully software path can be tested with capture.hoverProbe=software-crosshair; no-crosshair remains available. Cursor installation is on transitions, not each move. System shake-to-locate remains a user-controlled macOS accessibility behavior; native cursor may enlarge, no preference is changed. Hover timing includes duration, not presentation FPS. This is a deliberate deviation from Shottr's software-only advanced cursor, motivated by observed behavior. Runtime compilation and visual verification are still required.
