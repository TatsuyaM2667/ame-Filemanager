# Ame-FileManager

**English** | [日本語](README.ja.md)

A translucent, GNOME Files–style file manager written in pure **Odin**, with Filee-style
drag-to-convert built in. It talks to the window system directly — Wayland, X11, AppKit on macOS
or Win32 on Windows; no GTK, no SDL, no GPU context — so it idles at **0% CPU and about 20–35 MB of
RAM** (most of it is the window's own pixels). Each build carries only its own system's code and
libraries: the Wayland build has no X11 in it, the macOS one no D-Bus, the Windows one no POSIX.

## Features

- **GNOME Files look**: sidebar (Home, Documents, Downloads, Pictures, Videos, Trash, Computer),
  back/forward, breadcrumb path bar, icon and list views, sorting, rubber-band selection,
  right-click menus, rename / new-folder dialogs. Translucent background like the ame-shell terminal.
- **Tabs, always on** like a browser: `+` button, Ctrl+T / Ctrl+W / Ctrl+Tab, middle-click a folder.
- **Convert like Filee**: Ctrl+drag files (or right-click → 変換…, Ctrl+E) and a donut of formats
  swirls open at the cursor; drop on a slice. The result is written next to the original while a
  progress ring spins on its icon. Uses whatever is installed: ffmpeg (images / video / audio),
  pandoc (documents), LibreOffice (office → PDF), ImageMagick (image → PDF), bsdtar (archives).
- **Archives**: right-click → ここに展開 for zip, tar.gz/xz/zst/bz2/lz4, 7z, rar, iso, deb, rpm…
  (via bsdtar) and single .gz/.xz/.zst/.bz2/.lz4 files; 圧縮… creates .zip / .tar.gz / .tar.xz / .7z.
  Runs in the background.
- **Quick preview** (Space): images, video frames and text zoom out of the icon; ←/→ to browse.
- **Search** filters the folder instantly and walks subfolders in the background.
- **Trash** (freedesktop spec, shared with GNOME): move, restore, empty.
- **Clipboard shared with other apps** (GNOME / KDE / browsers).
- **Thumbnails** for photos, videos, PDFs (first page) and SVGs (ffmpeg / poppler / librsvg, shared
  GNOME cache, only what is on screen).
- **Split view** (F3, Tab switches panes).
- **Drag & drop you can see**: the dragged items lift into a stack of cards with a count badge that
  springs after the pointer; folders, sidebar places, drives, Trash and tags light up as drop targets;
  a label tells what will happen (move / copy / trash / tag — Ctrl copies, Shift moves); hovering a
  folder or tab for a moment opens it; the list scrolls at the edges; on drop the cards fly into the
  target. Works between panes and with other apps.
- **Background copy/move** with a progress panel, pause and cancel; big copies to the same disk wait
  their turn instead of fighting over it; **undo** (Ctrl+Z, or the toast's
  元に戻す button) for trash, rename, move, copy and new folder.
- **Auto-refresh**: changes made by other programs appear immediately (inotify / kqueue).
- **Auto-convert folders** (Filee's watch): right-click a folder's background → 自動変換を設定…
  and every file that arrives is converted.
- **Donut back face**: press Tab (or scroll) on the convert donut for rotate, mirror, grayscale,
  shrink, square crop, remove audio, normalize volume, zip… The ring shows real ffmpeg progress.
- **Music player**: click a song and it plays at once in an Apple Music–style bar; the queue includes
  subfolders (right-click a folder → 音楽を再生). The full-screen Now Playing view shows synced lyrics
  from a same-name `.lrc` and plays a same-name `.mp4` as the music video. Songs with embedded cover
  art show it as their icon.
- **Viewer for every file**: images (zoom / pan), PDF (pages), video, SVG, text and code, Office /
  EPUB text, archive listings, font samples, and a hex dump for everything else.
- **Sorting, grouping & filtering**: 9 keys (name, modified, created, accessed, size, type, extension,
  tag, language — a folder's language / framework badge or a file's logo),
  ascending / descending, folders first, and groups with headers (type, date, size, extension, tag,
  first letter, language), and 言語で絞り込み… to show only one language / framework. Each folder
  remembers its own order.
- **Language & framework icons**: source files show their language logo (Python, Rust, TypeScript,
  Go, Odin, …) and PDFs the Acrobat logo; project folders get a badge for the framework found in
  their manifest — React, Next.js, Vue, Svelte, Angular, Yew, Leptos, Dioxus, Tauri, Django,
  Flutter, Rails, Laravel and more. About 80 real logos (mostly [Simple Icons](https://simpleicons.org),
  see `assets/icons/SOURCES.md`) are compiled in and drawn by a small SVG rasterizer written in Odin.
- **Standard folders first**: Desktop, Documents, Downloads, Music, Pictures and Videos stay at the
  top in any sort order, in the sidebar's order.
- **Tags like iPad**: create named tags in any color (24 swatches, or a hue / saturation picker);
  a tagged folder takes the tag's color.
- **Tree view** (Ctrl+3), Obsidian-style, as an alternative to icons and list.
- **Copy Path** (right-click, or Shift+Ctrl+C) and copy / paste of text in the path bar.
- **Handy extras from other file managers**: new empty file, select by pattern (Ctrl+S, e.g.
  `*.jpg *.png`), paste a copied image or text as a new file, Tab completion in the path bar,
  item counts for folders in list view, free space of the current drive in the sidebar, mouse
  back / forward buttons.
- **Storage** (sidebar → ストレージ): every disk's used / free space, a Filelight-style sunburst of
  the home folder (rings = levels, angle = size; hover for sizes, click to dive in, center to go
  up; measured in the background), **what can safely go**, ranked (trash, thumbnails, browser /
  GPU / build caches and package-manager caches first, then download caches like npm, Cargo,
  Gradle, pip; biggest first, each with a delete button), and the installed applications with
  their icons, by size — apk, pacman, apt, dnf / zypper, xbps, FreeBSD pkg and Flatpak. アンインストール removes one
  completely (unneeded dependencies and settings too: `apk del`, `pacman -Rns`, `apt-get purge
  --autoremove`, `flatpak uninstall --delete-data`…) after a confirmation that shows the exact
  command; it runs in a terminal through doas / sudo / pkexec, where you enter the password.
  The kernel, libc, init, the package manager and the like have no remove button.
- **Recent files** in the sidebar (the freedesktop recently-used list GNOME / GTK apps keep).
- **Search inside files**: turn on 中身 in the search bar to also list files whose text contains
  the query (ripgrep, or grep), in the background.
- **Folder sizes**: right-click → サイズを計算 (selected folders, or every folder shown).
- **Compare two files**: select two → 比較 shows a colored unified diff (or where binaries differ).
- **SFTP, SMB, FTP**: main menu → サーバーへ接続… mounts `user@host:/path` with sshfs (key login), or
  `smb://`, `sftp://`, `ftp://` addresses through gvfs (a password is asked in the terminal panel), and
  keeps them in the sidebar.
- **Open with**: right-click a folder or file → 開く… → アプリから開く… lists every installed app
  that declares the type (code editors, other file managers…) with its own icon.
- **Language / framework badge on every folder**: whatever it holds the most code of right now
  (or the framework in its manifest), worked out on a background thread and updated live when
  files are added, downloaded or edited.
- **Bookmarks** (shared with GNOME), **USB drives** (mount via udisks2 / eject), **phones and cameras** (Android over MTP, iPhone, PTP cameras through gvfs: they appear in the sidebar when plugged in, one click connects and opens them), **Git status** dots, **properties** (Ctrl+I), **batch rename** (F2 on
  several items: `*` = old name, `##` = number).
- **Radial right-click menus** with the same swirl-in animation as the convert donut; tag colors
  sit on an arc under the ring.
- **Open / save dialog for other apps**: browsers' "upload" and "save as" (and any app that asks
  xdg-desktop-portal) open Ame-FileManager with an 開く / 保存 bar — file type filters, the name to
  save as, overwrite check. `install.sh` sets it up; one file needs root (it prints the command).
  Firefox: set `widget.use-xdg-desktop-portal.file-picker` to `1` in about:config.
- **Archives open like folders**: double-click to browse inside without extracting; extract just
  the selected items, or open one file (only that file is taken out).
- **Name conflicts ask**: replace (the old item goes to the trash), skip, merge folders, or rename,
  with "apply to all". Copies into the same folder still get a "(コピー)" name.
- **Terminal panel** (F4) that follows the current folder; `cd` in it moves the view too. Its header
  reopens it in ame-Terminal (or your configured terminal).
- **Rename in your editor** (Ctrl+Shift+R): edit the list of names in `$EDITOR`.
- **"Show in folder"** from Firefox, Chromium, VS Code… opens Ame-FileManager with the file selected
  (org.freedesktop.FileManager1).
- **Command palette** (Ctrl+Shift+P), **vim-style keys** (j/k/h/l, gg, G, /, yy, dd, p) and
  **type-to-jump** (switchable with type-to-search in the settings).
- **Settings file** (Ctrl+, opens `~/.config/ame-filemanager/config.ame`, ame-shell's syntax): colors,
  light / dark, corner radius, animation speed, key bindings and your own commands in the right-click
  menu. Applied on save; `follow-ame-shell on` takes ame-shell's colors.
- **English UI**: `general { language en }` in config.ame (`auto` follows `$LANG`).
- **Jump to frequent folders** (like zoxide): Ctrl+L, type a few letters of a folder's name, Enter; the
  command palette lists them too.
- **Previous versions** from ZFS (`.zfs/snapshot`) and btrfs / snapper (`.snapshots`) snapshots:
  right-click → 以前の版… (the current version goes to the trash, so restoring can be undone).
- **Duplicate files** on the storage page: files of 1 MB or more under home with identical contents,
  by wasted space; a click shows the file in its folder.
- **Permissions** in properties: click the rwx cells for owner / group / others.
- **Two-finger swipe** left / right on a touchpad goes back / forward.
- **Sharp at 125% / 150%** (Wayland fractional scaling).
- **Smooth animations** (scrolling, folder-entry cascade, menus, dialogs, toasts) that only draw
  while something moves, send only what changed, and nothing while the window is hidden.

## Install

**Any Linux distribution (or FreeBSD), one line:**

```bash
curl -fsSL https://raw.githubusercontent.com/TatsuyaM2667/ame-Filemanager/main/get.sh | sh
```

It installs the needed packages with your package manager (showing the command; doas / sudo asks
for your password), fetches Odin dev-2026-08 into `~/.local/share/ame-filemanager/` (official
binary on glibc systems, built from source on musl ones), builds the app into `~/.local` and adds
the icon font if missing. `NO_DEPS=1` skips the packages, `NO_DEFAULT=1` keeps your default file
manager, `PREFIX=/usr/local` installs elsewhere.

**Arch Linux (AUR):** `yay -S ame-filemanager-git` (or `paru -S …`). The package brings its own
pinned Odin, so the repository's `odin` version doesn't matter.

**By hand:**

```bash
git clone https://github.com/TatsuyaM2667/ame-Filemanager.git
cd ame-Filemanager
./install.sh                # → ~/.local/bin/ame-filemanager, launcher entry, default file manager
NO_DEFAULT=1 ./install.sh   # keep your current default file manager
```

| System          | Packages, then `./install.sh`                                                                                                                             |
| --------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Chimera Linux   | `apk add wayland-devel libxkbcommon-devel freetype-devel libarchive-progs clang ffmpeg`                                                                         |
| Arch Linux      | `cd packaging/arch && makepkg -si` (or `pacman -S odin wayland libxkbcommon freetype2 libarchive clang ffmpeg xdg-utils noto-fonts-cjk ttf-nerd-fonts-symbols`) |
| Debian / Ubuntu | `apt install libwayland-dev libxkbcommon-dev libfreetype-dev libarchive-tools clang ffmpeg xdg-utils fonts-noto-cjk`                                            |
| Fedora          | `dnf install wayland-devel libxkbcommon-devel freetype-devel bsdtar clang ffmpeg-free xdg-utils google-noto-sans-cjk-fonts`                                     |
| openSUSE        | `zypper install wayland-devel libxkbcommon-devel freetype2-devel bsdtar clang ffmpeg xdg-utils noto-sans-cjk-fonts`                                             |
| Void Linux      | `xbps-install wayland-devel libxkbcommon-devel freetype-devel bsdtar clang ffmpeg xdg-utils noto-fonts-cjk`                                                     |
| Alpine Linux    | `apk add wayland-dev libxkbcommon-dev freetype-dev libarchive-tools clang ffmpeg xdg-utils font-noto-cjk`                                                       |
| Gentoo          | `emerge dev-libs/wayland x11-libs/libxkbcommon media-libs/freetype app-arch/libarchive llvm-core/clang media-video/ffmpeg x11-misc/xdg-utils media-fonts/noto-cjk`        |
| FreeBSD         | `pkg install odin wayland libxkbcommon freetype2 libarchive xdg-utils ffmpeg`                                                                             |

Odin is not packaged by most distributions: take a release (dev-2026-08 or newer) from
<https://github.com/odin-lang/Odin/releases> and put `odin` on your PATH. Where there is no Symbols
Nerd Font package, unzip `NerdFontsSymbolsOnly.zip` from <https://github.com/ryanoasis/nerd-fonts/releases>
into `~/.local/share/fonts/`. Developed and tested on Chimera Linux; the other rows list the
equivalent packages. A Wayland session is required (GNOME, KDE Plasma, Sway, Hyprland, river, …).

Requirements: a Wayland compositor with xdg-shell, a recent Odin (dev-2026-08 or newer),
libwayland, libxkbcommon, FreeType, bsdtar. Fonts: Adwaita Sans, Noto Sans CJK, Symbols Nerd Font
(other fonts are found through `fc-match`).

Background opacity: `GF_OPACITY=0.85 ame-filemanager` (default 0.7).

### X11 desktops

Without a Wayland session (`WAYLAND_DISPLAY` unset, `DISPLAY` set) `./install.sh` builds the X11
version by itself; `BACKEND=x11 ./install.sh` or `make build-x11` choose it explicitly. It links
libX11 and libXext instead of libwayland and libxkbcommon (Debian: `libx11-dev libxext-dev`,
Fedora: `libX11-devel libXext-devel`, Arch: `libx11 libxext`). Input methods go through XIM.

### OpenBSD and NetBSD

`./install.sh` (Wayland or X11, as above). OpenBSD: `pkg_add odin freetype libarchive ffmpeg`
(X11 comes with the base system). NetBSD: `pkgin install freetype2 libarchive ffmpeg` and Odin built from
source. The package page reads `pkg_info`; removals run through doas or sudo.

### macOS

```bash
brew install freetype
brew install --cask font-symbols-only-nerd-font   # icons
./install-macos.sh            # → ~/Applications/Ame-FileManager.app
```

An AppKit window (the system draws the shadow and rounded corners), the Finder's trash
(items keep where they came from, so undo puts them back), the system fonts (SF, Hiragino),
`open` for opening files and `diskutil eject` for drives. SMB servers mount through the
system under `/Volumes`; SFTP needs sshfs (macFUSE). The package page lists Homebrew.

### Windows

```powershell
vcpkg install freetype:x64-windows   # with VCPKG_ROOT set
.\install-windows.ps1                # → %LOCALAPPDATA%\Programs\Ame-FileManager + Start menu
```

A layered Win32 window (per-pixel transparency, only the changed area sent each frame), the
Recycle Bin (opened in Explorer; undo puts items back), IME through imm32, the clipboard
in Explorer's format (cut / copy / paste between both), drives from the drive letters, installed
apps from Settings › Apps (removal runs the app's own uninstaller) and a ConPTY terminal panel
(PowerShell; `shell` in config.ame picks another). `tar.exe`, which comes with Windows, handles
archives. Not yet: dragging files out of the window onto other apps (inside it works), and the
view following the terminal's `cd`.

## Keys

| Key                        | Action                                      |
| -------------------------- | ------------------------------------------- |
| Enter / double-click       | Open                                        |
| Space                      | Quick preview                               |
| Ctrl+drag / Ctrl+E         | Convert (donut menu)                        |
| Alt+← / Alt+→ / Alt+↑      | Back / Forward / Parent                     |
| Ctrl+L / Ctrl+F            | Type a path / Search (or just start typing) |
| Ctrl+C / Ctrl+X / Ctrl+V   | Copy / Cut / Paste                          |
| F2                         | Rename                                      |
| Delete / Shift+Delete      | Move to trash / Delete permanently          |
| Ctrl+Shift+N               | New folder                                  |
| Ctrl+T / Ctrl+W / Ctrl+Tab | New / close / next tab                      |
| F3 / Tab                   | Split view / switch pane                    |
| Ctrl+Z                     | Undo                                        |
| Ctrl+D / Ctrl+I            | Bookmark / Properties                       |
| Ctrl+1 / Ctrl+2 / Ctrl+3   | List / Icon / Tree view                     |
| Shift+Ctrl+C               | Copy path                                   |
| Ctrl+S                     | Select by pattern                           |
| Tab (in the path bar)      | Complete the folder name                    |
| Ctrl+H                     | Show hidden files                           |
| Ctrl+A, F5, Ctrl+Q         | Select all, Reload, Quit                    |
| Ctrl+Shift+P               | Command palette                             |
| F4                         | Terminal panel                              |
| Ctrl+Shift+R               | Rename in $EDITOR                           |
| Ctrl+,                     | Open the settings file                      |

Rebind keys in the settings file: `keys { copy Ctrl+Insert }` (`none` unbinds); the palette lists the names.

## Security

A file manager opens files that came from elsewhere every day, so:

- **No code runs because you opened a folder**: Git status is skipped for repositories whose own
  config sets `core.fsmonitor` or `filter.*` commands (a downloaded repo could otherwise run
  commands through `git status`).
- **Documents are parsed in a separate process**: PDF and SVG go through
  `ame-filemanager --render …` with memory / CPU limits and a 10 s timeout; only the finished
  pixels come back, so a malicious or broken file can't crash or take over the file manager.
- **Copies never pretend**: a failed read or write fails the copy (and a move then keeps its
  source); moves fall back to copy + delete only across filesystems.
- **No shells**: external tools get argument lists, never shell strings; field codes in `Exec=`
  aren't expanded inside quotes; SFTP hosts and package names that could be read as options are
  refused.
- **Uninstalling** shows the exact command first and runs it in a terminal through doas / sudo /
  pkexec; the kernel, libc, init, the package manager and similar packages have no remove button.
- **Private scratch files** (`XDG_RUNTIME_DIR` or a 0700 `mkdtemp` directory, never guessable
  names in `/tmp`), and settings written atomically (temp file + rename).

## Layout

```
src/core/    Odin core: file operations, trash per OS (freedesktop, Finder, Recycle Bin)
             (also built as a C-ABI library for the CLI)
src/gui/     Odin GUI: window backends — Wayland (wl.odin), X11 (x11.odin), macOS
             (cocoa_darwin.odin), Windows (win32_windows.odin), shared parts in plat.odin —;
             per-OS files (*_linux, *_bsd, *_darwin, *_windows, *_unix: processes, folders,
             terminal, mounts, packages, fonts); renderer (draw.odin), fonts (font.odin),
             SVG rasterizer (svg.odin), app (app.odin), conversion (convert.odin),
             preview / viewer (+ the --render helper), archives, music, sorting (sorting.odin),
             drag & drop (dnd.odin), language / framework icons (lang.odin), open with
             (apps.odin), content search (content.odin), SFTP (net.odin), storage page
             (storage.odin, sunburst.odin), packages (pkgs.odin), smaller extras (features.odin),
             file chooser and "show in folder" for other apps (portal.odin D-Bus service,
             chooser.odin window mode), settings (settings.odin), keys and palette (keys.odin),
             custom actions (actions.odin), terminal panel (term.odin), archives as folders
             (arc.odin), rename in $EDITOR (bulk.odin)
assets/icons ~80 logo SVGs compiled into the binary (sources and licenses: SOURCES.md)
src/cli/     gf-cli, a small Zig 0.13 command-line tool on top of the core (optional)
tests/       Odin core tests (trash, copy / move errors); GUI tests live next to the code
             (src/gui/*_test.odin); ./test.sh runs everything
```

## License

MIT
