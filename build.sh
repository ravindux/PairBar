#!/bin/bash
# Builds the app into build/. Needs Xcode or its command line tools.
# --release makes the zip for GitHub instead: Apple silicon and Intel, signed ad hoc.
set -euo pipefail
cd "$(dirname "$0")"
name=PairBar   # also in Info.plist
release=false
case "${1:-}" in
  "") ;;
  --release) release=true ;;
  *) echo "Use ./build.sh or ./build.sh --release"; exit 1 ;;
esac

if $release; then
  export TZ=UTC   # zip files store local times
  out=build/release
  archs="arm64 x86_64"
  rm -rf "$out"
else
  out=build
  archs=$(uname -m)
fi
app=$out/$name.app
mkdir -p "$app/Contents/MacOS"

binaries=()
for arch in $archs; do
  binary=$out/$name-$arch
  swiftc -O -swift-version 5 -target "$arch-apple-macos13.0" -file-prefix-map "$PWD=." \
    Sources/*.swift -o "$binary"
  binaries+=("$binary")
done
lipo -create "${binaries[@]}" -output "$app/Contents/MacOS/$name"
rm -f "${binaries[@]}"
cp Info.plist "$app/Contents/Info.plist"

# "--options runtime" below stops other programs from loading code into the app,
# which would let them use its Accessibility permission.

# Optional icon: a 1024 x 1024 AppIcon.png next to this script.
rm -f "$app/Contents/Resources/AppIcon.icns"
if [ -f AppIcon.png ]; then
  set=$out/AppIcon.iconset
  mkdir -p "$set" "$app/Contents/Resources"
  for size in 16 32 128 256 512; do
    sips -z $size $size AppIcon.png --out "$set/icon_${size}x${size}.png" >/dev/null
    sips -z $((size * 2)) $((size * 2)) AppIcon.png --out "$set/icon_${size}x${size}@2x.png" >/dev/null
  done
  iconutil -c icns "$set" -o "$app/Contents/Resources/AppIcon.icns"
fi

if $release; then
  strip -Sx "$app/Contents/MacOS/$name"
  # Ad hoc on purpose: a personal certificate would put its owner's name in the download.
  codesign --force --options runtime --sign - "$app"
  version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
  zip=build/$name-$version.zip
  rm -f "$zip"
  ditto -c -k --norsrc --noextattr --keepParent "$app" "$zip"
  echo "Built $zip"
  shasum -a 256 "$zip"
  exit 0
fi

# macOS keeps the Accessibility permission across builds only with a real identity.
identity=$(security find-identity -v -p codesigning | awk '/"Apple Development:/ {print $2; exit}')
codesign --force --options runtime --sign "${identity:--}" "$app" || codesign --force --options runtime --sign - "$app"
echo "Built $app"
