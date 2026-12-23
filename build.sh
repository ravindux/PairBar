#!/bin/bash
# Builds the app into build/. Needs Xcode or its command line tools.
set -euo pipefail
cd "$(dirname "$0")"
name=PairBar   # also in Info.plist
app=build/$name.app
mkdir -p "$app/Contents/MacOS"
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos13.0" \
  Sources/*.swift -o "$app/Contents/MacOS/$name"
cp Info.plist "$app/Contents/Info.plist"

# Optional icon: a 1024 x 1024 AppIcon.png next to this script.
rm -f "$app/Contents/Resources/AppIcon.icns"
if [ -f AppIcon.png ]; then
  set=build/AppIcon.iconset
  mkdir -p "$set" "$app/Contents/Resources"
  for size in 16 32 128 256 512; do
    sips -z $size $size AppIcon.png --out "$set/icon_${size}x${size}.png" >/dev/null
    sips -z $((size * 2)) $((size * 2)) AppIcon.png --out "$set/icon_${size}x${size}@2x.png" >/dev/null
  done
  iconutil -c icns "$set" -o "$app/Contents/Resources/AppIcon.icns"
fi

# macOS keeps the Accessibility permission across builds only with a real identity.
identity=$(security find-identity -v -p codesigning | awk '/"Apple Development:/ {print $2; exit}')
codesign --force --sign "${identity:--}" "$app" || codesign --force --sign - "$app"
echo "Built $app"
