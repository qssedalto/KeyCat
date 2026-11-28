#!/bin/zsh
set -euo pipefail
here="${0:A:h}"
root="${here:h:h:h}"
ojd="${OJD_BIN:-$(command -v ojd || true)}"
if [[ -z "$ojd" || ! -x "$ojd" ]]; then
  print -u2 "Install the official OpenJoystickDriver app and its CLI from Settings first."
  exit 1
fi
mode="${1:-probe}"
profile="${2:-sdl-compatible}"
case "$profile" in sdl-compatible|game-controller-compatible|generic) ;; *) print -u2 "Unknown profile: $profile"; exit 2;; esac
if (( $# > 3 )); then exit 2; fi
"$ojd" virtual feed --help >/dev/null || { print -u2 "This OJD version does not expose virtual feed."; exit 1; }
case "$mode" in
  probe)
    # Neutral only, never press a button or generate a keyboard event.
    printf '%s\n' '{"holdMilliseconds":45000}' '{}' | "$ojd" virtual feed --as "$profile" --json
    ;;
  relay)
    [[ -x "$root/build/ojd-relay/KeyCatOJDRelay" ]] || { print -u2 "Run build.sh first."; exit 1; }
    args=()
    if [[ "${3:-}" == "--native-y" ]]; then args+=(--native-y); elif [[ -n "${3:-}" ]]; then exit 2; fi
    print -u2 "Keep KeyCat running for USB activation. Stop if OJD also serves the physical controller (duplicate input). Ctrl-C to stop."
    set +e
    "$root/build/ojd-relay/KeyCatOJDRelay" "${args[@]}" | "$ojd" virtual feed --as "$profile" --json
    codes=("${pipestatus[@]}")
    set -e
    print -u2 "PIPELINE_EXIT: relay=${codes[1]} ojd=${codes[2]}"
    (( codes[1] == 0 && codes[2] == 0 )) || exit 1
    ;;
  *) print -u2 "Usage: run.sh probe|relay [sdl-compatible|game-controller-compatible|generic] [--native-y]"; exit 2;;
esac
