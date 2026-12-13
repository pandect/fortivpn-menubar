#!/bin/bash
# Builds FortiVPN.app (menu bar only, no Dock icon) with the Xcode Command
# Line Tools; Xcode itself is not needed.
#
#   ./build.sh            build into ./build/FortiVPN.app
#   ./build.sh install    build and copy it to ~/Applications
set -euo pipefail
cd "$(dirname "$0")"

command -v swiftc >/dev/null || { echo "swiftc not found: run xcode-select --install" >&2; exit 1; }

APP=build/FortiVPN.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

build_arch() {
  swiftc -O -swift-version 5 -target "$1-apple-macos11.0" \
    -o "build/FortiVPN-$1" Sources/main.swift
}

# Apple Silicon is required. Intel is added when the toolchain can still link
# it: recent Command Line Tools ship Swift's libraries for arm64 only.
build_arch arm64
slices=(build/FortiVPN-arm64)
if build_arch x86_64 2>build/x86_64.log; then
  slices+=(build/FortiVPN-x86_64)
  rm -f build/x86_64.log
else
  echo "note: Intel (x86_64) slice skipped, this toolchain cannot link it; building Apple Silicon only (details in build/x86_64.log)" >&2
fi
lipo -create -output "$APP/Contents/MacOS/FortiVPN" "${slices[@]}"
rm -f build/FortiVPN-arm64 build/FortiVPN-x86_64
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>               <string>FortiVPN</string>
  <key>CFBundleDisplayName</key>        <string>FortiVPN</string>
  <key>CFBundleIdentifier</key>         <string>com.github.pandect.fortivpn-menubar</string>
  <key>CFBundleExecutable</key>         <string>FortiVPN</string>
  <key>CFBundlePackageType</key>        <string>APPL</string>
  <key>CFBundleIconFile</key>           <string>AppIcon</string>
  <key>CFBundleShortVersionString</key> <string>0.1.0</string>
  <key>CFBundleVersion</key>            <string>1</string>
  <key>LSMinimumSystemVersion</key>     <string>11.0</string>
  <key>LSUIElement</key>                <true/>
  <key>NSHumanReadableCopyright</key>   <string>MIT License</string>
</dict>
</plist>
PLIST

# Ad hoc signature: required to run on Apple Silicon.
codesign --force --sign - "$APP"
echo "Built $APP"

if [ "${1-}" = install ]; then
  mkdir -p ~/Applications
  # Quit a running copy so the new one replaces it.
  pkill -x FortiVPN 2>/dev/null || true
  rm -rf ~/Applications/FortiVPN.app
  cp -R "$APP" ~/Applications/
  echo "Installed ~/Applications/FortiVPN.app"
  open ~/Applications/FortiVPN.app
fi
