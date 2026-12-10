#!/usr/bin/env bash
# Builds build/Zirbam.ipa. Runs on macOS only (GitHub Actions runner). Needs Xcode + XcodeGen.
#
# The .ipa is unsigned/ad-hoc signed ("-"), which is NOT installable as-is.
# AltStore re-signs it with the user's Apple ID when installing.
set -euo pipefail
cd "$(dirname "$0")/.."

mkdir -p build
xcodegen generate

xcodebuild \
  -project Zirbam.xcodeproj \
  -scheme Zirbam \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build 2>&1 | tee build/xcodebuild.log | grep -E "error:|warning: .*Zirbam|BUILD (SUCCEEDED|FAILED)" || true

# grep/tee hide xcodebuild's exit code, so check the result explicitly.
APP="build/DerivedData/Build/Products/Release-iphoneos/Zirbam.app"
if [ ! -d "$APP" ] || ! grep -q "BUILD SUCCEEDED" build/xcodebuild.log; then
  echo "Build failed. Full log: build/xcodebuild.log"
  exit 1
fi

codesign --force --sign - "$APP"

rm -rf build/Payload build/Zirbam.ipa
mkdir -p build/Payload
cp -R "$APP" build/Payload/
(cd build && zip -qry Zirbam.ipa Payload)
echo "Built build/Zirbam.ipa ($(du -h build/Zirbam.ipa | cut -f1))"
