#!/bin/bash
# Builds build/EFIKextForkUpdater.app and its zip.
set -euo pipefail
cd "$(dirname "$0")"
NAME=EFIKextForkUpdater APP=build/EFIKextForkUpdater.app
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
sed "s/__VERSION__/$(bash scripts/release-notes.sh)/" Resources/Info.plist > "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns LICENSE "$APP/Contents/Resources/"
# The scripts are part of the program: a file inside the app could be changed by others.
{
    echo 'enum Embedded {'
    for name in efi update; do printf '    static let %s = ##"""\n' "$name"; cat "Resources/$name.sh"; echo '"""##'; done
    printf '    static let repositories = ##"""\n'; cat catalog/repositories.json; echo '"""##'
    echo '}'
} > build/Embedded.swift
xcrun swiftc -O -whole-module-optimization -swift-version 5 -parse-as-library -module-name "$NAME" \
    -target x86_64-apple-macosx13.0 -sdk "$(xcrun --show-sdk-path)" -o "$APP/Contents/MacOS/$NAME" Sources/*.swift build/Embedded.swift
xattr -cr "$APP"
codesign --force -s - "$APP"
codesign --verify --strict "$APP"
"$APP/Contents/MacOS/$NAME" --version
(cd build && ditto -c -k --keepParent "$NAME.app" "$NAME.zip" && shasum -a 256 "$NAME.zip" > "$NAME.zip.sha256")
