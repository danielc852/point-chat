#!/bin/sh
# Builds build/PointChat.app from the Swift package. Run from anywhere.
set -e
cd "$(dirname "$0")/.."
swift build -c release
APP="build/PointChat.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/PointChat "$APP/Contents/MacOS/PointChat"
cp Info.plist "$APP/Contents/Info.plist"
# The app's identifier: macOS keeps the app's settings and its two permissions under it. It is
# "local.pointchat" unless POINTCHAT_BUNDLE_ID names another, here or in local.env (a file that
# stays on this Mac: git leaves it out).
[ -f local.env ] && . ./local.env
ID="${POINTCHAT_BUNDLE_ID:-local.pointchat}"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $ID" "$APP/Contents/Info.plist"
# macOS ties the Accessibility and Screen Recording permissions to who signed the app. With the
# local certificate "Point & Chat Local Signing" in the login keychain (README: Permissions) the
# signer is the same after every rebuild, so the permissions stay. Without it the app is signed
# "ad hoc": every build counts as a new app and both permissions must be given again.
SIGNER="Point & Chat Local Signing"
if security find-identity -p codesigning | grep -q "\"$SIGNER\""; then
  codesign --force --sign "$SIGNER" --identifier "$ID" "$APP"
  echo "Signed with the local certificate: permissions are kept."
else
  codesign --force --sign - --identifier "$ID" "$APP"
  echo "Signed ad hoc (no local certificate): turn both permissions off and on again."
fi
echo "Built $(pwd)/$APP ($ID)"
