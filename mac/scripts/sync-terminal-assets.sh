#!/bin/bash
# Copy the shared terminal page (app/src/main/assets/terminal) into the macOS app's resources.
# The Android app owns the page; the Mac app bundles an identical copy. Run before every build.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
src="$repo/app/src/main/assets/terminal"
dst="$repo/mac/Sources/WmuxRemote/Resources/terminal"
[ -f "$src/index.html" ] || { echo "missing $src/index.html" >&2; exit 1; }
mkdir -p "$dst"
# Remove everything but .keep, then copy fresh (no AppleDouble ._* files from exFAT volumes).
find "$dst" -mindepth 1 -maxdepth 1 ! -name .keep -exec rm -rf {} +
COPYFILE_DISABLE=1 rsync -a --exclude '._*' --exclude '.DS_Store' "$src/" "$dst/"
find "$dst" -name '._*' -delete 2>/dev/null || true
echo "synced terminal assets -> $dst"
