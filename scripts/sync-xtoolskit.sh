#!/usr/bin/env bash
# Copies the shared XToolsKit package (../XToolsKit, beside this repository) into Packages/XToolsKit,
# so Direttur builds from a plain clone. Run it after changing XToolsKit, then commit the result.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE="${XTOOLSKIT_SOURCE:-$ROOT_DIR/../XToolsKit}"
TARGET="$ROOT_DIR/Packages/XToolsKit"

if [[ ! -f "$SOURCE/Package.swift" ]]; then
  echo "XToolsKit not found at $SOURCE (set XTOOLSKIT_SOURCE to its folder)." >&2
  exit 1
fi

for item in Package.swift Sources Tests README.md .gitignore; do
  rm -rf "${TARGET:?}/$item"
  cp -R "$SOURCE/$item" "$TARGET/$item"
done

commit="$(git -C "$SOURCE" rev-parse --short HEAD 2>/dev/null || echo unknown)"
if [[ -n "$(git -C "$SOURCE" status --porcelain 2>/dev/null)" ]]; then commit="$commit (with uncommitted changes)"; fi
sed -i '' -E "s/^Copied from XToolsKit commit .*/Copied from XToolsKit commit \`$commit\`./" "$TARGET/VENDORED.md"

echo "Copied XToolsKit $commit into Packages/XToolsKit. Review with git diff, then commit."
