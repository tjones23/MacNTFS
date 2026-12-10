#!/bin/bash
# Double-clickable launcher for MacNTFS. Builds only when needed, then runs the app.
#
# This deliberately launches the bundle from its canonical build location rather
# than copying it next to the sources. The privacy grant that lets ntfs-3g open the
# device is tied to the app's identity, and for an ad-hoc signed app that largely
# means its path — running a copy from elsewhere reads as a different app and the
# grant does not follow, so mounting fails with "Operation not permitted" again.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT"

CONFIG="${CONFIG:-Release}"
APP="$ROOT/build/DerivedData/Build/Products/$CONFIG/MacNTFS.app"
BIN="$APP/Contents/MacOS/MacNTFS"

# Rebuild when the binary is missing or any source/spec file is newer than it.
needs_build=false
if [ ! -x "$BIN" ]; then
    needs_build=true
else
    while IFS= read -r src; do
        [ "$src" -nt "$BIN" ] && { needs_build=true; break; }
    done < <(find Sources Resources project.yml -type f 2>/dev/null)
fi

if [ "$needs_build" = true ]; then
    echo "Building MacNTFS ($CONFIG)…"
    # Surface only errors; the full xcodebuild log is noise for a launcher.
    if ! ./Scripts/build-app.sh > /tmp/macntfs-build.log 2>&1; then
        echo
        echo "Build failed. Last 30 lines:"
        grep -E "error:" /tmp/macntfs-build.log | head -30 || tail -30 /tmp/macntfs-build.log
        echo
        echo "Full log: /tmp/macntfs-build.log"
        exit 1
    fi
else
    echo "MacNTFS is up to date."
fi

# Replace any running copy so an old build never lingers behind the new one.
pkill -f "MacNTFS.app/Contents/MacOS/MacNTFS" 2>/dev/null || true

echo "Launching $APP"
open "$APP"

# Dismiss the Terminal window this script opened.
#
# Only when launched from Terminal.app — running it from an editor, a CI job, or
# another shell should not try to close anything.
if [ "${TERM_PROGRAM:-}" = "Apple_Terminal" ]; then
    TTY_NAME="$(tty)"
    # Detached and delayed so the script can exit first. Closing the window kills
    # this process, so osascript must outlive it; the delay also lets the shell
    # finish, which is what stops Terminal prompting about a running process.
    (
        sleep 1
        osascript <<APPLESCRIPT >/dev/null 2>&1
tell application "Terminal"
    set targetWindow to missing value
    repeat with w in windows
        repeat with t in tabs of w
            if tty of t is "$TTY_NAME" then set targetWindow to w
        end repeat
    end repeat
    if targetWindow is not missing value then
        -- Quitting outright when this is the last window, so Terminal does not
        -- linger with no windows; otherwise leave other sessions untouched.
        if (count of windows) is 1 then
            quit
        else
            close targetWindow saving no
        end if
    end if
end tell
APPLESCRIPT
    ) &
    disown 2>/dev/null || true
fi
