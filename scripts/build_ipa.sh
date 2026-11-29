#!/bin/bash
set -e
cd "$(dirname "$0")/.."

echo "=== Generating Xcode project ==="
python3 scripts/gen_project.py

ICON="AzureQL/Assets.xcassets/AppIcon.appiconset/icon-1024.png"
if [ ! -f "$ICON" ]; then
  echo "=== Generating app icon ==="
  swift scripts/make_icon.swift "$ICON"
fi

echo "=== Building (archive, unsigned) ==="
rm -rf build
xcodebuild archive \
  -project AzureQL.xcodeproj \
  -scheme AzureQL \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -archivePath build/AzureQL.xcarchive \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO

APP="build/AzureQL.xcarchive/Products/Applications/AzureQL.app"
echo "=== Signing with ldid ==="
ldid -SConfig/AzureQL.entitlements "$APP/AzureQL"

echo "=== Packaging IPA ==="
mkdir -p build/Payload
cp -R "$APP" build/Payload/
cd build
zip -qry AzureQL.ipa Payload
cd ..
ls -lh build/AzureQL.ipa
echo "=== Done ==="
