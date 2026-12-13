#!/usr/bin/env zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_OUT_DIR="${ROOT_DIR}/build"
APP_BUNDLE="${BUILD_OUT_DIR}/SideStage.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

export CLANG_MODULE_CACHE_PATH="${TMPDIR:-/tmp}/clang-module-cache"
SWIFTPM_CACHE="${TMPDIR:-/tmp}/swiftpm-cache"
SWIFT_MOD_CACHE="${TMPDIR:-/tmp}/swift-module-cache"

echo "==> Building SideStage (Release -O)..."
cd "${ROOT_DIR}"
swift build -c release \
  --disable-sandbox \
  --cache-path "${SWIFTPM_CACHE}" \
  -Xswiftc -module-cache-path -Xswiftc "${SWIFT_MOD_CACHE}"

BIN_PATH="$(swift build -c release --disable-sandbox --cache-path "${SWIFTPM_CACHE}" --show-bin-path)/SideStage"

echo "==> Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"
cp "${BIN_PATH}" "${MACOS_DIR}/SideStage"
chmod +x "${MACOS_DIR}/SideStage"

echo "==> Rendering Liquid Glass AppIcon.icns..."
ICON_GEN_BIN="${TMPDIR:-/tmp}/sidestage_icon_gen"
swiftc -module-cache-path "${SWIFT_MOD_CACHE}" "${ROOT_DIR}/scripts/generate_icon.swift" -o "${ICON_GEN_BIN}"
"${ICON_GEN_BIN}" "${RESOURCES_DIR}/AppIcon.icns"

cat > "${CONTENTS_DIR}/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>SideStage</string>
    <key>CFBundleExecutable</key>
    <string>SideStage</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.levilansing.sidestage</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>SideStage</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticTermination</key>
    <false/>
    <key>NSSupportsSuddenTermination</key>
    <false/>
    <key>NSScreenCaptureUsageDescription</key>
    <string>SideStage uses Screen Recording to render live-updating stage thumbnails and smooth 120Hz virtual-window transitions without browser resize jitter.</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>SideStage uses Automation to identify and restore specific multi-window browser sessions into your pinned stages across restarts.</string>
</dict>
</plist>
PLIST

plutil -lint "${CONTENTS_DIR}/Info.plist"

echo "==> Ad-hoc code signing SideStage.app..."
codesign --force --deep --identifier com.levilansing.sidestage --sign - "${APP_BUNDLE}"
codesign --verify --verbose=2 "${APP_BUNDLE}"

LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -x "${LSREGISTER}" ]]; then
    "${LSREGISTER}" -f "${APP_BUNDLE}" >/dev/null 2>&1 || true
fi

if [[ "${1:-}" == "--install" ]]; then
    echo "==> Installing to /Applications/SideStage.app..."
    rm -rf "/Applications/SideStage.app"
    cp -R "${APP_BUNDLE}" "/Applications/SideStage.app"
    echo "==> Installed at /Applications/SideStage.app"
fi

echo "==> Ready: ${APP_BUNDLE}"
