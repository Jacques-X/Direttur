#!/bin/zsh
set -euo pipefail

# Packages an exported, Developer-ID-signed Direttur.app into a
# distributable Direttur.dmg, and optionally notarizes + staples it.
#
# Usage:
#   ./scripts/make-dmg.sh
#     Packages $EXPORT_DIR/Direttur.app (default: .build/Export/Direttur.app)
#     into Direttur.dmg at the project root.
#
#   APP_PATH=/path/to/Direttur.app ./scripts/make-dmg.sh
#     Package a specific exported .app instead.
#
#   NOTARIZE=1 APPLE_ID=you@example.com TEAM_ID=ABCDE12345 ./scripts/make-dmg.sh
#     Also notarize and staple the resulting dmg. Requires that you've
#     already stored an app-specific password in the keychain, e.g.:
#       xcrun notarytool store-credentials AC_PASSWORD \
#         --apple-id you@example.com --team-id ABCDE12345 --password ****
#     (override the keychain profile name with AC_PASSWORD_PROFILE)
#
# Prerequisite: an Archive -> Distribute App -> Developer ID export from
# Xcode (Product -> Archive), producing a signed Direttur.app. This
# script does not create the archive itself.

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Direttur"
EXPORT_DIR="${EXPORT_DIR:-$ROOT_DIR/.build/Export}"
APP_PATH="${APP_PATH:-$EXPORT_DIR/$APP_NAME.app}"
STAGING_DIR="${STAGING_DIR:-$ROOT_DIR/.build/dmg-staging}"
DMG_PATH="${DMG_PATH:-$ROOT_DIR/$APP_NAME.dmg}"

if [[ ! -d "$APP_PATH" ]]; then
  echo "Error: no app found at $APP_PATH" >&2
  echo "" >&2
  echo "Export a Developer ID build first:" >&2
  echo "  Xcode -> Product -> Archive -> Organizer -> Distribute App -> Developer ID -> Export" >&2
  echo "Then either export to $EXPORT_DIR, or point this script at it with:" >&2
  echo "  APP_PATH=/path/to/Direttur.app ./scripts/make-dmg.sh" >&2
  exit 1
fi

echo "Verifying code signature of $APP_PATH..."
codesign --verify --deep --strict "$APP_PATH"

echo "Staging dmg contents..."
rm -rf "$STAGING_DIR"
mkdir -p "$STAGING_DIR"
ditto "$APP_PATH" "$STAGING_DIR/$APP_NAME.app"
ln -s /Applications "$STAGING_DIR/Applications"

rm -f "$DMG_PATH"

if command -v create-dmg >/dev/null 2>&1; then
  echo "Building dmg with create-dmg..."
  # XTools DMG background (made by XToolsKit/scripts/make_assets.py). A HiDPI TIFF when the
  # @2x image and tiffutil are there, so the window is sharp on Retina displays.
  BACKGROUND="$ROOT_DIR/scripts/dmg-background.png"
  if [[ -f "$ROOT_DIR/scripts/dmg-background@2x.png" ]] && command -v tiffutil >/dev/null 2>&1; then
    tiffutil -cathidpicheck "$BACKGROUND" "$ROOT_DIR/scripts/dmg-background@2x.png" \
      -out "$ROOT_DIR/.build/dmg-background.tiff" && BACKGROUND="$ROOT_DIR/.build/dmg-background.tiff"
  fi
  create-dmg \
    --volname "$APP_NAME" \
    --background "$BACKGROUND" \
    --window-size 660 400 \
    --icon-size 100 \
    --icon "$APP_NAME.app" 165 200 \
    --app-drop-link 495 200 \
    "$DMG_PATH" \
    "$STAGING_DIR" || true
else
  echo "create-dmg not found (brew install create-dmg for a nicer layout);" \
    "falling back to plain hdiutil..."
  hdiutil create \
    -volname "$APP_NAME" \
    -srcfolder "$STAGING_DIR" \
    -ov -format UDZO \
    "$DMG_PATH"
fi

if [[ ! -f "$DMG_PATH" ]]; then
  echo "Error: $DMG_PATH was not created." >&2
  exit 1
fi

rm -rf "$STAGING_DIR"
echo "Created $DMG_PATH"

if [[ "${NOTARIZE:-0}" == "1" ]]; then
  : "${APPLE_ID:?Set APPLE_ID to notarize, e.g. APPLE_ID=you@example.com}"
  : "${TEAM_ID:?Set TEAM_ID to notarize, e.g. TEAM_ID=ABCDE12345}"
  AC_PASSWORD_PROFILE="${AC_PASSWORD_PROFILE:-AC_PASSWORD}"

  echo "Submitting $DMG_PATH for notarization..."
  xcrun notarytool submit "$DMG_PATH" \
    --apple-id "$APPLE_ID" \
    --team-id "$TEAM_ID" \
    --password "@keychain:$AC_PASSWORD_PROFILE" \
    --wait

  echo "Stapling notarization ticket..."
  xcrun stapler staple "$DMG_PATH"

  echo "Notarized and stapled $DMG_PATH"
fi
