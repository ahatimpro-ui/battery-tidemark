#!/bin/zsh
# Builds Plateau.app into ./build and installs it to ~/Applications.
set -euo pipefail
cd "${0:A:h}"
swift build -c release --product Plateau
swift build -c release --product plateau-helper
BIN=$(swift build -c release --show-bin-path)

if [[ ! -f build/AppIcon.icns ]]; then
  mkdir -p build
  swift Support/make-icon.swift build/AppIcon.iconset
  iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi

APP=build/Plateau.app
rm -rf $APP
mkdir -p $APP/Contents/MacOS $APP/Contents/Resources
cp Support/Info.plist $APP/Contents/
cp $BIN/Plateau $APP/Contents/MacOS/
cp $BIN/plateau-helper Support/install.sh Support/local.plateau.helper.plist build/AppIcon.icns $APP/Contents/Resources/
codesign --force --sign - $APP/Contents/Resources/plateau-helper
codesign --force --sign - $APP

if [[ "${1:-}" != "--no-install" ]]; then
  mkdir -p ~/Applications
  pkill -x Plateau 2>/dev/null || true
  rm -rf ~/Applications/Plateau.app
  cp -R $APP ~/Applications/
  echo "Installed ~/Applications/Plateau.app"
fi
