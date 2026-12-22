#!/bin/bash
set -euo pipefail

project_dir="$(cd "$(dirname "$0")" && pwd)"
app_dir="$project_dir/build/屏幕常亮.app"
mkdir -p "$app_dir/Contents/MacOS"
/usr/bin/xcrun swiftc -O \
    -framework AppKit -framework CoreGraphics -framework IOKit \
    "$project_dir/main.swift" -o "$app_dir/Contents/MacOS/ScreenAwake"
/usr/bin/plutil -lint "$project_dir/Info.plist"
/usr/bin/ditto "$project_dir/Info.plist" "$app_dir/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$app_dir"
printf 'Built: %s\n' "$app_dir"
