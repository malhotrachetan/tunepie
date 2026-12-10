#!/bin/zsh
# Build Tunepie (Debug) and relaunch it. Pass --demo to use sample data.
set -e
cd "$(dirname "$0")/.."
xcodegen generate -q
xcodebuild -project Tunepie.xcodeproj -scheme Tunepie -configuration Debug \
  -derivedDataPath build/DerivedData build 2>&1 | grep -E "error:|BUILD" | grep -v appintents
pkill -x Tunepie 2>/dev/null || true
sleep 0.5
open -n build/DerivedData/Build/Products/Debug/Tunepie.app --args "$@"
