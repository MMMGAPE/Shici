#!/bin/bash
set -eu
cd "$(dirname "$0")"
app="$PWD/拾词.app"
mkdir -p "$app/Contents/"{MacOS,Resources} .build
cp Info.plist "$app/Contents/"
cp Assets/PickHand.png "$app/Contents/Resources/"
if [[ ! -e "$app/Contents/Resources/AppIcon.icns" || Icon.swift -nt "$app/Contents/Resources/AppIcon.icns" || Assets/Doodle.png -nt "$app/Contents/Resources/AppIcon.icns" ]]; then
  swift Icon.swift
  iconutil -c icns .build/AppIcon.iconset -o "$app/Contents/Resources/AppIcon.icns"
fi
swiftc -swift-version 5 -target arm64-apple-macos26.0 -parse-as-library Sources/*.swift -o .build/Shici
mv .build/Shici "$app/Contents/MacOS/"
codesign --force --sign - "$app"
codesign -v "$app"
