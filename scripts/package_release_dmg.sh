#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"

VERSION="${1:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)}"
if [[ -z "${VERSION:-}" ]]; then
    echo "Could not determine version from argument or Info.plist" >&2
    exit 1
fi

export MACOSX_DEPLOYMENT_TARGET=13.0
OUT_DIR="$PWD/build/release"
STAGE_DIR="$OUT_DIR/dmg-stage"
APP_DIR="$STAGE_DIR/Serein.app"
NOTARY_ZIP="$OUT_DIR/Serein-${VERSION}-notary.zip"
DMG_NAME="Serein-${VERSION}-macOS-universal.dmg"
DMG_PATH="$OUT_DIR/$DMG_NAME"
CHECKSUM_PATH="$OUT_DIR/SHA256SUMS.txt"

if [[ -z "${SIGN_ID:-}" ]]; then
    SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk '/Developer ID Application:/ {print $2; exit}' || true)"
fi
if [[ -z "${SIGN_ID:-}" ]]; then
    SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development:/ {print $2; exit}' || true)"
fi
if [[ -z "${SIGN_ID:-}" ]]; then
    SIGN_ID="-"
fi

IS_DEVELOPER_ID=0
if [[ "$SIGN_ID" != "-" ]]; then
    SIGN_DESC="$(security find-identity -v -p codesigning 2>/dev/null | grep "$SIGN_ID" | head -n 1 || true)"
    echo "Using signing identity: $SIGN_DESC"
    if [[ "$SIGN_DESC" == *"Developer ID Application:"* ]]; then
        IS_DEVELOPER_ID=1
    fi
else
    echo "Warning: No Apple signing identity found in keychain; falling back to ad-hoc signature (-)." >&2
fi

NOTARY_CONFIG_JSON="${NOTARY_CONFIG_JSON:-$HOME/.appstoreconnect/config.json}"
if [[ "${SKIP_NOTARIZATION:-0}" != "1" && -z "${NOTARY_KEY_PATH:-}" && -f "$NOTARY_CONFIG_JSON" ]]; then
    NOTARY_KEY_PATH="$(/usr/bin/python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("key_path",""))' "$NOTARY_CONFIG_JSON" 2>/dev/null || true)"
    NOTARY_KEY_ID="${NOTARY_KEY_ID:-$(/usr/bin/python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("key_id",""))' "$NOTARY_CONFIG_JSON" 2>/dev/null || true)}"
    NOTARY_ISSUER="${NOTARY_ISSUER:-$(/usr/bin/python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("issuer_id",""))' "$NOTARY_CONFIG_JSON" 2>/dev/null || true)}"
fi

CAN_NOTARIZE=0
if [[ "$IS_DEVELOPER_ID" -eq 1 && "${SKIP_NOTARIZATION:-0}" != "1" && -n "${NOTARY_KEY_PATH:-}" && -f "${NOTARY_KEY_PATH:-}" && -n "${NOTARY_KEY_ID:-}" && -n "${NOTARY_ISSUER:-}" ]]; then
    CAN_NOTARIZE=1
fi

rm -rf "$STAGE_DIR" "$NOTARY_ZIP" "$OUT_DIR/Serein-arm64" "$OUT_DIR/Serein-x86_64" "$OUT_DIR/Serein.app" "$DMG_PATH"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp Info.plist "$APP_DIR/Contents/Info.plist"
xcrun actool Resources/AppIcon.icon \
    --compile "$APP_DIR/Contents/Resources" \
    --app-icon AppIcon \
    --platform macosx \
    --target-device mac \
    --minimum-deployment-target 13.0 \
    --output-partial-info-plist "$OUT_DIR/actool-partial.plist" \
    --output-format human-readable-text >/dev/null
cp Resources/AppIcon.icns "$APP_DIR/Contents/Resources/AppIcon.icns"
for lproj in Resources/*.lproj; do
    cp -R "$lproj" "$APP_DIR/Contents/Resources/${lproj:t}"
done

echo "Compiling arm64 binary..."
xcrun swiftc -O -target arm64-apple-macosx13.0 -module-name Serein Sources/*.swift -o "$OUT_DIR/Serein-arm64"
echo "Compiling x86_64 binary..."
xcrun swiftc -O -target x86_64-apple-macosx13.0 -module-name Serein Sources/*.swift -o "$OUT_DIR/Serein-x86_64"

echo "Creating universal binary..."
lipo -create "$OUT_DIR/Serein-arm64" "$OUT_DIR/Serein-x86_64" -output "$APP_DIR/Contents/MacOS/Serein"
rm -f "$OUT_DIR/Serein-arm64" "$OUT_DIR/Serein-x86_64"
lipo -info "$APP_DIR/Contents/MacOS/Serein"

echo "Signing Serein.app..."
if [[ "$SIGN_ID" == "-" ]]; then
    codesign --force --sign - --identifier local.xtt.serein "$APP_DIR"
else
    codesign --force --options runtime --timestamp --sign "$SIGN_ID" --identifier local.xtt.serein "$APP_DIR"
fi
codesign --verify --deep --strict --verbose=2 "$APP_DIR"

NOTARIZED=0
if [[ "$CAN_NOTARIZE" -eq 1 ]]; then
    echo "Notarizing Serein.app with Apple notarytool..."
    ditto -c -k --keepParent "$APP_DIR" "$NOTARY_ZIP"
    xcrun notarytool submit "$NOTARY_ZIP" \
        --key "$NOTARY_KEY_PATH" \
        --key-id "$NOTARY_KEY_ID" \
        --issuer "$NOTARY_ISSUER" \
        --wait
    rm -f "$NOTARY_ZIP"

    echo "Stapling notarization ticket to Serein.app..."
    xcrun stapler staple "$APP_DIR"
    xcrun stapler validate "$APP_DIR"
    spctl --assess --type execute -vv "$APP_DIR"
    NOTARIZED=1
fi

# Keep a clean copy of the signed/notarized universal app at build/release/Serein.app
ditto "$APP_DIR" "$OUT_DIR/Serein.app"

ln -s /Applications "$STAGE_DIR/Applications"

echo "Creating compressed DMG at $DMG_PATH..."
hdiutil create \
    -volname "Serein ${VERSION}" \
    -srcfolder "$STAGE_DIR" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "$DMG_PATH"

if [[ "$IS_DEVELOPER_ID" -eq 1 ]]; then
    echo "Signing DMG with Developer ID..."
    codesign --force --sign "$SIGN_ID" --timestamp "$DMG_PATH"
    codesign --verify --verbose=2 "$DMG_PATH"
fi

if [[ "$NOTARIZED" -eq 1 ]]; then
    echo "Notarizing DMG with Apple notarytool..."
    xcrun notarytool submit "$DMG_PATH" \
        --key "$NOTARY_KEY_PATH" \
        --key-id "$NOTARY_KEY_ID" \
        --issuer "$NOTARY_ISSUER" \
        --wait
    echo "Stapling notarization ticket to DMG..."
    xcrun stapler staple "$DMG_PATH"
    xcrun stapler validate "$DMG_PATH"
    spctl --assess --type open --context context:primary-signature -vv "$DMG_PATH"
fi

(cd "$OUT_DIR" && shasum -a 256 "$DMG_NAME" > "$(basename "$CHECKSUM_PATH")")
rm -rf "$STAGE_DIR"

echo "=== RELEASE SUMMARY ==="
echo "NOTARIZED=$NOTARIZED"
cat "$CHECKSUM_PATH"
ls -lh "$DMG_PATH" "$CHECKSUM_PATH"
