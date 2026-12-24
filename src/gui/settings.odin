package main

// Settings: ~/.config/ame-filemanager/config.ame, in the same grammar as ame-shell's
// config ("section { key value }", // comments). Saving the file applies it at once
// (the folder is watched). With `follow-ame-shell on` the colors, corners, animation
// speed and terminal come from ~/.config/ame-shell/config.ame, so both look alike.

import "core:mem/virtual"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"

Action :: struct {
	name, command: string,
	match:         string, // name patterns ("*.png *.jpg"), "" = any file
	files:         bool, // offered for files (default on)
	folders:       bool, // offered for folders
	background:    bool, // offered on the folder background (%f = the folder)
	terminal:      bool, // run in the terminal panel (to see its output)
}

Settings :: struct {
	accent, bg, fg, subtext: u32,
	has_subtext:             bool,
	opacity:                 f32,
	light:                   bool,
	radius:                  f32, // multiplier of the built-in corner radii
	anim:                    f32, // animation speed (0 = no animation)
	follow_shell:            bool,
	type_jump:               bool, // typing jumps to a matching name (else it starts a search)
	vim:                     bool,
	language:                string, // auto | ja | en
	terminal:                string, // external terminal app ("" = the first one found)
	shell:                   string, // shell of the terminal panel ("" = $SHELL)
	keys:                    map[string]string, // command name -> chords ("Ctrl+C Ctrl+Insert")
	actions:                 [dynamic]Action,
}

DEFAULT_SETTINGS :: Settings {
	accent = 0x89b4fa, bg = 0x060913, fg = 0xcdd6f4, opacity = 0.7, radius = 1, anim = 1,
}

cfg := DEFAULT_SETTINGS
@(private = "file") cfg_arena: virtual.Arena
@(private = "file") cfg_mtimes: [2]i64 // config.ame, ame-shell's config.ame: reload only when one changed
@(private = "file") cfg_loaded: bool
@(private = "file") tint_base: u8 = 0xff // white overlays on dark, black on light

// Subtle overlay (hover, borders, fields): white on a dark theme, black on a light one.
tint :: proc(a: u8) -> Color {return {tint_base, tint_base, tint_base, a}}

config_path :: proc() -> string {
	p, _ := filepath.join({app_config_dir(), "config.ame"}, context.temp_allocator)
	return p
}

shell_config_path :: proc() -> string {
	base, _ := os.user_config_dir(context.temp_allocator)
	p, _ := filepath.join({base, "ame-shell", "config.ame"}, context.temp_allocator)
	return p
}

Conf_Line :: struct {
	section, title, key, val: string,
}

// Parses the ame config grammar into (section, title, key, value) lines.
// `action "名前" {` gives title "名前"; quoted values lose their quotes.
parse_ame :: proc(text: string, allocator := context.temp_allocator) -> [dynamic]Conf_Line {
	out := make([dynamic]Conf_Line, allocator)
	section, title := "", ""
	t := text
	for raw in strings.split_lines_iterator(&t) {
		line := strip_comment(raw)
		line = strings.trim_space(line)
		if line == "" do continue
		if line == "}" {
			section, title = "", ""
			continue
		}
		if strings.has_suffix(line, "{") {
			head := strings.trim_space(line[:len(line) - 1])
			name, _, rest := strings.partition(head, " ")
			section, title = name, unquote(strings.trim_space(rest))
			continue
		}
		key, _, val := strings.partition(line, " ")
		append(&out, Conf_Line{section, title, key, unquote(strings.trim_space(val))})
	}
	return out
}

@(private = "file")
strip_comment :: proc(s: string) -> string {
	quoted := false
	for i in 0 ..< len(s) {
		if s[i] == '"' do quoted = !quoted
		if !quoted && s[i] == '/' && i + 1 < len(s) && s[i + 1] == '/' && (i == 0 || s[i - 1] == ' ' || s[i - 1] == '\t') do return s[:i]
	}
	return s
}

@(private = "file")
unquote :: proc(s: string) -> string {
	if len(s) >= 2 && s[0] == '"' && s[len(s) - 1] == '"' do return s[1:len(s) - 1]
	return s
}

@(private = "file")
parse_color :: proc(v: string) -> (u32, bool) {
	if len(v) != 7 || v[0] != '#' do return 0, false
	n, ok := strconv.parse_uint(v[1:], 16)
	return u32(n), ok
}

@(private = "file")
parse_on :: proc(v: string) -> bool {return v == "on" || v == "true" || v == "yes" || v == "1"}

@(private = "file")
parse_num :: proc(v: string, lo, hi: f32) -> (f32, bool) {
	n, ok := strconv.parse_f32(v)
	return clamp(n, lo, hi), ok
}

// ame-shell's theme { } and apps { } sections, as the base of ours.
@(private = "file")
apply_shell :: proc(s: ^Settings, lines: []Conf_Line) {
	for l in lines {
		switch {
		case l.section == "theme" && l.key == "accent":   if c, ok := parse_color(l.val); ok do s.accent = c
		case l.section == "theme" && l.key == "tint":     if c, ok := parse_color(l.val); ok do s.bg = c
		case l.section == "theme" && l.key == "text":     if c, ok := parse_color(l.val); ok do s.fg = c
		case l.section == "theme" && l.key == "subtext":  if c, ok := parse_color(l.val); ok {s.subtext, s.has_subtext = c, true}
		case l.section == "theme" && l.key == "radius":   if n, ok := parse_num(l.val, 0, 40); ok do s.radius = n / 14 // its panels' 18 px ≈ our dialogs' 14 px
		case l.section == "theme" && l.key == "anim-speed": if n, ok := parse_num(l.val, 0, 4); ok do s.anim = n
		case l.section == "shell" && l.key == "reduce-motion": if parse_on(l.val) do s.anim = 0
		case l.section == "apps" && l.key == "terminal":  s.terminal = l.val
		}
	}
}

// Reads settings from text (ours) and shell_text (ame-shell's, used with follow-ame-shell).
// Strings live in `allocator`.
parse_settings :: proc(text, shell_text: string, allocator := context.allocator) -> Settings {
	s := DEFAULT_SETTINGS
	s.keys = make(map[string]string, allocator)
	s.actions = make([dynamic]Action, allocator)
	lines := parse_ame(text)
	for l in lines do if l.section == "theme" && l.key == "follow-ame-shell" do s.follow_shell = parse_on(l.val)
	if s.follow_shell do apply_shell(&s, parse_ame(shell_text)[:])
	cur: ^Action
	cur_title := "\x00"
	for l in lines {
		switch l.section {
		case "theme":
			switch l.key {
			case "accent":     if c, ok := parse_color(l.val); ok do s.accent = c
			case "background": if c, ok := parse_color(l.val); ok do s.bg = c
			case "text":       if c, ok := parse_color(l.val); ok do s.fg = c
			case "subtext":    if c, ok := parse_color(l.val); ok {s.subtext, s.has_subtext = c, true}
			case "opacity":    if n, ok := parse_num(l.val, 0, 1); ok do s.opacity = n
			case "mode":
				s.light = l.val == "light"
				if s.light && s.bg == DEFAULT_SETTINGS.bg do s.bg, s.fg, s.accent = 0xf3f5fa, 0x1e2230, 0x1e66f5
			case "radius":     if n, ok := parse_num(l.val, 0, 3); ok do s.radius = n
			case "anim-speed": if n, ok := parse_num(l.val, 0, 4); ok do s.anim = n
			}
		case "general":
			if l.key == "language" do s.language = strings.clone(l.val, allocator)
		case "input":
			switch l.key {
			case "type-to": s.type_jump = l.val == "jump"
			case "vim":     s.vim = parse_on(l.val)
			}
		case "terminal":
			switch l.key {
			case "app":   s.terminal = strings.clone(l.val, allocator)
			case "shell": s.shell = strings.clone(l.val, allocator)
			}
		case "keys":
			s.keys[strings.clone(l.key, allocator)] = strings.clone(l.val, allocator)
		case "action":
			if cur == nil || l.title != cur_title {
				append(&s.actions, Action{name = strings.clone(l.title, allocator), files = true})
				cur = &s.actions[len(s.actions) - 1]
				cur_title = l.title
			}
			switch l.key {
			case "command":    cur.command = strings.clone(l.val, allocator)
			case "match":      cur.match = strings.clone(l.val, allocator)
			case "files":      cur.files = parse_on(l.val)
			case "folders":    cur.folders = parse_on(l.val)
			case "background": cur.background = parse_on(l.val)
			case "terminal":   cur.terminal = parse_on(l.val)
			}
		}
	}
	if s.terminal != "" do s.terminal = strings.clone(s.terminal, allocator) // may point into ame-shell's text
	// an action without a command can't run
	for i := len(s.actions) - 1; i >= 0; i -= 1 do if s.actions[i].command == "" || s.actions[i].name == "" do ordered_remove(&s.actions, i)
	return s
}

@(private = "file")
mtime_of :: proc(path: string) -> i64 {
	fi, err := os.stat(path, context.temp_allocator)
	return err == nil ? fi.modification_time._nsec : 0
}

// Loads config.ame (and ame-shell's when followed) and applies it. Returns true if it changed.
settings_load :: proc() -> bool {
	m := [2]i64{mtime_of(config_path()), mtime_of(shell_config_path())}
	if cfg_loaded && m == cfg_mtimes do return false
	cfg_mtimes, cfg_loaded = m, true
	text, _ := os.read_entire_file_from_path(config_path(), context.temp_allocator)
	shell, _ := os.read_entire_file_from_path(shell_config_path(), context.temp_allocator)
	virtual.arena_free_all(&cfg_arena)
	cfg = parse_settings(string(text), string(shell), virtual.arena_allocator(&cfg_arena))
	if s := os.get_env("GF_OPACITY", context.temp_allocator); s != "" {
		if v, ok := strconv.parse_f32(s); ok do cfg.opacity = clamp(v, 0, 1)
	}
	ui_lang = lang_from(cfg.language)
	apply_theme()
	keys_rebuild()
	return true
}

mix_rgb :: proc(a, b: u32, t: f32) -> u32 {
	out: u32
	for sh in ([3]u32{16, 8, 0}) {
		x, y := f32((a >> sh) & 0xff), f32((b >> sh) & 0xff)
		out |= u32(x + (y - x) * t + 0.5) << sh
	}
	return out
}

apply_theme :: proc() {
	icon_bitmaps_clear() // the corner radius is drawn into them
	tint_base = 0 if cfg.light else 0xff
	BG = hex(cfg.bg, u8(cfg.opacity * 255))
	FG = hex(cfg.fg)
	DIM = hex(cfg.subtext, 230) if cfg.has_subtext else hex(cfg.fg, 150)
	ACCENT = hex(cfg.accent)
	SEL = hex(cfg.accent, 70)
	HOVER, ACTIVE, LINE = tint(16), tint(30), tint(22)
	POP_BG = hex(mix_rgb(cfg.bg, cfg.fg, 0.07), 250)
	ON_ACCENT = hex(0xffffff) if cfg.light else hex(0x060913)
	DANGER = hex(0xd20f39) if cfg.light else hex(0xf38ba8)
	radius_k = cfg.radius
}

// The config folders to watch (ame-shell's too when its colors are followed).
settings_watch_dirs :: proc(dirs: ^[dynamic]string) {
	append(dirs, app_config_dir())
	if cfg.follow_shell do append(dirs, filepath.dir(shell_config_path()))
}

// A watched folder changed: reload if it was one of the config folders and a file changed.
settings_changed :: proc(dir: string) -> bool {
	if dir != app_config_dir() && dir != filepath.dir(shell_config_path()) do return false
	return settings_load()
}

SETTINGS_TEMPLATE :: `// Ame-FileManager の設定。保存すると、すぐに反映されます。
// 文法は ame-shell と同じです: セクション { キー 値 }   値は 数値 / "文字列" / #RRGGBB / on|off

general {
  // language auto         // auto（$LANG に合わせる）| ja | en
}

theme {
  // follow-ame-shell on   // 色・角丸・アニメ速度・端末を ame-shell の config.ame に合わせる
  // mode dark             // dark | light
  // accent #89b4fa
  // background #060913
  // text #cdd6f4
  // opacity 0.7           // 背景の不透明度（0〜1）
  // radius 1.0            // 角丸の倍率（0 で四角）
  // anim-speed 1.0        // アニメ速度の倍率（0 でアニメなし）
}

input {
  // type-to search        // 文字を打ったとき: search（検索）| jump（その文字で始まる名前へ移動）
  // vim off               // on: j/k/h/l で移動、gg/G で先頭/末尾、/ で検索、yy/dd/p でコピー/切り取り/貼り付け
}

terminal {
  // app ame-terminal      // 「端末で開く」で使う端末
  // shell /bin/zsh        // 端末パネル（F4）のシェル
}

keys {
  // コマンド名 キー（複数はスペース区切り）。一覧はコマンドパレット（Ctrl+Shift+P）で確認できます
  // copy Ctrl+C Ctrl+Insert
  // terminal-panel F4
}

// 右クリックメニューに自分のコマンドを追加できます（%f 選んだファイル、%n 名前、%d 今のフォルダー）
// action "画像を半分に縮小" {
//   command "magick mogrify -resize 50% %f"
//   match "*.png *.jpg *.jpeg"
// }
// action "ここで git status" {
//   command "git status"
//   background on
//   files off
//   terminal on           // 端末パネルで実行して出力を見る
// }
`

// Opens config.ame in the text editor (created from the template the first time).
open_settings :: proc() {
	p := config_path()
	if !os.exists(p) && !write_config(p, SETTINGS_TEMPLATE) {
		toastf(tr("設定ファイルを作成できません"))
		return
	}
	if spawn({"xdg-open", p}) == 0 do toastf(tr("設定ファイルを開けません: %s"), p)
}
