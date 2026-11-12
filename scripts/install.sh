#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED_DATA_PATH="${DERIVED_DATA_PATH:-/tmp/ConductorDerived}"
APP_NAME="Conductor.app"
CONFIGURATION="${CONFIGURATION:-Release}"
BUILT_APP="$DERIVED_DATA_PATH/Build/Products/$CONFIGURATION/$APP_NAME"
INSTALLED_APP="/Applications/$APP_NAME"

if [[ ! -w /Applications ]]; then
  echo "Cannot write to /Applications. Run this script from an administrator account." >&2
  exit 1
fi

xcodebuild \
  -project "$ROOT_DIR/Conductor.xcodeproj" \
  -scheme Conductor \
  -configuration "$CONFIGURATION" \
  -derivedDataPath "$DERIVED_DATA_PATH" \
  -skipPackagePluginValidation \
  build

codesign --verify --deep --strict "$BUILT_APP"

# Quit the running app normally so the strip puts parked windows back (a hard kill skips that).
if pgrep -x Conductor >/dev/null 2>&1; then
  osascript -e 'tell application "Conductor" to quit' >/dev/null 2>&1 || pkill -TERM -x Conductor || true
  for _ in {1..50}; do
    pgrep -x Conductor >/dev/null 2>&1 || break
    sleep 0.2
  done
  if pgrep -x Conductor >/dev/null 2>&1; then
    echo "Conductor did not quit; sending it a termination signal." >&2
    pkill -TERM -x Conductor || true
    for _ in {1..25}; do
      pgrep -x Conductor >/dev/null 2>&1 || break
      sleep 0.2
    done
  fi
  if pgrep -x Conductor >/dev/null 2>&1; then
    echo "Conductor is still running; quit it by hand and run this script again." >&2
    exit 1
  fi
fi
rm -rf "$INSTALLED_APP"
ditto "$BUILT_APP" "$INSTALLED_APP"

/System/Library/Frameworks/CoreServices.framework/Versions/Current/Frameworks/LaunchServices.framework/Versions/Current/Support/lsregister \
  -f -R -trusted "$INSTALLED_APP"

codesign --verify --deep --strict "$INSTALLED_APP"
open "$INSTALLED_APP"
open -R "$INSTALLED_APP"

echo "Installed and launched $INSTALLED_APP"
