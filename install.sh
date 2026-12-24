#!/bin/sh
# Build and install Ame-FileManager (Linux, FreeBSD, OpenBSD, NetBSD; Wayland or X11).
#   ./install.sh                 → ~/.local, and make it the default file manager
#   PREFIX=/usr/local sudo -E ./install.sh   → system-wide
#   NO_DEFAULT=1 ./install.sh    → don't change the default file manager
#   BACKEND=x11 ./install.sh     → the X11 build (chosen by itself when there is no Wayland)
# Needs: odin (recent dev build), freetype2, bsdtar (libarchive), and wayland + libxkbcommon
# (Wayland build) or libX11 + libXext (X11 build). Each build links only its own.
set -e
cd "$(dirname "$0")"
PREFIX="${PREFIX:-$HOME/.local}"

SLIM="-Wl,--gc-sections -Wl,-s"
# smaller binary: no file/line strings in it, unused code dropped, no symbol table
LINK="-extra-linker-flags:$SLIM"
case "$(uname -s)" in
Darwin) echo "macOS: use ./install-macos.sh (it builds Ame-FileManager.app)" >&2; exit 1 ;;
FreeBSD) LINK="-extra-linker-flags:-L/usr/local/lib $SLIM" ;; # ports install libs under /usr/local
OpenBSD) LINK="-extra-linker-flags:-L/usr/local/lib -L/usr/X11R6/lib $SLIM" ;;
NetBSD)  LINK="-extra-linker-flags:-L/usr/pkg/lib -L/usr/X11R7/lib -Wl,-R/usr/pkg/lib -Wl,-R/usr/X11R7/lib $SLIM" ;;
esac
if [ -z "$BACKEND" ]; then
    if [ -z "$WAYLAND_DISPLAY" ] && [ -n "$DISPLAY" ]; then BACKEND=x11; else BACKEND=wayland; fi
fi
DEFINE="-define:X11=false"
[ "$BACKEND" = x11 ] && DEFINE="-define:X11=true"

if ! command -v odin >/dev/null 2>&1; then
    echo "error: odin not found. Get a recent build (dev-2026-08 or newer) from https://github.com/odin-lang/Odin/releases and put it on PATH." >&2
    exit 1
fi

mkdir -p zig-out/bin
# GUI: pure Odin (Wayland + FreeType + xkbcommon, or X11 + FreeType)
echo "Building the $BACKEND version"
if ! odin build src/gui -out:zig-out/bin/ame-filemanager -o:speed -source-code-locations:none -dynamic-map-calls "$DEFINE" "$LINK"; then
    echo "" >&2
    echo "Build failed. Usual causes:" >&2
    echo "  - Odin too old ($(odin version 2>/dev/null)); dev-2026-08 or newer is needed" >&2
    echo "  - missing development packages for wayland, libxkbcommon or freetype — or libX11 / libXext for BACKEND=x11 (see README: Install)" >&2
    exit 1
fi

# CLI (optional): written for Zig 0.13 exactly
ZIG="${ZIG:-zig}"
[ -x "$HOME/.cache/ame-shell/toolchain/zig-linux-x86_64-0.13.0/zig" ] && ZIG="$HOME/.cache/ame-shell/toolchain/zig-linux-x86_64-0.13.0/zig"
if command -v "$ZIG" >/dev/null 2>&1 && "$ZIG" version | grep -q '^0\.13\.'; then
    mkdir -p zig-cache
    rm -f zig-cache/libgfcore.a
    odin build src/core -build-mode:static -no-entry-point -o:speed -out:zig-cache/libgfcore.a
    "$ZIG" build -Doptimize=ReleaseSafe
else
    echo "note: Zig 0.13 not found, skipping gf-cli (the GUI does not need it)"
fi

# BSD install(1) has no -D, so create directories first
mkdir -p "$PREFIX/bin" "$PREFIX/share/applications" "$PREFIX/share/icons/hicolor/scalable/apps"
# earlier versions were installed as gf-gui / glassfilee.desktop
rm -f "$PREFIX/bin/gf-gui" "$PREFIX/share/applications/glassfilee.desktop"
install -m 644 assets/ame-filemanager.svg "$PREFIX/share/icons/hicolor/scalable/apps/ame-filemanager.svg"
command -v gtk-update-icon-cache >/dev/null 2>&1 && gtk-update-icon-cache -q -t "$PREFIX/share/icons/hicolor" 2>/dev/null || true
install -m 755 zig-out/bin/ame-filemanager "$PREFIX/bin/ame-filemanager"
[ -f zig-out/bin/gf-cli ] && install -m 755 zig-out/bin/gf-cli "$PREFIX/bin/gf-cli"
# absolute Exec: ~/.local/bin is not on every desktop session's PATH (Debian, some display managers)
sed "s|^Exec=ame-filemanager|Exec=$PREFIX/bin/ame-filemanager|" ame-filemanager.desktop > "$PREFIX/share/applications/ame-filemanager.desktop"
chmod 644 "$PREFIX/share/applications/ame-filemanager.desktop"
command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database "$PREFIX/share/applications" || true

if [ -z "$NO_DEFAULT" ]; then
    # default for folders (also used by browsers' "show in folder" fallbacks and xdg-open)
    if command -v xdg-mime >/dev/null 2>&1; then
        xdg-mime default ame-filemanager.desktop inode/directory
    else
        cfg="${XDG_CONFIG_HOME:-$HOME/.config}/mimeapps.list"
        mkdir -p "$(dirname "$cfg")"
        touch "$cfg"
        grep -q '^\[Default Applications\]' "$cfg" || printf '[Default Applications]\n' >> "$cfg"
        awk '!/^inode\/directory=/ {print} /^\[Default Applications\]$/ {print "inode/directory=ame-filemanager.desktop"}' "$cfg" > "$cfg.tmp" && mv "$cfg.tmp" "$cfg"
    fi
    echo "Ame-FileManager is now the default file manager (undo: NO_DEFAULT=1 and set another app with xdg-mime)"
fi

# file chooser for other apps ("upload" / "save as" in browsers…) through xdg-desktop-portal
if [ -z "$NO_PORTAL" ]; then
    mkdir -p "$PREFIX/share/dbus-1/services"
    sed "s|@BIN@|$PREFIX/bin/ame-filemanager|" packaging/portal/org.freedesktop.impl.portal.desktop.amefm.service \
        > "$PREFIX/share/dbus-1/services/org.freedesktop.impl.portal.desktop.amefm.service"
    # "show in folder" from browsers and editors (org.freedesktop.FileManager1)
    sed "s|@BIN@|$PREFIX/bin/ame-filemanager|" packaging/portal/org.freedesktop.FileManager1.service \
        > "$PREFIX/share/dbus-1/services/org.freedesktop.FileManager1.service"
    pdir=/usr/share/xdg-desktop-portal/portals   # xdg-desktop-portal reads .portal files only here
    if [ -w "$pdir" ]; then
        install -m 644 packaging/portal/amefm.portal "$pdir/amefm.portal"
    elif [ ! -f "$pdir/amefm.portal" ]; then
        echo "File chooser: run once as root →  sudo install -m 644 packaging/portal/amefm.portal $pdir/"
    fi
    # prefer it for FileChooser in every portals.conf the user has (create one if none)
    cdir="${XDG_CONFIG_HOME:-$HOME/.config}/xdg-desktop-portal"
    mkdir -p "$cdir"
    ls "$cdir"/*portals.conf >/dev/null 2>&1 || printf '[preferred]\n' > "$cdir/portals.conf"
    for c in "$cdir"/*portals.conf; do
        grep -q '^\[preferred\]' "$c" || printf '[preferred]\n' >> "$c"
        awk '!/^org\.freedesktop\.impl\.portal\.FileChooser=/ {print} /^\[preferred\]$/ {print "org.freedesktop.impl.portal.FileChooser=amefm"}' "$c" > "$c.tmp" && mv "$c.tmp" "$c"
    done
    echo "File chooser installed (takes effect after logging in again; undo: NO_PORTAL=1, remove the FileChooser= line in $cdir)"
fi

echo "Installed: $PREFIX/bin/ame-filemanager"
