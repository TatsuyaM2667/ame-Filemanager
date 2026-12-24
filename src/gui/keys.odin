package main

// Keyboard: the command table (shared by key bindings and the command palette), key
// bindings changeable in config.ame (keys { copy Ctrl+C }), vim-style keys, and
// type-to-jump (typing moves to the first name starting with what was typed).

import "core:fmt"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:time"
import "core:unicode/utf8"

Cmd :: struct {
	name:  string, // for config.ame keys { }
	label: string, // shown in the palette
	act:   Act,
	arg:   int,
	keys:  string, // default chords, space separated
}

COMMANDS := [?]Cmd {
	{"palette", "コマンドパレット", .Palette, 0, "Ctrl+Shift+P"},
	{"path", "場所を入力", .Path_Edit, 0, "Ctrl+L"},
	{"search", "検索", .Search, 0, "Ctrl+F"},
	{"hidden", "隠しファイルの表示を切り替え", .Hidden, 0, "Ctrl+H"},
	{"view-list", "一覧表示", .View_List, 0, "Ctrl+1"},
	{"view-grid", "アイコン表示", .View_Grid, 0, "Ctrl+2"},
	{"view-tree", "ツリー表示", .View_Tree, 0, "Ctrl+3"},
	{"select-all", "すべて選択", .Select_All, 0, "Ctrl+A"},
	{"select-pattern", "パターンで選択", .Select_Pattern, 0, "Ctrl+S"},
	{"copy-path", "パスをコピー", .Copy_Path, 0, "Ctrl+Shift+C"},
	{"copy", "コピー", .Copy, 0, "Ctrl+C"},
	{"cut", "切り取り", .Cut, 0, "Ctrl+X"},
	{"paste", "貼り付け", .Paste, 0, "Ctrl+V"},
	{"undo", "元に戻す", .Undo, 0, "Ctrl+Z"},
	{"new-folder", "新しいフォルダー", .Mkdir, 0, "Ctrl+Shift+N"},
	{"new-file", "新しいファイル", .New_File, 0, ""},
	{"rename", "名前を変更", .Rename, 0, "F2"},
	{"bulk-rename", "エディターでまとめて名前を変更", .Bulk_Rename, 0, "Ctrl+Shift+R"},
	{"trash", "ゴミ箱へ移動", .Trash, 0, "Delete"},
	{"delete", "完全に削除", .Delete, 0, "Shift+Delete"},
	{"open", "開く", .Open, -1, "Return KP_Enter Alt+Down"},
	{"preview", "プレビュー", .Preview, 0, "Space"},
	{"props", "プロパティ", .Props, 0, "Ctrl+I"},
	{"back", "戻る", .Back, 0, "Alt+Left"},
	{"forward", "進む", .Forward, 0, "Alt+Right"},
	{"up", "上のフォルダーへ", .Up, 0, "Alt+Up"},
	{"home", "ホームへ", .Home, 0, "Alt+Home"},
	{"reload", "再読み込み", .Reload, 0, "Ctrl+R F5"},
	{"new-tab", "新しいタブ", .New_Tab, 0, "Ctrl+T"},
	{"close-tab", "タブを閉じる", .Close_Tab, -1, "Ctrl+W"},
	{"next-tab", "次のタブ", .Next_Tab, 1, "Ctrl+Tab Ctrl+PageDown"},
	{"prev-tab", "前のタブ", .Next_Tab, -1, "Ctrl+Shift+Tab Ctrl+PageUp"},
	{"split", "2画面表示", .Split, 0, "F3"},
	{"terminal-panel", "端末パネル", .Term_Panel, 0, "F4"},
	{"terminal", "端末で開く", .Terminal, 0, ""},
	{"convert", "変換", .Convert, 0, "Ctrl+E"},
	{"compress", "圧縮", .Compress, 0, ""},
	{"extract", "展開", .Extract, 0, ""},
	{"bookmark", "ブックマークに追加", .Bookmark, 0, "Ctrl+D"},
	{"sort-menu", "並べ替え", .Sort_Menu, 0, ""},
	{"folder-sizes", "フォルダーのサイズを計算", .Folder_Sizes, 0, ""},
	{"connect", "サーバーへ接続", .Connect, 0, ""},
	{"empty-trash", "ゴミ箱を空にする", .Empty_Trash, 0, ""},
	{"type-mode", "文字入力: 検索／名前へ移動 を切り替え", .Type_Mode, 0, ""},
	{"settings", "設定ファイルを開く", .Settings, 0, "Ctrl+Comma"},
	{"quit", "閉じる", .Close, 0, "Ctrl+Q"},
}

Chord :: struct {
	mods: Mods,
	key:  u32,
}

Binding :: struct {
	chord: Chord,
	cmd:   int, // index into COMMANDS
}

bindings: [dynamic]Binding

K_INSERT :: 0xff63
K_F1 :: 0xffbe

@(private = "file")
NAMED_KEYS := [?]struct {
	name: string,
	key:  u32,
} {
	{"Space", K_SPACE}, {"Return", K_RETURN}, {"Enter", K_RETURN}, {"KP_Enter", K_KP_ENTER}, {"Escape", K_ESCAPE},
	{"Esc", K_ESCAPE}, {"Tab", K_TAB}, {"Backspace", K_BACKSPACE}, {"Delete", K_DELETE}, {"Del", K_DELETE},
	{"Insert", K_INSERT}, {"Home", K_HOME}, {"End", K_END}, {"PageUp", K_PAGEUP}, {"PageDown", K_PAGEDOWN},
	{"Left", K_LEFT}, {"Right", K_RIGHT}, {"Up", K_UP}, {"Down", K_DOWN}, {"Menu", K_MENU},
	{"Comma", ','}, {"Period", '.'}, {"Plus", '+'}, {"Minus", '-'}, {"Slash", '/'},
}

// "Ctrl+Shift+N" → chord; ok=false for an unknown key name.
parse_chord :: proc(s: string) -> (c: Chord, ok: bool) {
	parts := strings.split(s, "+", context.temp_allocator)
	for p, i in parts {
		if i < len(parts) - 1 {
			switch strings.to_lower(p, context.temp_allocator) {
			case "ctrl", "control": c.mods += {.Ctrl}
			case "shift":           c.mods += {.Shift}
			case "alt":             c.mods += {.Alt}
			case:                   return {}, false
			}
			continue
		}
		for k in NAMED_KEYS do if strings.equal_fold(k.name, p) do return {c.mods, k.key}, true
		if len(p) >= 2 && (p[0] == 'F' || p[0] == 'f') {
			n := 0
			for ch in p[1:] {
				if ch < '0' || ch > '9' {n = -1; break}
				n = n * 10 + int(ch - '0')
			}
			if n >= 1 && n <= 12 do return {c.mods, K_F1 + u32(n - 1)}, true
		}
		r, size := utf8.decode_rune_in_string(p)
		if size == len(p) && r > ' ' {
			if r >= 'A' && r <= 'Z' do r += 32 // keysyms of letters arrive lowercased
			return {c.mods, u32(r)}, true
		}
	}
	return {}, false
}

chord_name :: proc(c: Chord) -> string {
	b := strings.builder_make(context.temp_allocator)
	if .Ctrl in c.mods do strings.write_string(&b, "Ctrl+")
	if .Shift in c.mods do strings.write_string(&b, "Shift+")
	if .Alt in c.mods do strings.write_string(&b, "Alt+")
	for k in NAMED_KEYS do if k.key == c.key {strings.write_string(&b, k.name); return strings.to_string(b)}
	switch {
	case c.key >= K_F1 && c.key < K_F1 + 12: fmt.sbprintf(&b, "F%d", c.key - K_F1 + 1)
	case c.key >= 'a' && c.key <= 'z':       strings.write_rune(&b, rune(c.key - 32))
	case:                                    strings.write_rune(&b, rune(c.key))
	}
	return strings.to_string(b)
}

// Rebuilds the bindings: defaults, replaced per command by config.ame's keys { } ("none" = unbound).
keys_rebuild :: proc() {
	clear(&bindings)
	for c, i in COMMANDS {
		spec := c.keys
		if s, ok := cfg.keys[c.name]; ok do spec = "" if s == "none" else s
		for f in strings.fields(spec, context.temp_allocator) {
			if ch, ok := parse_chord(f); ok do append(&bindings, Binding{ch, i})
		}
	}
}

// The command bound to this key press, if any.
key_command :: proc(key: u32, mods: Mods) -> (cmd: int, ok: bool) {
	k, m := key, mods
	if k == K_ISO_LEFT_TAB do k, m = K_TAB, m + {.Shift} // Shift+Tab arrives as ISO_Left_Tab
	for b in bindings do if b.chord.key == k && b.chord.mods == m do return b.cmd, true
	return -1, false
}

// The keys of a command as shown in menus and the palette ("Ctrl+C").
command_keys :: proc(act: Act, arg := 0) -> string {
	for b in bindings do if COMMANDS[b.cmd].act == act && COMMANDS[b.cmd].arg == arg do return chord_name(b.chord)
	return ""
}

// Any key of the action (menus show it next to the item).
command_keys_any :: proc(act: Act) -> string {
	for b in bindings do if COMMANDS[b.cmd].act == act do return chord_name(b.chord)
	return ""
}

run_command :: proc(i: int) {
	c := COMMANDS[i]
	push(c.act, c.arg)
}

// ---------------------------------------------------------------------------
// vim-style keys (input { vim on })

@(private = "file") vim_prefix: u32 // first key of gg / yy / dd
@(private = "file") vim_prefix_at: i64

// Handles a plain key in vim mode; true if it was one.
vim_key :: proc(key: u32, mods: Mods) -> bool {
	if !cfg.vim || .Ctrl in mods || .Alt in mods do return false
	shift := .Shift in mods
	prefix := vim_prefix if ticks_ms() - vim_prefix_at < 1000 else 0
	vim_prefix = 0
	cols := app.cols if app.grid else 1
	switch key {
	case 'j': move_focus(cols, shift)
	case 'k': move_focus(-cols, shift)
	case 'h':
		if app.grid do move_focus(-1, shift)
		else if tree_mode() do tree_key(false)
		else do push(.Up)
	case 'l':
		if app.grid do move_focus(1, shift)
		else if tree_mode() do tree_key(true)
		else do push(.Open, -1)
	case '-': push(.Up)
	case '/': push(.Search)
	case 'p': push(.Paste)
	case 'g':
		if shift do move_focus(len(app.view), false) // G: last
		else if prefix == 'g' do move_focus(-len(app.view), false) // gg: first
		else {vim_prefix, vim_prefix_at = 'g', ticks_ms()}
	case 'y', 'd':
		if prefix == key do push(.Copy if key == 'y' else .Cut) // yy / dd
		else {vim_prefix, vim_prefix_at = key, ticks_ms()}
	case:
		return false
	}
	return true
}

// Tree view: → unfolds the focused folder, ← folds it.
tree_key :: proc(open: bool) {
	if app.focus < 0 do return
	vi := app.view[app.focus]
	e := app.entries[vi]
	if e.is_dir && (e.name in app.expanded) != open do push(.Tree_Toggle, vi)
}

// ---------------------------------------------------------------------------
// Type to jump (input { type-to jump }): letters move to the first name starting with them

@(private = "file") jump_buf: [dynamic]u8
@(private = "file") jump_at: i64

JUMP_RESET_MS :: 1000

// Index in the view of the item to jump to for prefix q (lowercase), searching from `from`;
// -1 if none. A repeated single letter ("aaa") cycles through names starting with "a".
jump_target :: proc(names: []string, q: string, from: int) -> (k: int, cycled: bool) {
	n := len(names)
	if n == 0 || q == "" do return -1, false
	try :: proc(names: []string, q: string, start: int) -> int {
		for i in 0 ..< len(names) {
			k := (start + i) %% len(names)
			if strings.has_prefix(strings.to_lower(names[k], context.temp_allocator), q) do return k
		}
		return -1
	}
	first, size := utf8.decode_rune_in_string(q)
	single := size == len(q)
	start := max(from, 0) + (1 if single else 0) // a new first letter looks past the current item
	if k = try(names, q, start); k >= 0 do return k, false
	same := true
	for r in q do if r != first {same = false; break}
	if same && !single do return try(names, q[:size], max(from, 0) + 1), true
	return -1, false
}

type_jump :: proc(s: string) {
	now := ticks_ms()
	if now - jump_at > JUMP_RESET_MS do clear(&jump_buf)
	jump_at = now
	append(&jump_buf, s)
	names := make([]string, len(app.view), context.temp_allocator)
	for vi, k in app.view do names[k] = filepath.base(app.entries[vi].name)
	q := strings.to_lower(string(jump_buf[:]), context.temp_allocator)
	k, cycled := jump_target(names, q, app.focus)
	if cycled do resize(&jump_buf, utf8.rune_size(utf8.rune_at_pos(string(jump_buf[:]), 0)))
	if k < 0 do return
	clear_sel()
	app.entries[app.view[k]].sel = true
	app.focus, app.anchor = k, k
	ensure_visible(k)
}

jump_deadline :: proc() -> i64 {return jump_at + JUMP_RESET_MS if len(jump_buf) > 0 && ticks_ms() - jump_at <= JUMP_RESET_MS else 0}

// The typed prefix, shown at the bottom of the file area while it is active.
draw_jump_hint :: proc(b: Rect) {
	if len(jump_buf) == 0 || ticks_ms() - jump_at > JUMP_RESET_MS do return
	label := string(jump_buf[:])
	tw := f32(text_width(label, fs(14), true))
	r := Rect{b.x + (b.w - tw - px(28)) / 2, b.y + b.h - px(48), tw + px(28), px(32)}
	rrect(r, r.h / 2, POP_BG)
	rrect(r, r.h / 2, with_alpha(ACCENT, 160), px(1))
	text(r.x + px(14), baseline(r, fs(14)), label, fs(14), FG, true)
}

// ---------------------------------------------------------------------------
// Command palette (Ctrl+Shift+P): every command and custom action, filtered as you type

Pal_Item :: struct {
	label, keys: string,
	act:         Act,
	arg:         int,
	score:       int,
	s:           string, // e.g. the folder to go to
}

Pal_Mode :: enum {Commands, Versions}

pal_sel: int
pal_mode: Pal_Mode

// Higher is better; 0 = no match. A substring beats letters in order ("cp" → "コピー" no, "copy" yes).
fuzzy_score :: proc(hay, q: string) -> int {
	if q == "" do return 1
	h := strings.to_lower(hay, context.temp_allocator)
	if i := strings.index(h, q); i >= 0 do return 100 - min(i, 50)
	i := 0
	for r in q {
		j := strings.index_rune(h[i:], r)
		if j < 0 do return 0
		i += j + utf8.rune_size(r)
	}
	return 10
}

palette_items :: proc() -> [dynamic]Pal_Item {
	q := strings.to_lower(strings.trim_space(edit_str(&app.dlg_edit)), context.temp_allocator)
	out := make([dynamic]Pal_Item, context.temp_allocator)
	if pal_mode == .Versions {
		for v, i in versions {
			label := fmt.tprintf("%s　%s", full_date(v.mtime), v.snap)
			if s := fuzzy_score(label, q); s > 0 do append(&out, Pal_Item{label, format_size(v.size), .Restore_Version, i, s, ""})
		}
		return out // newest first, as found
	}
	for c, i in COMMANDS {
		s := max(fuzzy_score(tr(c.label), q), fuzzy_score(c.name, q))
		if s == 0 do continue
		keys := ""
		for b in bindings do if b.cmd == i {keys = chord_name(b.chord); break}
		append(&out, Pal_Item{c.label, keys, c.act, c.arg, s, ""})
	}
	if q != "" { // frequently used folders
		for f in frecent_matches(q, time.time_to_unix(time.now()), 6) {
			label := strings.concatenate({tr("フォルダー: "), tilde_path(f.path)}, context.temp_allocator)
			append(&out, Pal_Item{label, "", .Navigate, 0, 60 + int(min(f.score, 39)), f.path})
		}
	}
	for a, i in cfg.actions {
		label := strings.concatenate({tr("アクション: "), a.name}, context.temp_allocator)
		if s := fuzzy_score(label, q); s > 0 do append(&out, Pal_Item{label, "", .Custom_Action, i, s, ""})
	}
	slice.stable_sort_by(out[:], proc(a, b: Pal_Item) -> bool {return a.score > b.score})
	return out
}

open_palette :: proc(mode := Pal_Mode.Commands) {
	pal_mode = mode
	app.dialog = .Palette
	edit_set(&app.dlg_edit, "")
	app.edit_focus = .Dialog
	pal_sel = 0
}

palette_run :: proc(it: Pal_Item) {
	app.dialog = .None
	app.edit_focus = .None
	push(it.act, it.arg, it.s)
}

// Up/Down/Enter in the palette; true if handled.
palette_key :: proc(key: u32) -> bool {
	items := palette_items()
	switch key {
	case K_UP:   pal_sel = max(pal_sel - 1, 0)
	case K_DOWN: pal_sel = min(pal_sel + 1, len(items) - 1)
	case K_RETURN, K_KP_ENTER:
		if pal_sel >= 0 && pal_sel < len(items) do palette_run(items[pal_sel])
	case:
		return false
	}
	return true
}

draw_palette :: proc(W, H: f32) {
	p := progress(app.dlg_t0, 0.18)
	fill({0, 0, W, H}, hex(0x000000, u8(70 * p)))
	draw_alpha = u32(p * 255)
	defer draw_alpha = 255
	items := palette_items()
	pal_sel = clamp(pal_sel, 0, max(len(items) - 1, 0))
	rows := min(len(items), 10)
	row_h := px(34)
	w := min(px(560), W - px(32))
	h := px(64) + f32(rows) * row_h + (px(8) if rows > 0 else 0)
	r := Rect{(W - w) / 2, px(72) - (1 - p) * px(16), w, h}
	rrect(r, px(14), POP_BG)
	rrect(r, px(14), LINE, px(1))
	draw_edit(&app.dlg_edit, {r.x + px(12), r.y + px(12), r.w - px(24), px(40)}, true, I_SEARCH)
	first := max(0, pal_sel - rows + 1)
	for i in 0 ..< rows {
		k := first + i
		it := items[k]
		rr := Rect{r.x + px(8), r.y + px(60) + f32(i) * row_h, r.w - px(16), row_h}
		if k == pal_sel do rrect(rr, px(8), SEL)
		else if hovering(rr) do rrect(rr, px(8), HOVER)
		text(rr.x + px(12), baseline(rr, fs(14)), ellipsize(it.label, fs(14), rr.w - px(150)), fs(14), FG)
		if it.keys != "" {
			kw := f32(text_width(it.keys, fs(12)))
			text(rr.x + rr.w - kw - px(12), baseline(rr, fs(12)), it.keys, fs(12), DIM)
		}
		if clicked(rr) do palette_run(it)
	}
	if hovering(r) == false && app.pressed do push(.Dialog_Cancel)
}
