#!/bin/bash
# Copy the alternate app icons (design/icons/out/mac/<id>-1024.png) into the macOS app's resources
# as 512 px PNGs (mac/Sources/WmuxRemote/Resources/icons/<id>.png). An icon whose art is not
# rendered yet gets a generated placeholder (and a warning). Run before every build.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
src="$repo/design/icons/out/mac"
dst="$repo/mac/Sources/WmuxRemote/Resources/icons"
# Keep in sync with AppIconCatalog.ids (WmuxCore/Egg/Coverage.swift); "default" is the bundle's icon.
ids="cute cool gold silver macaron minimal sparkle neon flower fruit robot otter wheat pixel galaxy ocean"
# Placeholder markers live outside the sources (not bundled).
marks="${WMUX_MAC_OUT:-$HOME/.cache/wmux-mac}/icon-placeholders"
mkdir -p "$dst" "$marks"
missing=""
for id in $ids; do
  art="$src/$id-1024.png"
  out="$dst/$id.png"
  if [ -f "$art" ]; then
    # Refresh when the art is newer, or the current file is a placeholder.
    if [ ! -f "$out" ] || [ "$art" -nt "$out" ] || [ -f "$marks/$id" ]; then
      sips -Z 512 "$art" --out "$out" >/dev/null
      rm -f "$marks/$id"
    fi
  else
    missing="$missing $id"
    if [ ! -f "$out" ] || [ ! -f "$marks/$id" ]; then
      swift "$here/make-placeholder-icon.swift" "$out" "$id" 512
      touch "$marks/$id"
    fi
  fi
done
find "$dst" -name '._*' -delete 2>/dev/null || true
if [ -n "$missing" ]; then
  echo "warning: no art yet for:$missing (placeholders generated)" >&2
fi
echo "synced app icons -> $dst"
