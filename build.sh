#!/bin/bash
set -eu
cd "$(dirname "$0")"
# Shared per-user signing identity; unconfigured Macs can still build ad hoc.
identity_file="$HOME/Library/Application Support/LocalMacApps/signing-identity"
identity="-"
if [[ -e "$identity_file" ]]; then
  identity=$(cat "$identity_file")
  if [[ ! "$identity" =~ ^[[:xdigit:]]{40}$ ]] || ! security find-identity -p codesigning | grep -Fqi "$identity"; then
    echo 'Local signing identity missing; refusing to silently change app identity.' >&2
    exit 1
  fi
fi
app="$PWD/拾词.app"
mkdir -p "$app/Contents/"{MacOS,Resources} .build
cp Info.plist "$app/Contents/"
cp Assets/PickHand.png "$app/Contents/Resources/"
if [[ ! -e "$app/Contents/Resources/AppIcon.icns" || Icon.swift -nt "$app/Contents/Resources/AppIcon.icns" || Assets/Doodle.png -nt "$app/Contents/Resources/AppIcon.icns" ]]; then
  swift Icon.swift
  iconutil -c icns .build/AppIcon.iconset -o "$app/Contents/Resources/AppIcon.icns"
fi
minimum=$(plutil -extract LSMinimumSystemVersion raw Info.plist)
for arch in arm64 x86_64; do
  swiftc -swift-version 5 -target "$arch-apple-macos$minimum" -parse-as-library Sources/*.swift -o ".build/Shici-$arch"
done
xcrun lipo -create .build/Shici-arm64 .build/Shici-x86_64 -output .build/Shici
archs=$(xcrun lipo -archs .build/Shici)
[[ " $archs " == *" arm64 "* && " $archs " == *" x86_64 "* ]] || exit 1
mv .build/Shici "$app/Contents/MacOS/"
codesign --force --timestamp=none --sign "$identity" "$app"
codesign --verify --strict --all-architectures "$app"
