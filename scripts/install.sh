#!/bin/zsh
# Builds Direttur and installs Direttur.app in /Applications, then opens it.
#
#   ./scripts/install.sh
#
# Needs Xcode and XcodeGen (brew install xcodegen). XToolsKit is in Packages/XToolsKit.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED_DATA_PATH="${DERIVED_DATA_PATH:-/tmp/DiretturDerived}"
APP_NAME="Direttur.app"
CONFIGURATION="${CONFIGURATION:-Release}"
BUILT_APP="$DERIVED_DATA_PATH/Build/Products/$CONFIGURATION/$APP_NAME"
INSTALLED_APP="/Applications/$APP_NAME"

if [[ ! -w /Applications ]]; then
  echo "Cannot write to /Applications. Run this script from an administrator account." >&2
  exit 1
fi
if ! command -v xcodegen >/dev/null 2>&1; then
  echo "XcodeGen not found. Run: brew install xcodegen" >&2
  exit 1
fi
if [[ ! -f "$ROOT_DIR/Packages/XToolsKit/Package.swift" ]]; then
  echo "Packages/XToolsKit is missing. It holds the shared XTools look (see scripts/sync-xtoolskit.sh)." >&2
  exit 1
fi

# The Xcode project is generated from project.yml (it is not kept after the rename from Conductor).
(cd "$ROOT_DIR" && xcodegen generate --quiet)

xcodebuild \
  -project "$ROOT_DIR/Direttur.xcodeproj" \
  -scheme Direttur \
  -configuration "$CONFIGURATION" \
  -derivedDataPath "$DERIVED_DATA_PATH" \
  -skipPackagePluginValidation \
  build

codesign --verify --deep --strict "$BUILT_APP"

# Quit the running app normally so the strip puts parked windows back (a hard kill skips that).
if pgrep -x Direttur >/dev/null 2>&1; then
  osascript -e 'tell application "Direttur" to quit' >/dev/null 2>&1 || pkill -TERM -x Direttur || true
  for _ in {1..50}; do
    pgrep -x Direttur >/dev/null 2>&1 || break
    sleep 0.2
  done
  if pgrep -x Direttur >/dev/null 2>&1; then
    echo "Direttur did not quit; sending it a termination signal." >&2
    pkill -TERM -x Direttur || true
    for _ in {1..25}; do
      pgrep -x Direttur >/dev/null 2>&1 || break
      sleep 0.2
    done
  fi
  if pgrep -x Direttur >/dev/null 2>&1; then
    echo "Direttur is still running; quit it by hand and run this script again." >&2
    exit 1
  fi
fi
# Direttur used to be called Conductor. Two copies would both remap keys and move windows, so the old
# one is quit first (Direttur moves its settings across on first launch).
if pgrep -x Conductor >/dev/null 2>&1; then
  echo "Quitting the old Conductor app…"
  osascript -e 'tell application id "com.conductor.Conductor" to quit' >/dev/null 2>&1 || pkill -TERM -x Conductor || true
  for _ in {1..50}; do
    pgrep -x Conductor >/dev/null 2>&1 || break
    sleep 0.2
  done
fi

rm -rf "$INSTALLED_APP"
ditto "$BUILT_APP" "$INSTALLED_APP"

/System/Library/Frameworks/CoreServices.framework/Versions/Current/Frameworks/LaunchServices.framework/Versions/Current/Support/lsregister \
  -f -R -trusted "$INSTALLED_APP"

codesign --verify --deep --strict "$INSTALLED_APP"
open "$INSTALLED_APP"
open -R "$INSTALLED_APP"

echo "Installed and launched $INSTALLED_APP"

if [[ -d /Applications/Conductor.app ]]; then
  echo ""
  echo "The old /Applications/Conductor.app is still there. Once Direttur has opened, move Conductor to the Trash"
  echo "and remove it from Login Items, Accessibility and Input Monitoring in System Settings."
  echo "Direttur needs Accessibility and Input Monitoring granted once (it has a new bundle ID)."
fi
