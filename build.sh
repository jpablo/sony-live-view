#!/bin/zsh
# Builds "Sony Live View.app" next to this script. It needs only the Apple developer tools.
set -eu
cd "${0:A:h}"
app="Sony Live View.app"
mkdir -p "$app/Contents/MacOS"
target="$(uname -m)-apple-macosx15.0"
swiftc -O -swift-version 5 -target "$target" -parse-as-library -o "$app/Contents/MacOS/SonyLiveView" \
  Settings.swift Camera.swift Photo.swift Change.swift Model.swift Wire.swift Control.swift ContentView.swift App.swift &
main=$!
swiftc -O -swift-version 5 -target "$target" -o "$app/Contents/MacOS/camera-control" Wire.swift Tool/main.swift
wait $main
cat >| "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.sony-live-view</string>
  <key>CFBundleName</key><string>Sony Live View</string>
  <key>CFBundleExecutable</key><string>SonyLiveView</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.2</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSRemovableVolumesUsageDescription</key><string>macOS puts a USB camera in the group of removable volumes. The app uses this access to show the live view and to change camera settings and take photos. It reads no other files.</string>
</dict></plist>
PLIST
codesign --force -s - "$app/Contents/MacOS/camera-control"
codesign --force -s - "$app"
echo "built: $PWD/$app"
