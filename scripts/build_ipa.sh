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
echo "=== Generating loose icon PNGs (LiveContainer & co. read CFBundleIconFiles) ==="
gen_icon() { sips -z "$2" "$2" "$ICON" --out "$APP/$1" >/dev/null; }
gen_icon "AppIcon20x20@2x.png" 40
gen_icon "AppIcon20x20@3x.png" 60
gen_icon "AppIcon29x29@2x.png" 58
gen_icon "AppIcon29x29@3x.png" 87
gen_icon "AppIcon40x40@2x.png" 80
gen_icon "AppIcon40x40@3x.png" 120
gen_icon "AppIcon60x60@2x.png" 120
gen_icon "AppIcon60x60@3x.png" 180
gen_icon "AppIcon76x76@2x~ipad.png" 152
gen_icon "AppIcon83.5x83.5@2x~ipad.png" 167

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
