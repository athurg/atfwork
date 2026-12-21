#!/bin/zsh
set -eu
cd "${0:A:h}"
case "${1:-release}" in
    release) name=ATFWork; identifier=local.atfwork.mac; icon=ATFWork ;;
    dev) name="ATFWorkDev"; identifier=local.atfwork.mac.dev; icon=ATFWorkDev ;;
    *) echo "用法: ./build.sh [release|dev]" >&2; exit 2 ;;
esac
./swift-local build -c release -debug-info-format none
bin=$(./swift-local build -c release -debug-info-format none --show-bin-path)
revision=$(git rev-parse HEAD 2>/dev/null || true)
version=2.3.1
if [[ "${GITHUB_REF_TYPE:-}" == tag && "${GITHUB_REF_NAME:-}" =~ '^v?[0-9]+[.][0-9]+[.][0-9]+$' ]]; then
    version=${GITHUB_REF_NAME#v}
fi
package_app() {
    local name="$1" identifier="$2" icon="$3" executable="$4"
    local app="$PWD/dist/$name.app"
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    cp "Resources/$icon.icns" "$app/Contents/Resources/ATFWork.icns"
    if [[ "$executable" == ATFWork ]]; then
        cp -R Resources/Mermaid "$app/Contents/Resources/"
    fi
    cp "$bin/$executable" "$app/Contents/MacOS/$executable.new"
    mv -f "$app/Contents/MacOS/$executable.new" "$app/Contents/MacOS/$executable"
    if [[ "$executable" == ATFWork ]]; then
        local helper="$app/Contents/Helpers/UpdateHelper"
        mkdir -p "$app/Contents/Helpers"
        cp "$bin/UpdateHelper" "$helper.new"
        codesign --force --sign - "$helper.new"
        mv -f "$helper.new" "$helper"
        codesign --verify --strict "$helper"
    fi
    cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIconFile</key><string>ATFWork.icns</string>
<key>CFBundleIdentifier</key><string>$identifier</string>
<key>CFBundleName</key><string>$name</string>
<key>CFBundleDisplayName</key><string>$name</string>
<key>LSMultipleInstancesProhibited</key><true/>
<key>CFBundleExecutable</key><string>$executable</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>ATFWorkRevision</key><string>$revision</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
    codesign --force --sign - "$app"
    codesign --verify --deep --strict "$app"
    echo "$app"
}

package_app "$name" "$identifier" "$icon" ATFWork
if [[ "${1:-release}" == dev ]]; then
    package_app "RestartATFWorkDev" local.atfwork.mac.restartdev ATFWorkDev RestartDev
fi
