# Development branch integration

Merge `feature/nintendo-controller` at b107ad8ab424e6e2a9e8342fa0a82c9f71cf258c into `develop` at ff439adb06a3b91c8769b97f06220be406c549ce. The unrelated `app-snapshot` branch is intentionally excluded, and both original branches remain available.

- Preserve develop's screenshot selector, optional feature registry and UI, sleep transitions, image organizer and capture-distance batching.
- Integrate Nintendo input routing, keyboard compatibility, native helper programs, controller visuals/settings, window snapshots and daily statistics partitions.
- Keep the screenshot fast path; release synthetic game keyboard keys during capture, resume controller polling on exit.
- Keep feature gates in statistics and music; preserve the new day-partitioned store and portable backup path.
- Build and verify both architectures of all controller helpers; retain CoreServices and capture/image organizer checks.
- No macOS build or migration test was run in the remote editing environment. Back up statistics before first launch; older builds may not understand daily partitions.

