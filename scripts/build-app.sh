#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Skybreak"
BUILD_CONFIG="${1:-release}"
# The committed release version. Override both values to build a release candidate from a clean checkout.
VERSION="${CLOUDGLIDE_VERSION:-0.3.3-alpha}"
BUILD_NUMBER="${CLOUDGLIDE_BUILD_NUMBER:-1}"
if [[ ! "$VERSION" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-((0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*)(\.(0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*))*))?$ ]]; then
  echo "Error: CLOUDGLIDE_VERSION must be MAJOR.MINOR.PATCH with an optional SemVer pre-release, such as 0.7.0-rc.1." >&2
  exit 2
fi
if [[ "${VERSION%%-*}" =~ [0-9]{10} ]]; then
  echo "Error: MAJOR, MINOR and PATCH must have at most nine digits so that installed copies can read them." >&2
  exit 2
fi
if [[ ! "$BUILD_NUMBER" =~ ^[1-9][0-9]{0,8}$ ]]; then
  echo "Error: CLOUDGLIDE_BUILD_NUMBER must be a positive integer of at most nine digits." >&2
  exit 2
fi
DIST_DIR="${SKYBREAK_DIST:-$ROOT_DIR/dist}"
APP_BUNDLE="$DIST_DIR/${APP_NAME}.app"

# Detect any prior stable (non-ad-hoc) signing authority before replacing the bundle so rebuilds
# do not silently downgrade to ad-hoc and invalidate macOS TCC permissions.
PREV_AUTHORITY=""
for EXISTING_BUNDLE in "$APP_BUNDLE" "/Applications/${APP_NAME}.app"; do
  if [[ -d "$EXISTING_BUNDLE" ]]; then
    CODESIGN_INFO="$(codesign -dvv "$EXISTING_BUNDLE" 2>&1 || true)"
    if ! grep -q '^Signature=adhoc$' <<<"$CODESIGN_INFO"; then
      PREV_AUTHORITY="$(awk -F= '/^Authority=/ {print $2; exit}' <<<"$CODESIGN_INFO")"
      if [[ -n "$PREV_AUTHORITY" ]]; then
        break
      fi
    fi
  fi
done

SIGN_IDENTITY="${CLOUDGLIDE_SIGN_IDENTITY:-}"
IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
if [[ -z "$SIGN_IDENTITY" ]]; then
  SIGN_IDENTITY="$(awk -F'"' '/Developer ID Application:/ {print $2; exit}' <<<"$IDENTITIES")"
fi
if [[ -z "$SIGN_IDENTITY" && -n "$PREV_AUTHORITY" ]]; then
  if grep -Fq "\"$PREV_AUTHORITY\"" <<<"$IDENTITIES"; then
    SIGN_IDENTITY="$PREV_AUTHORITY"
  fi
fi
if [[ -z "$SIGN_IDENTITY" && -n "$PREV_AUTHORITY" && "${CLOUDGLIDE_ALLOW_ADHOC:-0}" != "1" ]]; then
  echo "Error: existing bundle uses stable signature '$PREV_AUTHORITY', but no stable signing identity is available." >&2
  echo "Refusing to fall back to ad-hoc signing so macOS permissions are preserved. Set CLOUDGLIDE_SIGN_IDENTITY or CLOUDGLIDE_ALLOW_ADHOC=1 to override." >&2
  exit 1
fi

echo "Building Skybreak ($BUILD_CONFIG)..."
cd "$ROOT_DIR"
swift build -c "$BUILD_CONFIG"

BIN_PATH="$ROOT_DIR/.build/${BUILD_CONFIG}/cloudglide"
if [[ ! -x "$BIN_PATH" ]]; then
  BIN_PATH="$(swift build -c "$BUILD_CONFIG" --show-bin-path)/cloudglide"
fi

# Keep the previous verified app intact if the timestamp service is unavailable.
FINAL_BUNDLE="$APP_BUNDLE"
mkdir -p "$DIST_DIR"
STAGING="$(mktemp -d "$DIST_DIR/.cloudglide-build.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT
APP_BUNDLE="$STAGING/$APP_NAME.app"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/Skybreak"
chmod +x "$APP_BUNDLE/Contents/MacOS/Skybreak"
mkdir -p "$APP_BUNDLE/Contents/Frameworks" "$APP_BUNDLE/Contents/Helpers"
# The small program the browser starts to reach the app, and the extension itself.
HOST="$APP_BUNDLE/Contents/Helpers/skybreak-browser-host"
cp "$(dirname "$BIN_PATH")/skybreak-browser-host" "$HOST"
chmod +x "$HOST"
cp -RX "$ROOT_DIR/browser-extension/extension" "$APP_BUNDLE/Contents/Resources/browser-extension"
cp -X "$ROOT_DIR/browser-extension/LICENSE" "$APP_BUNDLE/Contents/Resources/browser-extension/LICENSE"
cp -RX "$(dirname "$BIN_PATH")/CTranscribe.framework" "$APP_BUNDLE/Contents/Frameworks/"
# SwiftPM stores binary artifacts under the root package identity, which it derives from the
# checkout directory name rather than the package name.
PACKAGE_IDENTITY="$(swift package show-dependencies --format json | plutil -extract identity raw -o - -)"
XCFRAMEWORK_DIR="$ROOT_DIR/.build/artifacts/$PACKAGE_IDENTITY/CTranscribe/TranscribeCpp.xcframework"
if [[ ! -d "$XCFRAMEWORK_DIR" ]]; then
  echo "Error: TranscribeCpp.xcframework not found at $XCFRAMEWORK_DIR." >&2
  exit 1
fi
cp -X "$XCFRAMEWORK_DIR"/LICENSE* "$APP_BUNDLE/Contents/Resources/"
cp -X "$ROOT_DIR/licenses/Freefall.txt" "$APP_BUNDLE/Contents/Resources/LICENSE-FREEFALL"
# Both licenses ask for their text in every copy. The name differs, because transcribe.cpp brings a LICENSE of its own.
cp -X "$ROOT_DIR/licenses/Cloudglide.txt" "$APP_BUNDLE/Contents/Resources/LICENSE-CLOUDGLIDE"
cp -X "$ROOT_DIR/LICENSE" "$APP_BUNDLE/Contents/Resources/LICENSE-SKYBREAK"
cp -X "$ROOT_DIR/THIRD_PARTY.md" "$APP_BUNDLE/Contents/Resources/"

if [[ -f "$ROOT_DIR/assets/icon.svg" ]]; then
  bash scripts/icon.sh "$APP_BUNDLE/Contents/Resources/Skybreak.icns"
fi

cat > "$APP_BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>Skybreak</string>
  <key>CFBundleExecutable</key>
  <string>Skybreak</string>
  <key>CFBundleIdentifier</key>
  <string>app.skybreak.desktop</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleIconFile</key>
  <string>Skybreak.icns</string>
  <key>CFBundleName</key>
  <string>Skybreak</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>$VERSION</string>
  <key>CFBundleVersion</key>
  <string>$BUILD_NUMBER</string>
  <key>SkybreakFixedSignature</key>
  <string>${SKYBREAK_FIXED_SIGNATURE:-0}</string>
  <key>SkybreakOfficial</key>
  <string>${SKYBREAK_OFFICIAL:-0}</string>
  <key>CloudglideBuildConfiguration</key>
  <string>$BUILD_CONFIG</string>
  <key>NSHumanReadableCopyright</key>
  <string>© 2026 Hirday Josan</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSApplicationCategoryType</key>
  <string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSMicrophoneUsageDescription</key>
  <string>Skybreak uses your microphone so you can speak naturally to your Mac assistant.</string>
  <key>NSScreenCaptureUsageDescription</key>
  <string>Skybreak views your screen to understand context and verify desktop actions.</string>
  <key>NSAccessibilityUsageDescription</key>
  <string>Skybreak uses Accessibility to inspect UI controls and perform mouse and keyboard actions when you ask.</string>
</dict>
</plist>
PLIST

# Sign with the resolved stable signing identity when available so macOS preserves
# Screen Recording / Accessibility / Microphone permissions across rebuilds and passes
# Apple notarization (which requires secure timestamps + hardened runtime on every binary).
if [[ "${SKYBREAK_LOCAL_SIGNATURE:-0}" == "1" && -n "$SIGN_IDENTITY" ]]; then
  # Skybreak's own certificate, not one from Apple. macOS ties the permissions to the certificate, so they
  # survive updates. The hardened runtime is off because it only loads frameworks signed by an Apple team.
  echo "Signing with Skybreak's own certificate"
  REQUIREMENT="=designated => identifier \"app.skybreak.desktop\" and certificate leaf = H\"$SIGN_IDENTITY\""
  codesign --force --timestamp=none --sign "$SIGN_IDENTITY" "$APP_BUNDLE/Contents/Frameworks/CTranscribe.framework"
  codesign --force --timestamp=none --identifier app.skybreak.browser-host --sign "$SIGN_IDENTITY" "$HOST"
  codesign --force --timestamp=none --entitlements "$ROOT_DIR/scripts/Cloudglide.entitlements" \
    --requirements "$REQUIREMENT" --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
elif [[ -n "$SIGN_IDENTITY" ]]; then
  echo "Signing with identity: $SIGN_IDENTITY"
  codesign --force --timestamp --options runtime --sign "$SIGN_IDENTITY" "$APP_BUNDLE/Contents/Frameworks/CTranscribe.framework"
  codesign --force --timestamp --options runtime --identifier app.skybreak.browser-host --sign "$SIGN_IDENTITY" "$HOST"
  codesign --force --deep --timestamp --options runtime --entitlements "$ROOT_DIR/scripts/Cloudglide.entitlements" --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
else
  echo "No stable signing identity found; using ad-hoc signature"
  codesign --force --timestamp=none --sign - "$APP_BUNDLE/Contents/Frameworks/CTranscribe.framework"
  codesign --force --timestamp=none --identifier app.skybreak.browser-host --sign - "$HOST"
  codesign --force --deep --entitlements "$ROOT_DIR/scripts/Cloudglide.entitlements" --sign - "$APP_BUNDLE"
fi

codesign --verify --deep --strict "$APP_BUNDLE"

if [[ -e "$FINAL_BUNDLE" ]]; then
  mv "$FINAL_BUNDLE" "$STAGING/previous.app"
fi
if ! mv "$APP_BUNDLE" "$FINAL_BUNDLE"; then
  if [[ -d "$STAGING/previous.app" ]]; then
    trap - EXIT
    mv "$STAGING/previous.app" "$FINAL_BUNDLE"
  fi
  exit 1
fi
APP_BUNDLE="$FINAL_BUNDLE"
echo "Built standalone app bundle: $APP_BUNDLE"
echo "Launch with: open \"$APP_BUNDLE\""
