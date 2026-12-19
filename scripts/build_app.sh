#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Dictate"
VERSION="${VERSION:-$(git -C "${ROOT_DIR}" describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || true)}"
VERSION="${VERSION:-0.0.0}"
# Sparkle compares CFBundleVersion, so it must count every commit: a shallow clone would ship a lower number.
if [[ "$(git -C "${ROOT_DIR}" rev-parse --is-shallow-repository)" == "true" ]]; then
    echo "Error: this is a shallow clone, so the build number would be wrong. Run 'git fetch --unshallow' first." >&2
    exit 1
fi
BUILD="$(git -C "${ROOT_DIR}" rev-list --count HEAD)"
APP_BUNDLE="${ROOT_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

echo "Building ${APP_NAME} (release)..."
cd "${ROOT_DIR}"
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/${APP_NAME}"
if [[ ! -f "${BIN_PATH}" ]]; then
    echo "Error: Binary not found at ${BIN_PATH}" >&2
    exit 1
fi

ICON_DIR="$(mktemp -d)"
trap 'rm -rf "${ICON_DIR}"' EXIT
ICONSET="${ICON_DIR}/Dictate.iconset"
mkdir -p "${ICONSET}"
for size in 16 32 128 256 512; do
    sips -z "${size}" "${size}" Assets/Dictate.png --out "${ICONSET}/icon_${size}x${size}.png" >/dev/null
    sips -z "$((size * 2))" "$((size * 2))" Assets/Dictate.png --out "${ICONSET}/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "${ICONSET}" -o "${ICON_DIR}/Dictate.icns"

echo "Packaging ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}" "${CONTENTS_DIR}/Frameworks"
cp -R "${ROOT_DIR}/Assets/libfvad" "${RESOURCES_DIR}/"
cp "${ROOT_DIR}/CHANGELOG.md" "${RESOURCES_DIR}/"
cp "${BIN_PATH}" "${MACOS_DIR}/${APP_NAME}"
cp -R "$(dirname "${BIN_PATH}")/Sparkle.framework" "${CONTENTS_DIR}/Frameworks/"
install_name_tool -add_rpath "@executable_path/../Frameworks" "${MACOS_DIR}/${APP_NAME}"
cp "${ICON_DIR}/Dictate.icns" "${RESOURCES_DIR}/"
chmod +x "${MACOS_DIR}/${APP_NAME}"
# Debug symbols hold absolute build paths (/Users/<name>/...). Drop them so the
# published app doesn't reveal the build machine's user name or folders.
strip -S "${MACOS_DIR}/${APP_NAME}"
if LC_ALL=C grep -aqF -e "${HOME}/" -e "${ROOT_DIR}/" "${MACOS_DIR}/${APP_NAME}"; then
    echo "Error: the app binary still contains a path under ${HOME}; refusing to package it." >&2
    exit 1
fi

cat > "${CONTENTS_DIR}/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>Dictate</string>
    <key>CFBundleIdentifier</key>
    <string>io.github.omnididact.Dictate</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Dictate</string>
    <key>CFBundleDisplayName</key>
    <string>Dictate</string>
    <key>CFBundleIconFile</key>
    <string>Dictate.icns</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD}</string>
    <key>SUFeedURL</key>
    <string>https://github.com/omnididact/Dictate/releases/latest/download/appcast.xml</string>
    <key>SUPublicEDKey</key>
    <string>bAnXv0OMbhCg4Xha3CVNdOggrmV/z0M5JO/Rfv/lko0=</string>
    <key>SUEnableAutomaticChecks</key>
    <true/>
    <key>SUScheduledCheckInterval</key>
    <integer>14400</integer>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>Dictate needs microphone access to transcribe your speech locally on-device with Parakeet TDT.</string>
</dict>
</plist>
EOF

SIGN_DIR="${ROOT_DIR}/.signing"
KEYCHAIN="${SIGN_DIR}/dictate.keychain-db"
if [[ ! -f "${KEYCHAIN}" ]]; then
    echo "Creating local signing certificate in ${SIGN_DIR}..."
    mkdir -p "${SIGN_DIR}"
    openssl rand -hex 16 | tr -d '\n' > "${SIGN_DIR}/keychain-password"
    chmod 600 "${SIGN_DIR}/keychain-password"
    PW="$(cat "${SIGN_DIR}/keychain-password")"
    openssl req -x509 -newkey rsa:2048 -nodes -keyout "${SIGN_DIR}/key.pem" -out "${SIGN_DIR}/cert.pem" -days 3650 \
        -subj "/CN=Dictate Local Signing" -addext "keyUsage=critical,digitalSignature" \
        -addext "extendedKeyUsage=critical,codeSigning" -addext "basicConstraints=critical,CA:false" 2>/dev/null
    openssl pkcs12 -export -legacy -inkey "${SIGN_DIR}/key.pem" -in "${SIGN_DIR}/cert.pem" \
        -out "${SIGN_DIR}/id.p12" -passout "pass:${PW}" 2>/dev/null
    security create-keychain -p "${PW}" "${KEYCHAIN}"
    security set-keychain-settings "${KEYCHAIN}"
    security unlock-keychain -p "${PW}" "${KEYCHAIN}"
    security import "${SIGN_DIR}/id.p12" -k "${KEYCHAIN}" -P "${PW}" -T /usr/bin/codesign >/dev/null
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "${PW}" "${KEYCHAIN}" >/dev/null
    rm -f "${SIGN_DIR}/key.pem" "${SIGN_DIR}/id.p12"
fi
security unlock-keychain -p "$(cat "${SIGN_DIR}/keychain-password")" "${KEYCHAIN}"
IDENTITY="$(openssl x509 -in "${SIGN_DIR}/cert.pem" -noout -fingerprint -sha1 | cut -d= -f2 | tr -d :)"

ORIGINAL_KEYCHAINS=()
while IFS= read -r line; do
    line="${line#"${line%%[![:space:]]*}"}"; line="${line#\"}"; line="${line%\"}"
    [[ -n "${line}" ]] && ORIGINAL_KEYCHAINS+=("${line}")
done < <(security list-keychains -d user)
restore_keychains() { security list-keychains -d user -s "${ORIGINAL_KEYCHAINS[@]}"; }
trap 'restore_keychains; rm -rf "${ICON_DIR}"' EXIT
security list-keychains -d user -s "${ORIGINAL_KEYCHAINS[@]}" "${KEYCHAIN}"

echo "Signing ${APP_BUNDLE} with local certificate..."
sign() { codesign --force --keychain "${KEYCHAIN}" --sign "${IDENTITY}" "$@"; }
# Inside out: Sparkle's helpers, then the framework, then the app (codesign --deep is deprecated).
SPARKLE="${CONTENTS_DIR}/Frameworks/Sparkle.framework"
SPARKLE_VERSION="$(cd "${SPARKLE}/Versions/Current" && pwd -P)"
for helper in "${SPARKLE_VERSION}"/XPCServices/*.xpc; do
    if [[ -e "${helper}" ]]; then sign --preserve-metadata=entitlements "${helper}"; fi
done
for helper in "${SPARKLE_VERSION}/Autoupdate" "${SPARKLE_VERSION}/Updater.app"; do
    if [[ -e "${helper}" ]]; then sign "${helper}"; fi
done
sign "${SPARKLE}"
sign "${APP_BUNDLE}"
restore_keychains

echo "Done! App bundle ready at: ${APP_BUNDLE}"
