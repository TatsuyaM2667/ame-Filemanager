#!/bin/sh
# Build Ame-FileManager.app for macOS (AppKit window, Finder trash; no X11, Wayland or D-Bus).
#   ./install-macos.sh                     → ~/Applications/Ame-FileManager.app
#   APPS=/Applications ./install-macos.sh  → for every user
# Needs: odin (recent dev build) and FreeType (brew install freetype).
# Icons: the Symbols Nerd Font (brew install --cask font-symbols-only-nerd-font).
set -e
cd "$(dirname "$0")"
APPS="${APPS:-$HOME/Applications}"
APP="$APPS/Ame-FileManager.app"

if ! command -v odin >/dev/null 2>&1; then
    echo "error: odin not found. Get a recent build (dev-2026-08 or newer) from https://github.com/odin-lang/Odin/releases and put it on PATH." >&2
    exit 1
fi
FT_LIB="$(brew --prefix freetype 2>/dev/null)/lib"
[ -d "$FT_LIB" ] || FT_LIB=/opt/homebrew/lib

mkdir -p zig-out/bin
if ! odin build src/gui -out:zig-out/bin/ame-filemanager -o:speed -source-code-locations:none -dynamic-map-calls \
    "-extra-linker-flags:-L$FT_LIB -Wl,-dead_strip"; then
    echo "" >&2
    echo "Build failed. Usual causes: Odin too old ($(odin version 2>/dev/null)), or FreeType missing (brew install freetype)" >&2
    exit 1
fi
strip -x zig-out/bin/ame-filemanager 2>/dev/null || true

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
install -m 755 zig-out/bin/ame-filemanager "$APP/Contents/MacOS/ame-filemanager"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleName</key><string>Ame-FileManager</string>
	<key>CFBundleIdentifier</key><string>io.github.ame-filemanager</string>
	<key>CFBundleExecutable</key><string>ame-filemanager</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleVersion</key><string>1</string>
	<key>LSMinimumSystemVersion</key><string>11.0</string>
	<key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
# a locally built app: sign it ad hoc so Apple silicon runs it
codesign --force --sign - "$APP" 2>/dev/null || true
echo "Installed: $APP"
