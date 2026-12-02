#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
app=build/ReadyBoard.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$(swift build -c release --show-bin-path)/ReadyBoard" "$app/Contents/MacOS/ReadyBoard"

cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.theodorusclarence.readyboard</string>
  <key>CFBundleName</key><string>Ready Board</string>
  <key>CFBundleExecutable</key><string>ReadyBoard</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>CFBundleURLTypes</key>
  <array><dict>
    <key>CFBundleURLName</key><string>com.theodorusclarence.readyboard</string>
    <key>CFBundleURLSchemes</key><array><string>readyboard</string></array>
  </dict></array>
</dict>
</plist>
PLIST

codesign --force --sign - "$app"
echo "Built $PWD/$app"
