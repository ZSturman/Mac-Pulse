#!/bin/bash
# Build, sign (Developer ID), notarize, staple and publish a Mac Pulse release.
#
#   scripts/release.sh               # build, notarize (via the Apple ID signed in to Xcode), staple, zip
#   PUBLISH=1 scripts/release.sh     # also create the GitHub Release
#   NOTARY_PROFILE=<profile> ...     # optional: notarize with a notarytool keychain profile instead
#
# Version comes from MARKETING_VERSION / CURRENT_PROJECT_VERSION in project.yml.
# Create the profile once with:
#   xcrun notarytool store-credentials <profile> --key <AuthKey.p8> --key-id <id> --issuer <issuer>
# Costs nothing beyond the existing Apple Developer membership; GitHub Releases on a public repo are free.
set -euo pipefail
cd "$(dirname "$0")/.."
TEAM_ID="${TEAM_ID:-MF8J7AY2X3}"
VERSION="$(awk -F'"' '/MARKETING_VERSION:/ {print $2; exit}' project.yml)"
BUILD="$(awk -F'"' '/CURRENT_PROJECT_VERSION:/ {print $2; exit}' project.yml)"
ARCHIVE=build/MacPulse.xcarchive
APP="$ARCHIVE/Products/Applications/Mac Pulse.app"
ZIP="build/MacPulse-$VERSION.zip"

./scripts/test.sh
rm -rf "$ARCHIVE" "$ZIP"
xcodebuild -project MacPulse.xcodeproj -scheme MacPulse -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath build/DerivedData-mac \
  -archivePath "$ARCHIVE" archive \
  CODE_SIGN_STYLE=Manual "CODE_SIGN_IDENTITY=Developer ID Application" DEVELOPMENT_TEAM="$TEAM_ID" \
  OTHER_CODE_SIGN_FLAGS=--timestamp ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO -quiet
codesign --verify --deep --strict "$APP"

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  ditto -c -k --keepParent "$APP" "$ZIP"
  xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$APP"
else
  # Xcode uploads the archive to Apple's notary service with the Apple ID signed in to Xcode.
  rm -rf build/export build/notarized
  xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist scripts/ExportOptions-notarize.plist \
    -exportPath build/export -allowProvisioningUpdates -quiet
  for _ in $(seq 1 60); do
    xcodebuild -exportNotarizedApp -archivePath "$ARCHIVE" -exportPath build/notarized >/dev/null 2>&1 && break
    sleep 20
  done
  APP="build/notarized/Mac Pulse.app"
  xcrun stapler validate "$APP"
fi
rm -f "$ZIP" && ditto -c -k --keepParent "$APP" "$ZIP"
spctl --assess --type execute --verbose "$APP"
SHA="$(shasum -a 256 "$ZIP" | awk '{print $1}')"
echo "Built $ZIP ($VERSION build $BUILD) sha256=$SHA"

if [[ "${PUBLISH:-0}" == 1 ]]; then
  TAG="v$VERSION"
  NOTES="docs/releases/$TAG.md"
  [[ -f "$NOTES" ]] || { echo "Missing release notes $NOTES" >&2; exit 1; }
  { cat "$NOTES"; printf '\n\nSHA-256 (`%s`): `%s`\n' "$(basename "$ZIP")" "$SHA"; } > build/release-notes.md
  gh release create "$TAG" "$ZIP" --title "Mac Pulse $VERSION" --notes-file build/release-notes.md
  echo "Update the Homebrew cask: version \"$VERSION\", sha256 \"$SHA\" in ZSturman/homebrew-tap Casks/mac-pulse.rb"
fi
