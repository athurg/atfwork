#!/bin/zsh
set -eu
cd "${0:A:h}"
./swift-local build -c release -debug-info-format none
bin=$(./swift-local build -c release -debug-info-format none --show-bin-path)
app="$PWD/dist/ATFWork.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/ATFWork.icns "$app/Contents/Resources/"
cp "$bin/ATFWork" "$app/Contents/MacOS/ATFWork.new"
mv -f "$app/Contents/MacOS/ATFWork.new" "$app/Contents/MacOS/ATFWork"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIconFile</key><string>ATFWork.icns</string>
<key>CFBundleIdentifier</key><string>local.atfwork.mac</string>
<key>CFBundleName</key><string>ATFWork</string>
<key>CFBundleExecutable</key><string>ATFWork</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "$app"
