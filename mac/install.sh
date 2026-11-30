#!/bin/sh
# Build, verify, install and launch the SSD copy of DeskCat.
# The installed bundle and login item both live on the external SSD.
set -eu

cd "$(dirname "$0")/.."
REPO="$PWD"
DEST="/Volumes/Macintosh SSD/Applications"
APP="$DEST/DeskCat.app"
LEGACY_APP="$DEST/KeyCat.app"
PREVIOUS_TARGET="$APP"
BUILT="$REPO/build/DeskCat.app"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
SUPPORT="$HOME/Library/Application Support/DeskCat"
SSD_SUPPORT="/Volumes/Macintosh SSD/Library/Application Support/DeskCat"
LEGACY_SUPPORT="$HOME/Library/Application Support/KeyCat"
LEGACY_SSD="/Volumes/Macintosh SSD/Library/Application Support/KeyCat"
if [ ! -d "$SSD_SUPPORT" ] && [ -d "$LEGACY_SSD" ]; then SSD_SUPPORT="$LEGACY_SSD"; fi
if [ ! -e "$SUPPORT" ] && [ -L "$LEGACY_SUPPORT" ] && [ "$(readlink "$LEGACY_SUPPORT")" = "$SSD_SUPPORT" ]; then ln -s "$SSD_SUPPORT" "$SUPPORT"; fi
STAGE=""
PREVIOUS=""
INSTALLED=0
COMPLETE=0

cleanup() {
    if [ "$COMPLETE" -eq 0 ] && [ "$INSTALLED" -eq 1 ] &&
       [ -n "$PREVIOUS" ] && [ -d "$PREVIOUS" ]; then
        osascript -e 'tell application id "com.local.keycat" to quit' >/dev/null 2>&1 || true
        sleep 1
        pkill -TERM -x DeskCat >/dev/null 2>&1 || true
        pkill -TERM -x KeyCat >/dev/null 2>&1 || true
        rm -rf "$APP"
        mv "$PREVIOUS" "$PREVIOUS_TARGET"
        "$LSREGISTER" -f "$PREVIOUS_TARGET" >/dev/null 2>&1 || true
        open "$PREVIOUS_TARGET" >/dev/null 2>&1 || true
    fi
    if [ -n "$PREVIOUS" ] && [ -d "$PREVIOUS" ] && [ ! -e "$APP" ]; then
        mv "$PREVIOUS" "$PREVIOUS_TARGET"
    fi
    if [ -n "$STAGE" ] && [ -d "$STAGE" ]; then rm -rf "$STAGE"; fi
}
trap cleanup EXIT HUP INT TERM

[ -d "$DEST" ] || { echo "Missing SSD Applications directory: $DEST" >&2; exit 1; }
[ -L "$SUPPORT" ] && [ "$(readlink "$SUPPORT")" = "$SSD_SUPPORT" ] || {
    echo "DeskCat Application Support is not linked to the expected SSD directory" >&2; exit 1;
}
{ [ -f "$SSD_SUPPORT/DeskCatClipboard.sqlite" ] || [ -f "$SSD_SUPPORT/KeyCatClipboard.sqlite" ]; } && { [ -f "$SSD_SUPPORT/DeskCatStatistics.sqlite" ] || [ -f "$SSD_SUPPORT/KeyCatStatistics.sqlite" ]; } || {
    echo "Existing SSD databases are missing; installation stopped" >&2; exit 1;
}

sh mac/build.sh
plutil -lint "$BUILT/Contents/Info.plist"
diff -qr web "$BUILT/Contents/Resources/web"
cmp mac/DeskCat.icns "$BUILT/Contents/Resources/DeskCat.icns"
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$BUILT/Contents/Info.plist")" = "com.local.keycat" ]
for arch in arm64 x86_64; do
    lipo -archs "$BUILT/Contents/MacOS/DeskCat" | grep -qw "$arch"
done
if otool -L "$BUILT/Contents/MacOS/DeskCat" | sed -n '/^[[:space:]]/p' | awk '{print $1}' |
    grep -Ev '^(/System/Library/|/usr/lib/)' ; then
    echo "An external dynamic library dependency was found" >&2
    exit 1
fi
for helper in NintendoHIDStream NintendoUSBInterface1 NintendoOJDBridge; do
    [ -x "$BUILT/Contents/MacOS/$helper" ]
    for arch in arm64 x86_64; do
        lipo -archs "$BUILT/Contents/MacOS/$helper" | grep -qw "$arch"
    done
    codesign --verify --strict "$BUILT/Contents/MacOS/$helper"
done
codesign --verify --deep --strict --verbose=2 "$BUILT"
"$BUILT/Contents/MacOS/DeskCat" --capture-check
"$BUILT/Contents/MacOS/DeskCat" --image-organizer-check

STAGE="$(mktemp -d "$DEST/.DeskCat-install.XXXXXX")"
ditto "$BUILT" "$STAGE/DeskCat.app"
codesign --verify --deep --strict --verbose=2 "$STAGE/DeskCat.app"

# Ask the running app to quit, then stop any remaining old instance.
osascript -e 'tell application id "com.local.keycat" to quit' >/dev/null 2>&1 || true
attempt=0
while { pgrep -x DeskCat >/dev/null 2>&1 || pgrep -x KeyCat >/dev/null 2>&1; } && [ "$attempt" -lt 10 ]; do
    sleep 1
    attempt=$((attempt + 1))
done
if pgrep -x DeskCat >/dev/null 2>&1 || pgrep -x KeyCat >/dev/null 2>&1; then
    pkill -TERM -x DeskCat || true
    pkill -TERM -x KeyCat || true
    sleep 2
fi
if pgrep -x DeskCat >/dev/null 2>&1 || pgrep -x KeyCat >/dev/null 2>&1; then
    echo "Old DeskCat is still running; installation stopped" >&2
    exit 1
fi

if [ -e "$APP" ] && [ -e "$LEGACY_APP" ]; then
    echo "Both old and new bundles exist; quit both and resolve the duplicate before installing." >&2; exit 1
fi
if [ -e "$LEGACY_APP" ]; then PREVIOUS_TARGET="$LEGACY_APP"; fi
if [ -e "$PREVIOUS_TARGET" ]; then
    PREVIOUS="$STAGE/Previous.app"
    mv "$PREVIOUS_TARGET" "$PREVIOUS"
fi
mv "$STAGE/DeskCat.app" "$APP"
INSTALLED=1
codesign --verify --deep --strict --verbose=2 "$APP"

for source in "$REPO" "/Volumes/Macintosh SSD/开发/GitHub/KeyCat" \
              "/Volumes/Macintosh SSD/Projects.localized/GitHub/KeyCat"; do
    "$LSREGISTER" -u "$source/build/DeskCat.app" >/dev/null 2>&1 || true
    "$LSREGISTER" -u "$source/DeskCat.app" >/dev/null 2>&1 || true
    "$LSREGISTER" -u "$source/build/KeyCat.app" >/dev/null 2>&1 || true
    "$LSREGISTER" -u "$source/KeyCat.app" >/dev/null 2>&1 || true
done
"$LSREGISTER" -f "$APP"

# Run the installed bundle's own WKWebView/WebGL smoke probe.
SNAPSHOT="$STAGE/snapshot.png"
"$APP/Contents/MacOS/DeskCat" --snapshot "$SNAPSHOT"
[ -s "$SNAPSHOT" ] || { echo "Installed app snapshot failed" >&2; exit 1; }
open "$APP"
attempt=0
while ! pgrep -x DeskCat >/dev/null 2>&1 && [ "$attempt" -lt 10 ]; do
    sleep 1
    attempt=$((attempt + 1))
done
pgrep -x DeskCat >/dev/null 2>&1 || { echo "Installed DeskCat did not start" >&2; exit 1; }
ps -p "$(pgrep -x DeskCat | head -n 1)" -o args= | grep -F "$APP/Contents/MacOS/DeskCat" >/dev/null || {
    echo "Running DeskCat is not the SSD installation" >&2; exit 1;
}

# Replace the old build-directory login item with the installed SSD app.
osascript - "$APP" <<'APPLESCRIPT'
on run argv
    set appPath to item 1 of argv
    tell application "System Events"
        set oldItems to get every login item
        repeat with oldItem in oldItems
            if name of oldItem is "DeskCat" or name of oldItem is "KeyCat" then delete oldItem
        end repeat
        make login item at end with properties {path:appPath, hidden:false}
    end tell
end run
APPLESCRIPT

# Remove only rebuildable outputs after the installed app has started.
rm -rf "$REPO/build/arch" "$BUILT"
rm -f "$REPO/build/.DS_Store"
rmdir "$REPO/build" 2>/dev/null || true
if [ -n "$PREVIOUS" ]; then rm -rf "$PREVIOUS"; PREVIOUS=""; fi
COMPLETE=1
echo "Installed and running: $APP"
