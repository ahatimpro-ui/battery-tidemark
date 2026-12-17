#!/bin/zsh
# Builds "Battery Tidemark.app" into ./build and installs it to ~/Applications.
set -euo pipefail
cd "${0:A:h}"
swift build -c release --product BatteryTidemark
swift build -c release --product tidemark-helper
BIN=$(swift build -c release --show-bin-path)

if [[ ! -f build/AppIcon.icns ]]; then
  mkdir -p build
  swift Support/make-icon.swift build/AppIcon.iconset
  iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi

APP="build/Battery Tidemark.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Support/Info.plist "$APP/Contents/"
cp "$BIN/BatteryTidemark" "$APP/Contents/MacOS/"
cp "$BIN/tidemark-helper" Support/install.sh Support/local.plateau.helper.plist build/AppIcon.icns "$APP/Contents/Resources/"
# Translations: the app follows the language of macOS (English or French).
plutil -lint -s Support/*.lproj/Localizable.strings
cp -R Support/en.lproj Support/fr.lproj "$APP/Contents/Resources/"
codesign --force --sign - "$APP/Contents/Resources/tidemark-helper"
codesign --force --sign - "$APP"

if [[ "${1:-}" != "--no-install" ]]; then
  mkdir -p ~/Applications
  pkill -x BatteryTidemark 2>/dev/null || true
  # The app used to be called Plateau: remove that copy so only one app drives the helper.
  pkill -x Plateau 2>/dev/null || true
  rm -rf ~/Applications/Plateau.app
  rm -rf ~/Applications/"Battery Tidemark.app"
  cp -R "$APP" ~/Applications/
  echo "Installed ~/Applications/Battery Tidemark.app"
fi
