#!/bin/sh
# Build, verify, install and launch the SSD copy of KeyCat.
# The installed bundle and login item both live on the external SSD.
set -eu

cd "$(dirname "$0")/.."
REPO="$PWD"
DEST="/Volumes/Macintosh SSD/Applications"
APP="$DEST/KeyCat.app"
BUILT="$REPO/build/KeyCat.app"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
SUPPORT="$HOME/Library/Application Support/KeyCat"
SSD_SUPPORT="/Volumes/Macintosh SSD/Library/Application Support/KeyCat"
STAGE=""
PREVIOUS=""
INSTALLED=0
COMPLETE=0

cleanup() {
    if [ "$COMPLETE" -eq 0 ] && [ "$INSTALLED" -eq 1 ] &&
       [ -n "$PREVIOUS" ] && [ -d "$PREVIOUS" ]; then
        osascript -e 'tell application id "com.local.keycat" to quit' >/dev/null 2>&1 || true
        sleep 1
        pkill -TERM -x KeyCat >/dev/null 2>&1 || true
        rm -rf "$APP"
        mv "$PREVIOUS" "$APP"
        "$LSREGISTER" -f "$APP" >/dev/null 2>&1 || true
        open "$APP" >/dev/null 2>&1 || true
    fi
    if [ -n "$STAGE" ] && [ -d "$STAGE" ]; then rm -rf "$STAGE"; fi
    if [ -n "$PREVIOUS" ] && [ -d "$PREVIOUS" ] && [ ! -e "$APP" ]; then
        mv "$PREVIOUS" "$APP"
    fi
}
trap cleanup EXIT HUP INT TERM

[ -d "$DEST" ] || { echo "Missing SSD Applications directory: $DEST" >&2; exit 1; }
[ -L "$SUPPORT" ] && [ "$(readlink "$SUPPORT")" = "$SSD_SUPPORT" ] || {
    echo "KeyCat Application Support is not linked to the expected SSD directory" >&2; exit 1;
}
[ -f "$SSD_SUPPORT/KeyCatClipboard.sqlite" ] && [ -f "$SSD_SUPPORT/KeyCatStatistics.sqlite" ] || {
    echo "Existing SSD databases are missing; installation stopped" >&2; exit 1;
}

sh mac/build.sh
plutil -lint "$BUILT/Contents/Info.plist"
diff -qr web "$BUILT/Contents/Resources/web"
cmp mac/KeyCat.icns "$BUILT/Contents/Resources/KeyCat.icns"
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$BUILT/Contents/Info.plist")" = "com.local.keycat" ]
for arch in arm64 x86_64; do
    lipo -archs "$BUILT/Contents/MacOS/KeyCat" | grep -qw "$arch"
done
if otool -L "$BUILT/Contents/MacOS/KeyCat" | sed -n '/^[[:space:]]/p' | awk '{print $1}' |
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

STAGE="$(mktemp -d "$DEST/.KeyCat-install.XXXXXX")"
ditto "$BUILT" "$STAGE/KeyCat.app"
codesign --verify --deep --strict --verbose=2 "$STAGE/KeyCat.app"

# Ask the running app to quit, then stop any remaining old instance.
osascript -e 'tell application id "com.local.keycat" to quit' >/dev/null 2>&1 || true
attempt=0
while pgrep -x KeyCat >/dev/null 2>&1 && [ "$attempt" -lt 10 ]; do
    sleep 1
    attempt=$((attempt + 1))
done
if pgrep -x KeyCat >/dev/null 2>&1; then
    pkill -TERM -x KeyCat || true
    sleep 2
fi
if pgrep -x KeyCat >/dev/null 2>&1; then
    echo "Old KeyCat is still running; installation stopped" >&2
    exit 1
fi

if [ -e "$APP" ]; then
    PREVIOUS="$DEST/.KeyCat-previous.$$"
    mv "$APP" "$PREVIOUS"
fi
mv "$STAGE/KeyCat.app" "$APP"
INSTALLED=1
codesign --verify --deep --strict --verbose=2 "$APP"

for source in "/Volumes/Macintosh SSD/开发/GitHub/KeyCat" \
              "/Volumes/Macintosh SSD/Projects.localized/GitHub/KeyCat"; do
    "$LSREGISTER" -u "$source/build/KeyCat.app" >/dev/null 2>&1 || true
    "$LSREGISTER" -u "$source/KeyCat.app" >/dev/null 2>&1 || true
done
"$LSREGISTER" -f "$APP"

# Run the installed bundle's own WKWebView/WebGL smoke probe.
SNAPSHOT="$STAGE/snapshot.png"
"$APP/Contents/MacOS/KeyCat" --snapshot "$SNAPSHOT"
[ -s "$SNAPSHOT" ] || { echo "Installed app snapshot failed" >&2; exit 1; }
open "$APP"
attempt=0
while ! pgrep -x KeyCat >/dev/null 2>&1 && [ "$attempt" -lt 10 ]; do
    sleep 1
    attempt=$((attempt + 1))
done
pgrep -x KeyCat >/dev/null 2>&1 || { echo "Installed KeyCat did not start" >&2; exit 1; }
ps -p "$(pgrep -x KeyCat | head -n 1)" -o args= | grep -F "$APP/Contents/MacOS/KeyCat" >/dev/null || {
    echo "Running KeyCat is not the SSD installation" >&2; exit 1;
}

# Replace the old build-directory login item with the installed SSD app.
osascript - "$APP" <<'APPLESCRIPT'
on run argv
    set appPath to item 1 of argv
    tell application "System Events"
        set oldItems to get every login item
        repeat with oldItem in oldItems
            if name of oldItem is "KeyCat" then delete oldItem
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
