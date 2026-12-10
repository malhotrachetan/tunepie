#!/bin/zsh
# Build a Release copy of Tunepie and install it to /Applications.
set -e
cd "$(dirname "$0")/.."
xcodegen generate -q
xcodebuild -project Tunepie.xcodeproj -scheme Tunepie -configuration Release \
  -derivedDataPath build/DerivedData build 2>&1 | grep -E "error:|BUILD" | grep -v appintents
pkill -x Tunepie 2>/dev/null || true
sleep 0.5
rm -rf /Applications/Tunepie.app
cp -R build/DerivedData/Build/Products/Release/Tunepie.app /Applications/
open /Applications/Tunepie.app
echo "Installed /Applications/Tunepie.app"
