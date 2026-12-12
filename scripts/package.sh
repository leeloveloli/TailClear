#!/bin/bash
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/.." && pwd)"
cd "$project_dir"
[[ "$(uname -m)" == arm64 ]] || { echo "Build this preview on an Apple Silicon Mac."; exit 2; }
export COPYFILE_DISABLE=1
swift build -c release -j 4 -Xswiftc -file-prefix-map -Xswiftc "$project_dir=."
version="$(.build/release/AgentReap --version)"
version="${version#TailClear }"
short_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
[[ "${version%%-*}" == "$short_version" ]] || { echo "CLI and app versions differ"; exit 2; }
mkdir -p dist
work="$(mktemp -d "$project_dir/dist/build.XXXXXXXX")"
stage="$work/TailClear"
app="$stage/TailClear.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Library/LaunchAgents"
cp .build/release/AgentReap "$app/Contents/MacOS/AgentReap"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/local.agentreap.guard.plist "$app/Contents/Library/LaunchAgents/"
strip -S "$app/Contents/MacOS/AgentReap"
cp LICENSE LICENSE-UPSTREAM THIRD_PARTY.md "$app/Contents/Resources/"
if [[ -f "$project_dir/Resources/AppIcon-Dock-1024.png" ]]; then
  cp "$project_dir/Resources/AppIcon-Dock-1024.png" "$work/icon.png"
elif [[ -f "$project_dir/Resources/AppIcon-1024.png" ]]; then
  cp "$project_dir/Resources/AppIcon-1024.png" "$work/icon.png"
else
  .build/release/AgentReap --render-icon "$work/icon.png"
fi
if [[ -f "$project_dir/Resources/AppIcon-1024.png" ]]; then
  cp "$project_dir/Resources/AppIcon-1024.png" "$app/Contents/Resources/AppIcon.png"
fi
mkdir -p "$work/AppIcon.iconset"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" "$work/icon.png" --out "$work/AppIcon.iconset/icon_${size}x${size}.png" >/dev/null
  double=$((size*2))
  sips -z "$double" "$double" "$work/icon.png" --out "$work/AppIcon.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$work/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
cp scripts/install.sh "$stage/Install.command"
cp scripts/uninstall.sh "$stage/Uninstall.command"
chmod +x "$stage/Install.command" "$stage/Uninstall.command"
cp README.md LICENSE LICENSE-UPSTREAM THIRD_PARTY.md "$stage/"
identity="${AGENTREAP_SIGN_IDENTITY:--}"
if [[ "$identity" = '-' ]]; then
  /usr/libexec/PlistBuddy -c 'Add :ARServiceMode string legacy' "$app/Contents/Info.plist"
else
  /usr/libexec/PlistBuddy -c 'Add :ARServiceMode string managed' "$app/Contents/Info.plist"
fi
codesign --force --options runtime --sign "$identity" "$app"
codesign --verify --strict "$app"
archive="$project_dir/dist/TailClear-$version-macos-arm64.zip"
ditto --norsrc --noextattr --noacl -c -k --keepParent "$stage" "$work/release.zip"
mv -f "$work/release.zip" "$archive"
if [[ -e dist/TailClear ]]; then mv dist/TailClear "$work/previous"; fi
mv "$stage" dist/TailClear
(cd dist && shasum -a 256 "$(basename "$archive")" > "$(basename "$archive").sha256")
printf 'Built %s\n' "$archive"
