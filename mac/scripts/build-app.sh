#!/bin/bash
# Build "wmux Remote.app" (release, Apple silicon) into ~/.cache/wmux-mac and ad-hoc sign it.
#   mac/scripts/build-app.sh            build + assemble
#   mac/scripts/build-app.sh --open     … and launch it
# Builds outside the project volume (exFAT sprouts ._* files that break codesign).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
pkg="$repo/mac"
out="${WMUX_MAC_OUT:-$HOME/.cache/wmux-mac}"
scratch="$out/build"
# WMUX_TEST_BUILD=1: a separate "wmux Remote Test" app (own bundle id, so its own defaults domain and
# window state) for automated test runs that must never touch the user's preferences.
display_name="wmux Remote"
if [ "${WMUX_TEST_BUILD:-}" = "1" ]; then
  out="$out/test"
  display_name="wmux Remote Test"
fi
app="$out/$display_name.app"
exe="WmuxRemote"
resbundle="WmuxRemote_WmuxRemote.bundle"
bundle_id="io.github.wmuxandroid.remote"
[ "${WMUX_TEST_BUILD:-}" = "1" ] && bundle_id="$bundle_id.test"

mkdir -p "$out"
"$here/sync-terminal-assets.sh"
"$here/sync-app-icons.sh"

echo "==> swift build (release, arm64)"
# Source paths compiled into the binary (#file in diagnostics) are rewritten to a neutral prefix,
# so the build machine's directory layout never ships.
prefix_map=(-Xswiftc -file-prefix-map -Xswiftc "$repo=wmux-client" -Xswiftc -debug-prefix-map -Xswiftc "$repo=wmux-client")
swift build -c release --arch arm64 --package-path "$pkg" --scratch-path "$scratch" --product "$exe" "${prefix_map[@]}"
bin="$(swift build -c release --arch arm64 --package-path "$pkg" --scratch-path "$scratch" --show-bin-path "${prefix_map[@]}")"
[ -x "$bin/$exe" ] || { echo "missing $bin/$exe" >&2; exit 1; }
[ -d "$bin/$resbundle" ] || { echo "missing $bin/$resbundle" >&2; exit 1; }

echo "==> assembling $app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/$exe" "$app/Contents/MacOS/$exe"
# Drop debug symbol stabs (they name the build machine's object-file paths); the app needs none.
strip -S "$app/Contents/MacOS/$exe"
# The SwiftPM resource bundle goes in Contents/Resources (the app looks there first; a bundle in the
# .app root would break code signing). ditto drops any AppleDouble files.
ditto --norsrc --noextattr "$bin/$resbundle" "$app/Contents/Resources/$resbundle"
find "$app" -name '._*' -delete

# App icon (generated once, cached).
icns="$out/AppIcon.icns"
if [ ! -f "$icns" ] || [ "$here/make-icon.swift" -nt "$icns" ]; then
  echo "==> generating icon"
  tmp="$(mktemp -d)"
  swift "$here/make-icon.swift" "$tmp/icon_1024.png"
  set_dir="$tmp/AppIcon.iconset"
  mkdir -p "$set_dir"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$tmp/icon_1024.png" --out "$set_dir/icon_${s}x${s}.png" >/dev/null
    d=$((s * 2))
    sips -z $d $d "$tmp/icon_1024.png" --out "$set_dir/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$set_dir" -o "$icns"
  rm -rf "$tmp"
fi
cp "$icns" "$app/Contents/Resources/AppIcon.icns"

# Marketing version and build number (keep in step with app/build.gradle.kts versionName/versionCode).
short_version="0.2"
version="3"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <!-- Same languages as WmuxCore/L10n (regional variants listed so AppKit's own menus pick their
       closest translation; the app's strings map them to zh-Hant / fr / es / pt). -->
  <key>CFBundleLocalizations</key><array><string>en</string><string>zh-Hans</string><string>zh-Hant</string><string>zh-HK</string><string>ko</string><string>ja</string><string>it</string><string>ru</string><string>fr</string><string>fr-CA</string><string>es</string><string>es-419</string><string>pt</string><string>pt-BR</string><string>pt-PT</string></array>
  <key>CFBundleAllowMixedLocalizations</key><false/>
  <key>CFBundleExecutable</key><string>$exe</string>
  <key>CFBundleIdentifier</key><string>$bundle_id</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>$display_name</string>
  <key>CFBundleDisplayName</key><string>$display_name</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$short_version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHumanReadableCopyright</key><string>wmux Remote — a client for wmux.</string>
  <!-- wmux web can be plain HTTP: over an SSH tunnel (127.0.0.1) or a tailnet IP (http://100.x:7681). -->
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsArbitraryLoads</key><true/>
    <key>NSAllowsLocalNetworking</key><true/>
  </dict>
</dict>
</plist>
PLIST
plutil -lint "$app/Contents/Info.plist" >/dev/null

echo "==> codesign (ad-hoc)"
xattr -cr "$app"
codesign --force --deep -s - "$app"
codesign --verify --deep --strict "$app"

echo "built: $app"
if [ "${1:-}" = "--open" ]; then open "$app"; fi
