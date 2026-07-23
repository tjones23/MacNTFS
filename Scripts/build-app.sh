#!/bin/bash
# Builds MacNTFS.app from the command line.
#
# This delegates to xcodebuild rather than SwiftPM on purpose. SwiftPM can only
# produce a bare executable, which has no Info.plist and no get-task-allow
# entitlement — it cannot be debugged and does not behave like a real app.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${CONFIG:-Release}"
cd "$ROOT"

# Always regenerate. XcodeGen snapshots the source list when it runs, so a newly
# added .swift file is otherwise silently left out of the target and every
# reference to it fails with "cannot find X in scope".
echo "==> Regenerating MacNTFS.xcodeproj from project.yml"
xcodegen generate

echo "==> Building ($CONFIG)"
xcodebuild -project MacNTFS.xcodeproj -scheme MacNTFS -configuration "$CONFIG" \
    -derivedDataPath "$ROOT/build/DerivedData" build

APP="$ROOT/build/DerivedData/Build/Products/$CONFIG/MacNTFS.app"
echo "==> Built $APP"
echo "    Run it with:  open '$APP'"
