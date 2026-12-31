#!/bin/zsh
# Runs the tests.
#   ./test.sh          checks the decisions with recorded data. It uses no camera.
#   ./test.sh camera   also shows the window with the camera for a few seconds. It changes no setting.
#   ./test.sh change   as "camera", and it also changes JPEG Image Size and ISO, and restores each value.
set -eu
cd "${0:A:h}"
mode="${1:-}"
case "$mode" in ""|camera|change) ;; *) echo "use: ./test.sh [camera|change]"; exit 64 ;; esac
mkdir -p .build/pictures
target="$(uname -m)-apple-macosx15.0"
swiftc -swift-version 5 -target "$target" -o .build/decisions Settings.swift Tests/decisions/main.swift
.build/decisions Tests/data/ilce-7m3-properties.bin
[[ -n "$mode" ]] || exit 0
swiftc -swift-version 5 -target "$target" -o .build/window Settings.swift Camera.swift Model.swift ContentView.swift Tests/window/main.swift
.build/window .build/pictures "$mode"
echo "pictures of the window: $PWD/.build/pictures"
