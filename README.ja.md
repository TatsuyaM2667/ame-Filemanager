# Ame-FileManager

[English](README.md) | **日本語**

**Odin** だけで書いた、GNOME Files 風の半透明ファイルマネージャーです。Filee のような
「ドラッグで変換」を標準で内蔵しています。ウィンドウシステム（Wayland・X11・macOS の AppKit・Windows の Win32）と
直接やり取りするので GTK も SDL も GPU も使わず、待機中は **CPU 0%・メモリ約 20〜35MB**（大半はウィンドウの絵そのもの）です。
ビルドごとにその OS のコードとライブラリだけが入ります（Wayland 版に X11 は入らず、macOS 版に D-Bus は入らず、Windows 版に POSIX は入りません）。

## 機能

- **GNOME Files と同じ見た目**: サイドバー（ホーム・ドキュメント・ダウンロード・ピクチャ・ビデオ・ゴミ箱・コンピューター）、
  戻る/進む、パンくず式のパスバー、アイコン表示と一覧表示、並べ替え、ドラッグでの範囲選択、
  右クリックメニュー、名前の変更・新しいフォルダーのダイアログ。背景は ame-shell のターミナルと同じ透け具合。
- **ブラウザのような常時タブ**: `+` ボタン、Ctrl+T / Ctrl+W / Ctrl+Tab、フォルダーを中クリックで新しいタブ。
- **Filee 風の変換**: ファイルを Ctrl+ドラッグ（または右クリック→変換…、Ctrl+E）すると、
  カーソル位置に形式のドーナツメニューが渦を巻いて開きます。形式の上で離すと、元ファイルの隣に変換結果ができ、
  変換中はアイコンに進捗リングが回ります。入っているツールを自動で使います:
  ffmpeg（画像・動画・音声）、pandoc（文書）、LibreOffice（オフィス→PDF）、ImageMagick（画像→PDF）、bsdtar（圧縮ファイル）。
- **圧縮ファイル**: 右クリック→「ここに展開」で zip・tar.gz/xz/zst/bz2/lz4・7z・rar・iso・deb・rpm など（bsdtar）と、
  単体の .gz/.xz/.zst/.bz2/.lz4 を展開。「圧縮…」で .zip / .tar.gz / .tar.xz / .7z を作成。どちらも裏で動きます。
- **クイックプレビュー**（スペースキー）: 画像・動画の1コマ・テキストがアイコンから拡大表示。←/→ で前後へ。
- **検索**: 今のフォルダーを即座に絞り込み、裏でサブフォルダーまで探します。
- **ゴミ箱**（freedesktop 仕様で GNOME と共通）: 移動・元に戻す・空にする。
- **他のアプリとのコピー＆ペースト**（GNOME / KDE / ブラウザ）。
- **サムネイル**: 写真・動画・PDF（1 ページ目）・SVG（ffmpeg / poppler / librsvg で生成、GNOME と共通のキャッシュ、画面に見えている分だけ）。
- **2画面表示**（F3、Tab で切り替え）。
- **目に見えるドラッグ＆ドロップ**: ドラッグしたファイルはカードの束になって浮き上がり（個数バッジ付き）、
  カーソルにふわっと付いてきます。フォルダー・サイドバーの場所・USB・ゴミ箱・タグが置き先として光り、
  「移動 → 仕事」のように何が起きるかを表示（Ctrl でコピー、Shift で移動）。フォルダーやタブの上で
  少し待つと開き、一覧の端では自動でスクロール。置くとカードが吸い込まれます。画面間や他のアプリとも使えます。
- **裏で動くコピー・移動**: 進捗パネル・一時停止・キャンセル。同じディスクへの大きなコピーは取り合わずに順番を待ちます。**元に戻す**（Ctrl+Z か通知の「元に戻す」）は
  ゴミ箱・名前変更・移動・コピー・新しいフォルダーに対応。
- **自動更新**: 他のアプリが変えたファイルもすぐ反映（inotify / kqueue）。
- **フォルダーの自動変換**（Filee の watch）: フォルダーの空き部分を右クリック→「自動変換を設定…」で、
  入ってきたファイルを自動で変換。
- **ドーナツの裏面**: 変換ドーナツで Tab（またはホイール）を押すと裏返り、回転・左右反転・白黒・縮小・
  正方形切り抜き・音声削除・音量を整える・ZIP にまとめる などが使えます。リングは ffmpeg の実際の進み具合を表示。
- **音楽プレイヤー**: 曲をクリックするとすぐ再生され、Apple Music 風のバーが下に出ます。サブフォルダーの曲も
  まとめて再生（フォルダーを右クリック→「音楽を再生」）。全画面の再生画面では、同じ名前の `.lrc` で歌詞が
  同期表示され、同じ名前の `.mp4` は MV として流れます。ジャケット画像入りの曲はアイコンにジャケットが出ます。
- **すべてのファイルのビューアー**: 画像（拡大・移動）、PDF（ページ送り）、動画、SVG、テキスト・コード、
  Office / EPUB の本文、圧縮ファイルの中身一覧、フォントの見本、それ以外は 16 進ダンプ。
- **並べ替え・グループ・絞り込み**: 名前・更新日時・作成日時・アクセス日時・サイズ・種類・拡張子・タグ・言語（フォルダーのバッジやファイルのロゴ）の 9 通り、
  昇順／降順、フォルダー優先、見出し付きのグループ（種類・日付・サイズ・拡張子・タグ・頭文字・言語）、
  「言語で絞り込み…」で 1 つの言語・フレームワークだけを表示。
  並べ方はフォルダーごとに記憶します。
- **言語・フレームワークのアイコン**: ソースファイルには言語のロゴ（Python・Rust・TypeScript・Go・Odin など）、
  PDF には Acrobat のロゴ、プロジェクトのフォルダーには package.json や Cargo.toml から判定したフレームワークのバッジ
  （React・Next.js・Vue・Svelte・Angular・Yew・Leptos・Dioxus・Tauri・Django・Flutter・Rails・Laravel など）。
  本物のロゴ約 80 個（主に [Simple Icons](https://simpleicons.org)、出典は `assets/icons/SOURCES.md`）を
  アプリに埋め込み、Odin で書いた小さな SVG 描画エンジンで描いています。
- **標準フォルダーは常に先頭**: デスクトップ・ドキュメント・ダウンロード・ミュージック・ピクチャ・ビデオは、
  どの並べ方でもサイドバーと同じ順で先頭に並びます。
- **iPad のようなタグ**: 名前と色を自由に作れます（24 色のパレットか、色相・彩度・明るさのピッカーで好きな色）。タグを付けたフォルダーはその色になります。
- **ツリー表示**（Ctrl+3）: Obsidian 風。アイコン表示・一覧表示と切り替え。
- **パスをコピー**（右クリック、または Shift+Ctrl+C）。パスバーの文字もコピー＆ペーストできます。
- **他のファイルアプリの便利機能**: 新しい空のファイル、パターンで選択（Ctrl+S。例 `*.jpg *.png`）、
  コピーした画像や文字をそのままファイルとして貼り付け、パスバーの Tab 補完、一覧表示でフォルダーの中身の個数、
  サイドバー下にドライブの空き容量、マウスの戻る／進むボタン。
- **ストレージ**（サイドバー →「ストレージ」）: ディスクごとの使用量・空き、Filelight のような同心円の容量マップ
  （輪が階層・角度が容量。マウスを乗せると容量、クリックで中へ、中心で上へ。裏で計算）、
  **消しても大丈夫なものをおすすめ順に**（ゴミ箱・サムネイル・ブラウザー / GPU / ビルドのキャッシュ・パッケージのキャッシュ →
  npm・Cargo・Gradle・pip などのダウンロード。大きい順、それぞれ削除ボタン付き）、アイコン付きのアプリ一覧、入っているアプリの容量順の一覧（apk・pacman・apt・dnf / zypper・xbps・FreeBSD pkg・Flatpak）。
  「アンインストール」で不要になった依存関係や設定ごと完全に削除します（`apk del`・`pacman -Rns`・
  `apt-get purge --autoremove`・`flatpak uninstall --delete-data` など）。実行するコマンドを確認画面で見せてから、
  端末で doas / sudo / pkexec を通して実行します（パスワードはそこで入力）。カーネル・libc・init・
  パッケージマネージャーなどには削除ボタンを出しません。
- **最近使用したファイル**: サイドバーから。GNOME / GTK アプリと共通の履歴（recently-used.xbel）。
- **ファイルの中身で検索**: 検索バーの「中身」をオンにすると、本文に含むファイルも裏で探します（ripgrep か grep）。
- **フォルダーのサイズ計算**: 右クリック →「サイズを計算」（選んだフォルダー、または表示中の全フォルダー）。
- **2 つのファイルを比較**: 2 つ選んで「比較」。色付きの差分（バイナリは異なる位置）を表示。
- **SFTP・SMB・FTP**: メインメニュー →「サーバーへ接続…」で `ユーザー@ホスト:/パス` を sshfs でマウント（鍵認証）。`smb://`・`sftp://`・`ftp://` は gvfs で接続（パスワードは端末パネルで入力）。サイドバーに残ります。
- **アプリから開く**: フォルダーやファイルを右クリック → 開く… → アプリから開く… で、その種類を開ける
  アプリ（コードエディタや他のファイルマネージャーなど）がアイコン付きで並びます。
- **すべてのフォルダーに言語・フレームワークのバッジ**: その時点で一番多い言語（またはフレームワーク）を
  裏で調べて表示。ファイルの追加・ダウンロード・編集でリアルタイムに変わります。
- **ブックマーク**（GNOME と共通）、**USB ドライブ**（udisks2 でマウント／取り出し）、**スマホ・カメラ**（Android の MTP、iPhone、カメラを gvfs 経由で。挿すとサイドバーに現れ、クリックで接続して開きます）、**Git の状態**表示、**プロパティ**（Ctrl+I）、**まとめて名前変更**
  （複数選択して F2。`*` = 元の名前、`##` = 番号）。
- **ドーナツ型の右クリックメニュー**: 変換ドーナツと同じく渦を巻いて開きます。色ラベルはリングの下の弧に並びます。
- **ほかのアプリの「開く」「保存」ダイアログ**: ブラウザのアップロードや「名前を付けて保存」など、
  xdg-desktop-portal を使うアプリから Ame-FileManager が開き、下のバーで選んで「開く」「保存」。
  種類の絞り込み、保存名の入力、上書き確認つき。`install.sh` が設定します（1 ファイルだけ root が必要で、
  そのコマンドを表示します）。Firefox は about:config で `widget.use-xdg-desktop-portal.file-picker` を `1` に。
- **圧縮ファイルをフォルダーとして開く**: ダブルクリックで中を見て回れます（展開しません）。
  一部だけ選んで「ここに展開」、ファイルを開くとそれだけ取り出して開きます。
- **名前がぶつかった時に確認**: 置き換え（元のものはゴミ箱へ）・スキップ・フォルダー統合・名前を変える、
  と「以降すべてに適用」。同じフォルダーへのコピーは今まで通り「(コピー)」を付けます。
- **端末パネル**（F4）: 下に開く端末が今のフォルダーに付いてきます。端末で `cd` すると表示も移動します。
  ヘッダーから ame-Terminal（または設定した端末）で開き直せます。
- **エディターでまとめて名前変更**（Ctrl+Shift+R）: 名前の一覧を `$EDITOR` で書き換えると、そのとおりに変わります。
- **「フォルダーで表示」に対応**: Firefox・Chromium・VS Code などの「フォルダーで表示」で Ame-FileManager が開き、
  そのファイルが選ばれた状態になります（org.freedesktop.FileManager1）。
- **コマンドパレット**（Ctrl+Shift+P）、**Vim 風のキー**（j/k/h/l, gg, G, /, yy, dd, p）、**頭文字ジャンプ**
  （打った文字で始まるファイルへ移動。設定で検索と切り替え）。
- **設定ファイル**（Ctrl+, で開く `~/.config/ame-filemanager/config.ame`、ame-shell と同じ書き方）: 色・ライト/ダーク・
  角の丸み・アニメーションの速さ・キー割り当て・右クリックメニューに足す自分のコマンド。保存するとすぐ反映され、
  `follow-ame-shell on` で ame-shell の色に合わせます。
- **英語の画面**: config.ame の `general { language en }`（`auto` なら `$LANG` に合わせます）。
- **よく行くフォルダーへすぐ移動**（zoxide 風）: Ctrl+L でフォルダー名の一部を打って Enter。コマンドパレットにも出ます。
- **以前の版に戻す**: ZFS（`.zfs/snapshot`）や btrfs / snapper（`.snapshots`）のスナップショットから。右クリック →「以前の版…」（今の版はゴミ箱へ移るので、戻したことも取り消せます）。
- **重複ファイル**（ストレージ画面）: ホーム以下の 1 MB 以上で中身がまったく同じファイルを、無駄な容量の大きい順に。クリックでそのフォルダーを開いて選択。
- **アクセス権の変更**: プロパティで 自分・グループ・他 の rwx をクリック。
- **2 本指スワイプ**（タッチパッドで左右）で戻る・進む。
- **125%・150% の画面でもくっきり**（Wayland の分数スケーリング）。
- **なめらかなアニメーション**（スクロール、フォルダーを開いた時の連続表示、メニュー、ダイアログ、通知）。
  動いている間だけ、変わった所だけを描画し、窓が隠れている間は描きません。

## インストール

**どの Linux（と FreeBSD）でも 1 行で:**

```bash
curl -fsSL https://raw.githubusercontent.com/TatsuyaM2667/ame-Filemanager/main/get.sh | sh
```

パッケージマネージャーで必要なものを入れ（実行するコマンドを表示し、doas / sudo がパスワードを聞きます）、
Odin dev-2026-08 を `~/.local/share/ame-filemanager/` に用意し（glibc の環境は公式バイナリ、musl の環境はソースからビルド）、
アプリをビルドして `~/.local` に入れ、アイコン用フォントが無ければ追加します。
`NO_DEPS=1` でパッケージのインストールを省略、`NO_DEFAULT=1` で既定のファイルマネージャーはそのまま、
`PREFIX=/usr/local` でインストール先を変更できます。

**Arch Linux（AUR）:** `yay -S ame-filemanager-git`（または `paru -S …`）。パッケージが決まった版の Odin を
自分で持ってくるので、リポジトリの `odin` の版に左右されません。

**手動で:**

```bash
git clone https://github.com/TatsuyaM2667/ame-Filemanager.git
cd ame-Filemanager
./install.sh                # → ~/.local/bin/ame-filemanager、ランチャー登録、既定のファイルマネージャーに設定
NO_DEFAULT=1 ./install.sh   # 既定のファイルマネージャーは変えない
```

| システム | パッケージ（入れたら `./install.sh`） |
| --- | --- |
| Chimera Linux | `apk add wayland-devel libxkbcommon-devel freetype-devel libarchive-progs clang ffmpeg` |
| Arch Linux | `cd packaging/arch && makepkg -si` (or `pacman -S odin wayland libxkbcommon freetype2 libarchive clang ffmpeg xdg-utils noto-fonts-cjk ttf-nerd-fonts-symbols`) |
| Debian / Ubuntu | `apt install libwayland-dev libxkbcommon-dev libfreetype-dev libarchive-tools clang ffmpeg xdg-utils fonts-noto-cjk` |
| Fedora | `dnf install wayland-devel libxkbcommon-devel freetype-devel bsdtar clang ffmpeg-free xdg-utils google-noto-sans-cjk-fonts` |
| openSUSE | `zypper install wayland-devel libxkbcommon-devel freetype2-devel bsdtar clang ffmpeg xdg-utils noto-sans-cjk-fonts` |
| Void Linux | `xbps-install wayland-devel libxkbcommon-devel freetype-devel bsdtar clang ffmpeg xdg-utils noto-fonts-cjk` |
| Alpine Linux | `apk add wayland-dev libxkbcommon-dev freetype-dev libarchive-tools clang ffmpeg xdg-utils font-noto-cjk` |
| Gentoo | `emerge dev-libs/wayland x11-libs/libxkbcommon media-libs/freetype app-arch/libarchive llvm-core/clang media-video/ffmpeg x11-misc/xdg-utils media-fonts/noto-cjk` |
| FreeBSD | `pkg install odin wayland libxkbcommon freetype2 libarchive xdg-utils ffmpeg` |

Odin はほとんどのディストリビューションにパッケージが無いので、<https://github.com/odin-lang/Odin/releases>
から新しいもの（dev-2026-08 以降）を入れて `odin` を PATH に置いてください。Symbols Nerd Font のパッケージが無い場合は、
<https://github.com/ryanoasis/nerd-fonts/releases> の `NerdFontsSymbolsOnly.zip` を `~/.local/share/fonts/` に展開します。
開発と動作確認は Chimera Linux で行っています（他の行は同等のパッケージ名です）。Wayland のセッションが必要です
（GNOME・KDE Plasma・Sway・Hyprland・river など）。

必要なもの: xdg-shell 対応の Wayland コンポジター、新しい Odin（dev-2026-08 以降）、
libwayland、libxkbcommon、FreeType、bsdtar。フォントは Adwaita Sans・Noto Sans CJK・Symbols Nerd Font
（無い場合は `fc-match` で探します）。

背景の不透明度: `GF_OPACITY=0.85 ame-filemanager`（既定 0.7）。

### X11 のデスクトップ

Wayland のセッションが無い（`WAYLAND_DISPLAY` が空で `DISPLAY` がある）と、`./install.sh` は自動で X11 版を作ります。
明示するなら `BACKEND=x11 ./install.sh` か `make build-x11`。libwayland と libxkbcommon の代わりに libX11 と libXext だけを
リンクします（Debian: `libx11-dev libxext-dev`、Fedora: `libX11-devel libXext-devel`、Arch: `libx11 libxext`）。日本語入力は XIM です。

### OpenBSD と NetBSD

`./install.sh`（上と同じく Wayland か X11）。OpenBSD: `pkg_add odin freetype libarchive ffmpeg`（X11 は標準で入っています）。
NetBSD: `pkgin install freetype2 libarchive ffmpeg` とソースからビルドした Odin。パッケージのページは `pkg_info` を読み、削除は doas か sudo で行います。

### macOS

```bash
brew install freetype
brew install --cask font-symbols-only-nerd-font   # アイコン
./install-macos.sh            # → ~/Applications/Ame-FileManager.app
```

AppKit のウィンドウ（影と角丸はシステムが描きます）、Finder のゴミ箱（元の場所を覚えているので「元に戻す」で戻せます）、
システムのフォント（SF・ヒラギノ）、ファイルを開くのは `open`、ドライブの取り出しは `diskutil eject`。
SMB のサーバーはシステムが `/Volumes` にマウントします。SFTP には sshfs（macFUSE）が要ります。パッケージのページは Homebrew を一覧します。

### Windows

```powershell
vcpkg install freetype:x64-windows   # VCPKG_ROOT を設定しておく
.\install-windows.ps1                # → %LOCALAPPDATA%\Programs\Ame-FileManager とスタートメニュー
```

レイヤードウィンドウの Win32 版（ピクセル単位の透明、毎フレーム変わった部分だけを送ります）、ごみ箱（エクスプローラーで開き、
「元に戻す」で戻せます）、imm32 による日本語入力、エクスプローラーと同じ形式のクリップボード（互いに切り取り・コピー・貼り付け可）、
ドライブ文字からのドライブ一覧、「設定 › アプリ」と同じインストール済みアプリ（削除はそのアプリのアンインストーラー）、
ConPTY の端末パネル（PowerShell。config.ame の `shell` で変更可）。圧縮ファイルは Windows に付属の `tar.exe` で扱います。
まだできないこと: ウィンドウの外のアプリへのファイルのドラッグ（ウィンドウ内は可）、端末の `cd` に表示が付いていくこと。

## キー操作

| キー | 動作 |
| --- | --- |
| Enter / ダブルクリック | 開く |
| スペース | クイックプレビュー |
| Ctrl+ドラッグ / Ctrl+E | 変換（ドーナツメニュー） |
| Alt+← / Alt+→ / Alt+↑ | 戻る / 進む / 上へ |
| Ctrl+L / Ctrl+F | パス入力 / 検索（文字を打つだけでも検索） |
| Ctrl+C / Ctrl+X / Ctrl+V | コピー / 切り取り / 貼り付け |
| F2 | 名前の変更 |
| Delete / Shift+Delete | ゴミ箱へ移動 / 完全に削除 |
| Ctrl+Shift+N | 新しいフォルダー |
| Ctrl+T / Ctrl+W / Ctrl+Tab | 新しいタブ / タブを閉じる / 次のタブ |
| F3 / Tab | 2画面表示 / 画面の切り替え |
| Ctrl+Z | 元に戻す |
| Ctrl+D / Ctrl+I | ブックマークに追加 / プロパティ |
| Ctrl+1 / Ctrl+2 / Ctrl+3 | 一覧表示 / アイコン表示 / ツリー表示 |
| Shift+Ctrl+C | パスをコピー |
| Ctrl+S | パターンで選択 |
| Tab（パスバー） | フォルダー名を補完 |
| Ctrl+H | 隠しファイルの表示 |
| Ctrl+A、F5、Ctrl+Q | すべて選択、再読み込み、終了 |
| Ctrl+Shift+P | コマンドパレット |
| F4 | 端末パネル |
| Ctrl+Shift+R | エディターでまとめて名前変更 |
| Ctrl+, | 設定ファイルを開く |

キーは設定ファイルの `keys { copy Ctrl+Insert }` のように変えられます（`none` で無効）。名前はパレットに出ます。

## 安全性

ファイルマネージャーは「よそから来たファイル」を毎日開くアプリなので、次のようにしています。

- **フォルダーを開いただけでコードが動かない**: リポジトリ自身の設定に `core.fsmonitor` や `filter.*` のコマンドが
  書かれている場合は git を実行しません（ダウンロードしたリポジトリが `git status` 経由でコマンドを実行できるため）。
- **文書は別プロセスで解析**: PDF・SVG は `ame-filemanager --render …` という別プロセス（メモリ・CPU 上限、10 秒で打ち切り）
  で開き、できあがった画像だけを受け取ります。細工されたファイルでも本体は落ちず、乗っ取られません。
- **コピーは失敗をごまかさない**: 読み書きに失敗したらコピーは失敗扱い（移動なら元のファイルは残す）。
  コピー＋削除に切り替えるのは別ドライブへの移動だけです。
- **シェルを通さない**: 外部コマンドは引数のリストで渡し、シェル文字列は使いません。`Exec=` のクォート内の
  `%f` は展開せず、オプションと誤解されうる SFTP のホスト名やパッケージ名は受け付けません。
- **アンインストール**は、実行するコマンドを先に見せ、端末で doas / sudo / pkexec を通して実行します。
  カーネル・libc・init・パッケージマネージャーなどには削除ボタンを出しません。
- **一時ファイルは自分専用の場所に**（`XDG_RUNTIME_DIR` か 0700 の `mkdtemp` フォルダー。`/tmp` の推測できる名前は使わない）。
  設定ファイルは一時ファイルに書いてから置き換えます（途中で落ちても壊れない）。

## 構成

```
src/core/    Odin のコア: ファイル操作・OS ごとのゴミ箱（freedesktop・Finder・ごみ箱）（CLI 用に C ABI のライブラリとしてもビルド）
src/gui/     Odin の GUI: ウィンドウ — Wayland (wl.odin)・X11 (x11.odin)・macOS (cocoa_darwin.odin)・
             Windows (win32_windows.odin)、共通部分は plat.odin。OS ごとのファイル（*_linux・*_bsd・*_darwin・
             *_windows・*_unix: プロセス・フォルダー・端末・マウント・パッケージ・フォント）、描画 (draw.odin)、フォント (font.odin)、
             SVG 描画 (svg.odin)、本体 (app.odin)、変換 (convert.odin)、プレビュー・ビューアー
             （--render の別プロセスを含む）、圧縮ファイル、音楽、並べ替え (sorting.odin)、
             ドラッグ＆ドロップ (dnd.odin)、言語・フレームワークのアイコン (lang.odin)、
             アプリから開く (apps.odin)、中身検索 (content.odin)、SFTP (net.odin)、
             ストレージ (storage.odin・sunburst.odin)、パッケージ (pkgs.odin)、小さな便利機能 (features.odin)、
             ほかのアプリのファイル選択と「フォルダーで表示」(portal.odin = D-Bus サービス、chooser.odin = 選択モード)、
             設定 (settings.odin)、キー・パレット (keys.odin)、自分のコマンド (actions.odin)、
             端末パネル (term.odin)、圧縮ファイルの中 (arc.odin)、エディターでの名前変更 (bulk.odin)
assets/icons 実行ファイルに埋め込むロゴの SVG 約 80 個（出典とライセンス: SOURCES.md）
src/cli/     gf-cli: コアを使う小さな Zig 0.13 製コマンド（任意）
tests/       コアのテスト（ゴミ箱、コピー・移動のエラー）。GUI のテストはコードの隣
             (src/gui/*_test.odin)。./test.sh で全テストを実行
```

## ライセンス

MIT
