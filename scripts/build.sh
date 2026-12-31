#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
export MACOSX_DEPLOYMENT_TARGET=13.0
app_dir="$PWD/build/Serein.app"
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources"
cp Info.plist "$app_dir/Contents/Info.plist"
xcrun actool Resources/AppIcon.icon \
    --compile "$app_dir/Contents/Resources" \
    --app-icon AppIcon \
    --platform macosx \
    --target-device mac \
    --minimum-deployment-target 13.0 \
    --output-partial-info-plist "$PWD/build/actool-partial.plist" \
    --output-format human-readable-text >/dev/null
cp Resources/AppIcon.icns "$app_dir/Contents/Resources/AppIcon.icns"
for lproj in Resources/*.lproj; do
    rm -rf "$app_dir/Contents/Resources/${lproj:t}"
    cp -R "$lproj" "$app_dir/Contents/Resources/${lproj:t}"
done
xcrun swiftc -O -target "$(uname -m)-apple-macosx13.0" -module-name Serein Sources/*.swift -o "$app_dir/Contents/MacOS/Serein"
sign_identity="$(security find-identity -v -p codesigning 2>/dev/null | grep -m1 'Apple Development' | sed -E 's/.*"([^"]+)".*/\1/' || true)"
if [ -n "$sign_identity" ]; then
    codesign --force --options runtime --sign "$sign_identity" --identifier local.xtt.serein "$app_dir"
else
    codesign --force --sign - "$app_dir"
fi
touch "$app_dir"
codesign --verify --strict "$app_dir"
print -r -- "$app_dir"
