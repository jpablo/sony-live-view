#!/bin/zsh
# Runs the tests. No test takes a photo.
#   ./test.sh          uses recorded data and a simulated camera
#   ./test.sh window   also shows the window with recorded data for a few seconds. It uses no camera.
#   ./test.sh camera   also shows the window with the camera for a few seconds. It changes no setting.
#   ./test.sh change   as "camera", and it also changes JPEG Image Size and ISO, and restores each value.
set -eu
cd "${0:A:h}"
mode="${1:-}"
case "$mode" in ""|window|camera|change) ;; *) echo "use: ./test.sh [window|camera|change]"; exit 64 ;; esac
mkdir -p .build/pictures
build() { swiftc -swift-version 5 -target "$(uname -m)-apple-macosx15.0" -o ".build/$1" "${@:2}"; }
app=(Settings.swift Camera.swift Photo.swift Change.swift Model.swift)
data=Tests/data/ilce-7m3-properties.bin

# Each part runs at the same time and writes its own report.
( build decisions Settings.swift Tests/decisions/main.swift && .build/decisions $data ) >| .build/decisions.txt 2>&1 & a=$!
( build photo Settings.swift Camera.swift Photo.swift Tests/shared/Encode.swift Tests/photo/main.swift && .build/photo $data ) >| .build/photo.txt 2>&1 & b=$!
( build change Settings.swift Camera.swift Photo.swift Change.swift Tests/shared/Encode.swift Tests/change/main.swift && .build/change $data ) >| .build/change.txt 2>&1 & d=$!
( build camera-control Wire.swift Tool/main.swift && build control $app Wire.swift Control.swift Tests/control/main.swift && .build/control .build/camera-control ) >| .build/control.txt 2>&1 & c=$!
failed=0
for part in decisions:$a photo:$b change:$d control:$c; do
  code=0; wait ${part#*:} || code=$?
  echo "== ${part%:*}"; cat .build/${part%:*}.txt
  [[ $code == 0 ]] || { failed=1; echo "FAIL  ${part%:*} stopped with exit code $code"; }
done
[[ $failed == 0 ]] || { echo "A TEST FAILED"; exit 1; }
[[ -n "$mode" ]] || exit 0
build window $app ContentView.swift Tests/window/main.swift
.build/window .build/pictures "$mode" $data
echo "pictures of the window: $PWD/.build/pictures"
