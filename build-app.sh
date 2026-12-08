#!/bin/bash
set -euo pipefail
project_dir="$(cd "$(dirname "$0")" && pwd)"
app_dir="${1:-$project_dir/build/CueDesk.app}"
scratch="${CUE_BUILD_DIR:-$project_dir/.build}"
swift build -c release --package-path "$project_dir" --scratch-path "$scratch"
bin_dir="$(swift build -c release --package-path "$project_dir" --scratch-path "$scratch" --show-bin-path)"
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources" "$app_dir/Contents/Helpers"
(cd "$project_dir/backend" && go build -trimpath -ldflags="-s -w" -o "$scratch/CueDeskBackend" .)
install -m 755 "$scratch/CueDeskBackend" "$app_dir/Contents/Helpers/CueDeskBackend"
codesign --force --sign - --identifier app.cuedesk.backend "$app_dir/Contents/Helpers/CueDeskBackend"
install -m 755 "$bin_dir/CueDesk" "$app_dir/Contents/MacOS/CueDesk"
cp "$project_dir/Info.plist" "$app_dir/Contents/Info.plist"
cp "$project_dir/AppIcon.icns" "$app_dir/Contents/Resources/AppIcon.icns"
codesign --force --sign - --identifier app.cuedesk.interview "$app_dir"
codesign --verify --strict "$app_dir"
echo "$app_dir"
