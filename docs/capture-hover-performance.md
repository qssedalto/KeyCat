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
