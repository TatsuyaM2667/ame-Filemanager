package main

// Ame-FileManager GUI: a GNOME Files–style file manager drawn in software on a
// translucent SDL3 window. Odin all the way down; no GTK, no GPU context.

import "core:c/libc"
import "core:fmt"
import "core:math"
import "core:mem/virtual"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:time"
import "core:unicode/utf8"
import gf "../core"

// ---------------------------------------------------------------------------
// Theme (matches the ame-shell terminal: #060913 @ 0.7, #cdd6f4 text, #89b4fa accent)

// Set from config.ame by apply_theme (settings.odin); these are the dark defaults.
BG: Color
FG := Color{0xcd, 0xd6, 0xf4, 255}
DIM := Color{0xcd, 0xd6, 0xf4, 150}
ACCENT := Color{0x89, 0xb4, 0xfa, 255}
HOVER := Color{0xff, 0xff, 0xff, 16}
ACTIVE := Color{0xff, 0xff, 0xff, 30}
LINE := Color{0xff, 0xff, 0xff, 22}
SEL := Color{0x89, 0xb4, 0xfa, 70}
POP_BG := Color{0x14, 0x18, 0x24, 250}
DANGER := Color{0xf3, 0x8b, 0xa8, 255}
ON_ACCENT := Color{0x06, 0x09, 0x13, 255} // text on accent-colored buttons

// Font Awesome codepoints in Symbols Nerd Font
I_BACK :: 0xf053
I_FWD :: 0xf054
I_SEARCH :: 0xf002
I_GRID :: 0xf009
I_LIST :: 0xf03a
I_MENU :: 0xf0c9
I_CLOSE :: 0xf00d
I_HOME :: 0xf015
I_DESKTOP :: 0xf108
I_DOCS :: 0xf15c
I_DOWNLOAD :: 0xf019
I_MUSIC :: 0xf001
I_PICTURES :: 0xf03e
I_VIDEO :: 0xf008
I_TRASH :: 0xf1f8
I_DRIVE :: 0xf0a0
I_FOLDER_OPEN :: 0xf07c
I_LINK :: 0xf0c1
I_SORT_UP :: 0xf0de
I_SORT_DOWN :: 0xf0dd
I_PLUS :: 0xf067
I_SORT_MENU :: 0xf160 // sort-amount-asc

// ---------------------------------------------------------------------------
// State

Entry :: struct {
	name:                     string,
	size, mtime:              i64,
	btime, atime:             i64, // created (0 if unknown) / last accessed
	is_dir, is_link, hidden:  bool,
	sel:                      bool,
	content_hit:              bool, // listed because its text matched the search ("中身")
	kind:                     Kind,
}

Place :: struct {
	label: string,
	icon:  rune,
	path:  string,
}

Act :: enum {
	None, Open, Back, Forward, Up, Home, Navigate, Path_Edit, Search, View_Grid, View_List,
	Main_Menu, Context, Copy, Cut, Paste, Rename, Trash, Delete, Restore, Mkdir, Select_All,
	Terminal, Hidden, Reload, Empty_Trash, Sort, Dialog_Ok, Dialog_Cancel, Close, Extract, Compress,
	New_Tab, Close_Tab, Switch_Tab, Next_Tab, Convert, Preview, Split, Undo,
	Side_Menu, Bookmark, Remove_Bookmark, Props, Rule, Unrule, Play_All,
	Tag_Pick, Tag_New, Tag_Rename, Tag_Delete, View_Tree, Tree_Toggle, Play_Entry, Play_Dir, Copy_Path,
	Sort_Menu, Sort_By, Sort_Dir, Dirs_First, Group_Menu, Group_By, New_File, Select_Pattern,
	Open_Menu, Open_With_Menu, Open_With, Folder_Sizes, Compare, Connect,
	Lang_Filter_Menu, Lang_Filter,
	Palette, Term_Panel, Bulk_Rename, Settings, Type_Mode, Custom_Action, Arc_Extract,
	Versions, Restore_Version, Reveal,
}

Pending :: struct {
	act: Act,
	i:   int,
	s:   string,
}

Dialog :: enum {
	None, Rename, Mkdir, Compress, Confirm_Delete, Confirm_Empty_Trash, Props, Batch_Rename, Tag_Edit, Tag_Pick,
	New_File, Select_Pattern, Connect, Uninstall, Cleanup, Overwrite, Palette, Conflict,
}

Focus :: enum {
	None, Path, Search, Dialog, Chooser,
}

Sort_Key :: enum {
	Name, Modified, Created, Accessed, Size, Type, Ext, Tag, Lang,
}

Edit :: struct {
	buf:         [dynamic]u8,
	cur, anchor: int,
	pre:         string,
}

Menu_Item :: struct {
	label:   string,
	act:     Act,
	key:     string,
	ok:      bool,
	colors:  bool, // row of tag color dots
	arg:     int, // passed to the action when has_arg (sort key, group)
	has_arg: bool,
	on:      bool, // current choice: drawn highlighted
	image:   string, // SVG icon path (apps in "open with"), instead of the action's glyph
	logo:    string, // a bundled logo (assets/icons) instead of the glyph (language filter)
}

Tab :: struct {
	cwd:       string,
	back, fwd: [dynamic]string,
	scroll:    f32,
}

// Everything that belongs to one file pane (two of them in split view).
Pane :: struct {
	is_right:          bool, // which half it occupies in split view
	tabs:              [dynamic]Tab, // the current tab's fields live in App; tabs[cur_tab] is refreshed on switch
	cur_tab:           int,
	tab_x:             f32, // animated position of the active-tab highlight
	cwd:               string,
	listing:           virtual.Arena,
	// recursive search: results are appended after the base listing
	search_arena:      virtual.Arena,
	base_count:        int,
	walk_stack:        [dynamic]string,
	walk_q:            string,
	walking:           bool,
	entries:           [dynamic]Entry,
	view:              [dynamic]int,
	back, fwd:         [dynamic]string,
	scroll, scroll_to: f32, // displayed / target (smooth scrolling)
	nav_t0, nav_dir:   f32,
	focus, anchor:     int,
	band_on:           bool,
	band_x, band_y:    f32,
	body:              Rect,
	cols:              int,
	search:            Edit,
	searching:         bool,
	git:               map[string]u8, // git status of entries (first path component)
	groups:            [dynamic]Group, // sections of the view when grouping
	lay:               [dynamic]Rect, // item rects (body coordinates), rebuilt each frame
	hdrs:              [dynamic]Header, // group headers placed by layout_items
	lay_h:             f32,
	expanded:          map[string]f32, // tree view: expanded folders (rel name -> time expanded)
	tree_loaded:       map[string]bool, // tree view: folders whose children are in entries
}

App :: struct {
	using pane:        Pane, // the active pane
	other:             Pane, // the inactive pane (split view)
	split:             bool,
	ime_rect:          [4]i32,
	text_clip:         string,
	S:                 f32,
	running:           bool,
	home, trash_files: string,
	places:            [dynamic]Place,
	grid, show_hidden: bool,
	tree:              bool, // tree view (Obsidian-style); grid is false then
	sort:              Sort_Key,
	sort_desc:         bool,
	dirs_first:        bool,
	group:             Group_By,
	now, dt, last_t:   f32,
	animating:         bool, // something is still moving: keep drawing frames
	text_cursor:       bool, // pointer is over a text field this frame
	lang_filter:       string, // show only entries of this language / framework ("" = all)
	menu_t0, dlg_t0:   f32,
	toast_t0:          f32,
	prev_dialog:       Dialog,
	prev_menu:         bool,
	edit_focus:        Focus,
	path_edit:         Edit,
	dlg_edit:          Edit,
	dialog:            Dialog,
	dialog_target:     int,
	menu_open:         bool,
	menu_main:         bool,
	menu_pos:          [2]f32,
	menu_items:        [dynamic]Menu_Item,
	clip:              [dynamic]string,
	clip_cut:          bool,
	toast:             string,
	toast_until:       i64,
	toast_undo:        bool, // show a 元に戻す button
	ops_h:             f32, // height of the operations panel (toasts sit above it)
	// input for the current frame
	mx, my:            f32,
	pressed, released: bool,
	held:              bool,
	button, clicks:    u8,
	wheel:             f32,
	mod:               Mods,
	cdrag_on:          bool, // Ctrl held on an item: a drag opens the convert donut
	cdrag_x, cdrag_y:  f32,
	cdrag_toggle:      int, // entry to deselect if it turns out to be a plain Ctrl+click
	idrag_on:          bool, // pressed on an item: a drag starts drag-and-drop
	idrag_x, idrag_y:  f32,
	dnd_on:            bool, // something is being dragged over the window
	dnd_x, dnd_y:      f32,
	blocked:           bool,
	hdr_hot:           [dynamic]Rect,
	header_h:          f32,
	text_input_on:     bool,
	pending:           [dynamic]Pending,
}

app: App

px :: #force_inline proc(v: f32) -> f32 {return v * app.S}
fs :: #force_inline proc(v: f32) -> i32 {return i32(math.round(v * app.S))}

push :: proc(act: Act, i := 0, s := "") {
	append(&app.pending, Pending{act, i, s})
}

toastf :: proc(format: string, args: ..any) {
	delete(app.toast)
	app.toast = fmt.aprintf(format, ..args)
	app.toast_until = ticks_ms() + 3500
	app.toast_t0 = now_s()
	app.toast_undo = false
}

now_s :: proc() -> f32 {return f32(ticks_ms()) / 1000}

// Speed factor for eased motion; "no animation" jumps straight to the target.
anim_k :: proc() -> f32 {return cfg.anim if cfg.anim > 0 else 1000}

ease_out :: proc(x: f32) -> f32 {
	x := clamp(x, 0, 1)
	return 1 - (1 - x) * (1 - x) * (1 - x)
}

// GF_STATS=1: once a second (when anything happened) frames drawn, loop wake-ups and the
// average time spent drawing a frame, on stderr. For checking that idle means idle.
stats: struct {
	on:                     bool,
	frames, wakeups:        int,
	partial, unchanged:     int, // frames drawn in a rect only / not sent (nothing changed)
	sent_px:                i64, // damaged pixels sent to the compositor
	draw_us, since:         i64,
}

stats_tick :: proc() {
	stats.wakeups += 1
	now := ticks_ms()
	if now - stats.since < 1000 do return
	if stats.wakeups > 1 || stats.frames > 0 {
		fmt.eprintfln("stats: %d frames (%d partial, %d unchanged), %d wake-ups, %.2f ms/frame, %.1f Mpx sent",
			stats.frames, stats.partial, stats.unchanged, stats.wakeups, f64(stats.draw_us) / 1000 / f64(max(stats.frames, 1)), f64(stats.sent_px) / 1e6)
	}
	stats.frames, stats.wakeups, stats.draw_us, stats.since = 0, 0, 0, now
	stats.partial, stats.unchanged, stats.sent_px = 0, 0, 0
}

// Two-finger swipe on a touchpad (horizontal scrolling): back / forward, once per swipe.
@(private = "file") swipe_sum: f32
@(private = "file") swipe_fired: bool
@(private = "file") swipe_at: i64

swipe :: proc(dx, dy: f32) -> bool {
	if dx == 0 && dy == 0 { // fingers lifted
		swipe_sum, swipe_fired = 0, false
		return false
	}
	now := ticks_ms()
	if now - swipe_at > 400 do swipe_sum, swipe_fired = 0, false // a new gesture
	swipe_at = now
	if dx == 0 || swipe_fired || app.blocked || app.menu_open || app.dialog != .None || pv.open do return false
	swipe_sum += dx
	if abs(swipe_sum) < 120 do return false
	swipe_fired = true
	push(.Forward if swipe_sum > 0 else .Back)
	return true
}

// A redraw wanted at a time (progress, spinners): one wake-up then, instead of every frame.
redraw_at: i64
// What those redraws cover (buffer px), so the frame can be drawn there only (damage.odin);
// a call without a rect means the whole window.
redraw_area: [4]i32
redraw_whole: bool

redraw_in :: proc(ms: i64, r := Rect{}) {
	t := ticks_ms() + ms
	if redraw_at == 0 || t < redraw_at do redraw_at = t
	if r.w <= 0 || r.h <= 0 {
		redraw_whole = true
		return
	}
	b := [4]i32{i32(math.floor(r.x)), i32(math.floor(r.y)), i32(math.ceil(r.x + r.w)), i32(math.ceil(r.y + r.h))}
	if redraw_area[2] <= redraw_area[0] do redraw_area = b
	else do redraw_area = {min(redraw_area[0], b[0]), min(redraw_area[1], b[1]), max(redraw_area[2], b[2]), max(redraw_area[3], b[3])}
}

when ODIN_OS == .Linux {
	foreign import libc_prctl "system:c"
	@(default_calling_convention = "c")
	foreign libc_prctl {
		@(link_name = "prctl") c_prctl :: proc(option: i32, #c_vararg args: ..any) -> i32 ---
	}
	PR_SET_TIMERSLACK :: 29
}

// Eased 0..1 progress of an animation that started at t0; keeps frames coming until done.
progress :: proc(t0, dur: f32) -> f32 {
	if cfg.anim <= 0 do return 1 // animations off
	p := (app.now - t0) * cfg.anim / dur
	if p < 1 do app.animating = true
	return ease_out(p)
}

status_text :: proc(st: gf.OperationStatus) -> string {
	#partial switch st {
	case .ErrorNotFound:   return tr("見つかりません")
	case .ErrorPermission: return tr("権限がありません")
	case .ErrorExists:     return tr("同じ名前のアイテムが既にあります")
	case .ErrorIO:         return tr("入出力エラー")
	case .ErrorInvalidPath: return tr("不正なパスです")
	}
	return tr("エラー")
}

// ---------------------------------------------------------------------------
// Directory model

kind_of :: proc(name: string, mode: os.Permissions) -> Kind {
	if _, _, ok := archive_kind(name); ok do return .Archive
	ext := strings.to_lower(filepath.ext(name), context.temp_allocator)
	switch ext {
	case ".png", ".jpg", ".jpeg", ".gif", ".webp", ".svg", ".bmp", ".avif", ".heic", ".tiff", ".ico", ".xcf", ".kra":
		return .Image
	case ".mp4", ".mkv", ".webm", ".mov", ".avi", ".m4v", ".wmv", ".flv":
		return .Video
	case ".mp3", ".flac", ".ogg", ".wav", ".m4a", ".opus", ".aac", ".wma":
		return .Audio
	case ".zip", ".tar", ".gz", ".xz", ".zst", ".7z", ".rar", ".bz2", ".tgz", ".deb", ".apk", ".rpm", ".iso":
		return .Archive
	case ".pdf":
		return .Pdf
	case ".doc", ".docx", ".odt", ".xls", ".xlsx", ".ods", ".ppt", ".pptx", ".odp", ".rtf", ".epub":
		return .Document
	case ".c", ".h", ".cpp", ".hpp", ".odin", ".zig", ".py", ".js", ".ts", ".tsx", ".jsx", ".rs", ".go",
	     ".java", ".kt", ".sh", ".html", ".css", ".json", ".toml", ".yaml", ".yml", ".xml", ".lua", ".rb", ".r", ".lean":
		return .Code
	case ".txt", ".md", ".log", ".csv", ".ini", ".conf", ".cfg", "":
		if ext == "" && .Execute_User in mode do return .Exec
		return .Text
	}
	if _, ok := lang_of(name); ok do return .Code // languages without a case above (Ruby, Swift, Haskell…)
	return .Exec if .Execute_User in mode else .Generic
}

load :: proc(path: string) -> bool {
	dir_counts_clear()
	if path != app.cwd do folder_sizes_clear() // a reload keeps them
	if path == STORAGE {
		virtual.arena_free_all(&app.listing)
		stop_walk()
		clear(&app.entries)
		app.base_count = 0
		return true
	}
	if path == RECENT {
		virtual.arena_free_all(&app.listing)
		stop_walk()
		return load_recent_view()
	}
	if strings.has_prefix(path, "tag:") {
		virtual.arena_free_all(&app.listing)
		stop_walk()
		return load_tag_view(path)
	}
	if is_arc_path(path) {
		virtual.arena_free_all(&app.listing)
		stop_walk()
		return load_arc_view(path)
	}
	infos, err := os.read_all_directory_by_path(path, context.temp_allocator)
	if err != nil {
		toastf(tr("「%s」を開けません"), filepath.base(path))
		return false
	}
	virtual.arena_free_all(&app.listing)
	stop_walk()
	clear(&app.entries)
	a := virtual.arena_allocator(&app.listing)
	for fi in infos {
		e := Entry {
			name  = strings.clone(fi.name, a),
			size  = fi.size,
			mtime = fi.modification_time._nsec / 1_000_000_000,
			btime = fi.creation_time._nsec / 1_000_000_000,
			atime = fi.access_time._nsec / 1_000_000_000,
		}
		e.is_link = fi.type == .Symlink
		e.is_dir = fi.type == .Directory || (e.is_link && os.is_dir(fi.fullpath))
		e.hidden = strings.has_prefix(fi.name, ".") || strings.has_suffix(fi.name, "~")
		e.kind = kind_of(fi.name, fi.mode)
		append(&app.entries, e)
	}
	app.base_count = len(app.entries)
	return true
}

// Natural, case-insensitive compare ("file2" < "file10").
natural_less :: proc(a, b: string) -> bool {
	i, j := 0, 0
	for i < len(a) && j < len(b) {
		ca, cb := a[i], b[j]
		if is_digit(ca) && is_digit(cb) {
			si, sj := i, j
			for i < len(a) && is_digit(a[i]) do i += 1
			for j < len(b) && is_digit(b[j]) do j += 1
			na := strings.trim_left(a[si:i], "0")
			nb := strings.trim_left(b[sj:j], "0")
			if len(na) != len(nb) do return len(na) < len(nb)
			if na != nb do return na < nb
			continue
		}
		la, lb := to_lower(ca), to_lower(cb)
		if la != lb do return la < lb
		i += 1
		j += 1
	}
	return len(a) - i < len(b) - j
}
is_digit :: proc(c: u8) -> bool {return c >= '0' && c <= '9'}
to_lower :: proc(c: u8) -> u8 {return c + 32 if c >= 'A' && c <= 'Z' else c}


refilter :: proc() {
	clear(&app.view)
	q := strings.to_lower(edit_str(&app.search), context.temp_allocator) if app.searching else ""
	if q != app.walk_q {
		start_walk(q)
		content_start(q)
	}
	for e, i in app.entries {
		if i >= app.base_count && q == "" do break
		if !app.show_hidden && e.hidden do continue
		if chooser_hides(&app.entries[i]) do continue
		if q != "" && !e.content_hit && !strings.contains(strings.to_lower(filepath.base(e.name), context.temp_allocator), q) do continue
		if app.lang_filter != "" {
			_, label := entry_lang(&app.entries[i])
			if label != app.lang_filter do continue
		}
		append(&app.view, i)
	}
	prepare_sort()
	slice.sort_by(app.view[:], entry_less)
	if tree_mode() do build_tree_view()
	build_groups()
	if app.focus >= len(app.view) do app.focus = len(app.view) - 1
}

Nav :: enum {
	Push, Back, Forward, Replace,
}

go_to :: proc(path: string, mode := Nav.Push, select_name := "") -> bool {
	when ODIN_OS == .Windows {
		if path == app.trash_files { // the Recycle Bin is Explorer's own view
			spawn({OPEN_TOOL, path})
			return false
		}
	}
	p := path
	if is_arc_path(p) {
		c, _ := filepath.clean(p[len(ARC_PREFIX):], context.temp_allocator)
		p = strings.concatenate({ARC_PREFIX, c}, context.temp_allocator)
	} else if !strings.has_prefix(p, "tag:") && p != RECENT && p != STORAGE {
		if !filepath.is_abs(p) do p, _ = filepath.join({app.cwd, p}, context.temp_allocator)
		p, _ = filepath.clean(p, context.temp_allocator)
	}
	if !load(p) do return false
	new_cwd := strings.clone(p)
	switch mode {
	case .Push:
		if app.cwd != "" do append(&app.back, app.cwd)
		for s in app.fwd do delete(s)
		clear(&app.fwd)
	case .Back:    append(&app.fwd, app.cwd)
	case .Forward: append(&app.back, app.cwd)
	case .Replace: delete(app.cwd)
	}
	if (new_cwd == STORAGE) != (app.cwd == STORAGE) { // entering / leaving the storage page
		if new_cwd == STORAGE do storage_open()
		else do storage_close()
	}
	app.cwd = new_cwd
	apply_folder_prefs(p)
	if mode != .Replace && filepath.is_abs(p) && !in_trash() do frecent_visit(p, time.time_to_unix(time.now()))
	if mode != .Replace {
		app.scroll, app.scroll_to = 0, 0
		for k in app.expanded do delete(k)
		clear(&app.expanded)
		if !app.split do thumbs_clear() // keep memory to the folder on screen
		projects_clear()
		app.nav_t0 = now_s()
		app.nav_dir = -1 if mode == .Back else 1
		app.focus, app.anchor = -1, -1
		app.searching = false
		app.lang_filter = "" // a filter belongs to the folder it was chosen in
		if app.edit_focus == .Search || app.edit_focus == .Path do app.edit_focus = .None
	}
	refilter()
	git_refresh()
	if select_name != "" {
		for vi, k in app.view {
			if app.entries[vi].name == select_name {
				app.entries[vi].sel = true
				app.focus, app.anchor = k, k
				ensure_visible(k)
			}
		}
	}
	title := fmt.tprintf("%s — Ame-FileManager", location_name())
	if chooser_active() do title = chooser.title if chooser.title != "" else ("保存" if chooser.mode == .Save else "ファイルを選択")
	plat_set_title(string(title))
	return true
}

reload :: proc() {
	// keep selection by name across reloads
	keep := make(map[string]bool, context.temp_allocator)
	for e in app.entries do if e.sel do keep[strings.clone(e.name, context.temp_allocator)] = true
	cwd := strings.clone(app.cwd, context.temp_allocator)
	if !go_to(cwd, .Replace) {
		go_to(app.home, .Push)
		return
	}
	for &e in app.entries do e.sel = e.name in keep
}

in_trash :: proc() -> bool {
	return app.cwd == app.trash_files
}

location_name :: proc() -> string {
	if in_trash() do return "ゴミ箱"
	if is_recent_view() do return "最近使用したファイル"
	if is_storage_view() do return "ストレージ"
	if is_tag_view() {
		id, _ := strconv.parse_uint(app.cwd[4:])
		if t := tag_by_id(u8(id)); t != nil do return t.name
	}
	if app.cwd == app.home do return "ホーム"
	if app.cwd == "/" do return "/"
	return filepath.base(app.cwd)
}

full_path :: proc(name: string) -> string {
	if is_tag_view() do return strings.concatenate({"/", name}, context.temp_allocator) // names are absolute there
	p, _ := filepath.join({app.cwd, name}, context.temp_allocator)
	return p
}

selection :: proc() -> [dynamic]int {
	out := make([dynamic]int, context.temp_allocator)
	for vi in app.view do if app.entries[vi].sel do append(&out, vi)
	return out
}

clear_sel :: proc() {
	for &e in app.entries do e.sel = false
}

format_size :: proc(size: i64) -> string {
	if size < 1000 do return fmt.tprintf(tr("%d バイト"), size)
	units := [?]string{"kB", "MB", "GB", "TB"}
	v := f64(size) / 1000
	u := 0
	for v >= 1000 && u < len(units) - 1 {
		v /= 1000
		u += 1
	}
	return fmt.tprintf("%.1f %s", v, units[u])
}

format_time :: proc(t: i64) -> string {
	tt := libc.time_t(t)
	now := libc.time(nil)
	tm := libc.localtime(&tt)^
	nt := libc.localtime(&now)^
	if tm.tm_year == nt.tm_year && tm.tm_yday == nt.tm_yday do return fmt.tprintf("%02d:%02d", tm.tm_hour, tm.tm_min)
	if tm.tm_year == nt.tm_year && tm.tm_yday == nt.tm_yday - 1 do return fmt.tprintf(tr("昨日 %02d:%02d"), tm.tm_hour, tm.tm_min)
	if tm.tm_year == nt.tm_year do return fmt.tprintf(tr("%d月%d日"), tm.tm_mon + 1, tm.tm_mday)
	return fmt.tprintf(tr("%d年%d月%d日"), tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday)
}

place_icon_for :: proc(path: string) -> rune {
	for p in app.places do if p.path == path && p.icon != I_HOME && p.icon != I_DRIVE && p.icon != I_TRASH do return p.icon
	return 0
}

// ---------------------------------------------------------------------------
// File operations

unique_dest :: proc(dir, name: string) -> string {
	dst, _ := filepath.join({dir, name}, context.temp_allocator)
	if !os.exists(dst) do return dst
	ext := filepath.ext(name)
	stem := name[:len(name) - len(ext)]
	if strings.has_prefix(name, ".") && ext == name do stem, ext = name, ""
	if os.is_dir(dst) do stem, ext = name, "" // folders have no extension: "R-4.5.1 (コピー)", not "R-4.5 (コピー).1"
	for n := 1; ; n += 1 {
		label := tr("(コピー)") if n == 1 else fmt.tprintf(tr("(コピー %d)"), n)
		dst, _ = filepath.join({dir, fmt.tprintf("%s %s%s", stem, label, ext)}, context.temp_allocator)
		if !os.exists(dst) do return dst
	}
}

do_paste :: proc() {
	srcs, cut := app.clip[:], app.clip_cut
	external := false
	if !plat_clipboard_is_ours() {
		// someone else's clipboard: their files, or else their image / text as a new file
		srcs, cut = nil, false
		if ext, ext_cut, ok := plat_get_clipboard_files(); ok do srcs, cut, external = ext[:], ext_cut, true
	}
	if len(srcs) == 0 {
		if !paste_as_file() do toastf(tr("クリップボードは空です"))
		return
	}
	start_op(srcs, app.cwd, cut) // background, with progress + cancel
	if cut && !external {
		for s in app.clip do delete(s)
		clear(&app.clip)
	}
}

clip_selection :: proc(cut: bool) {
	sel := selection()
	if len(sel) == 0 do return
	for s in app.clip do delete(s)
	clear(&app.clip)
	for vi in sel do append(&app.clip, strings.clone(full_path(app.entries[vi].name)))
	app.clip_cut = cut
	plat_set_clipboard_files(app.clip[:], cut)
	n := len(sel)
	if n == 1 do toastf(tr("「%s」を切り取りました") if cut else tr("「%s」をコピーしました"), app.entries[sel[0]].name)
	else do toastf(tr("%d 個のアイテムを切り取りました") if cut else tr("%d 個のアイテムをコピーしました"), n)
}

do_trash :: proc() {
	sel := selection()
	if len(sel) == 0 do return
	if in_trash() {
		app.dialog = .Confirm_Delete
		return
	}
	paths := make([dynamic]string, context.temp_allocator)
	for vi in sel do append(&paths, strings.clone(full_path(app.entries[vi].name), context.temp_allocator))
	trash_paths(paths[:])
}

trash_paths :: proc(paths: []string) {
	n, failed := 0, 0
	last := ""
	undo := make([dynamic][2]string, context.temp_allocator)
	for path in paths {
		if st, tname := gf.trash_path_named(path); st == .Success {
			n += 1
			last = strings.clone(filepath.base(path), context.temp_allocator)
			append(&undo, [2]string{path, strings.clone(tname, context.temp_allocator)})
		} else do failed += 1
	}
	if len(undo) > 0 do push_undo(.Trash, undo[:])
	reload()
	if failed > 0 do toastf(tr("%d 個はゴミ箱へ移動できませんでした（Shift+Delete で完全に削除できます）"), failed)
	else if n == 1 do toast_undo(fmt.tprintf(tr("「%s」をゴミ箱へ移動しました"), last))
	else do toast_undo(fmt_items(n, "ゴミ箱へ移動しました"))
}

do_delete :: proc() {
	failed := 0
	for vi in selection() {
		name := app.entries[vi].name
		st := gf.delete_from_trash(name) if in_trash() else gf.delete_path(full_path(name))
		if st != .Success do failed += 1
	}
	reload()
	if failed > 0 do toastf(tr("%d 個のアイテムを削除できませんでした"), failed)
}

do_restore :: proc() {
	failed := 0
	for vi in selection() {
		if gf.restore_from_trash(app.entries[vi].name) != .Success do failed += 1
	}
	reload()
	if failed > 0 do toastf(tr("%d 個のアイテムを元に戻せませんでした（元の場所に同名のアイテムがあります）"), failed)
}

open_entry :: proc(vi: int) {
	e := app.entries[vi]
	p := full_path(e.name)
	if e.is_dir {
		go_to(p)
		return
	}
	if in_archive() { // a file inside an archive: extract just it, then open
		arc_open_file(vi)
		return
	}
	if chooser_active() { // picking a file for another app: opening it means choosing it
		chooser_open(vi)
		return
	}
	if arc_openable(e.name) { // archives open like folders
		go_to(strings.concatenate({ARC_PREFIX, p}, context.temp_allocator))
		return
	}
	if is_audio(e) {
		music_play_entry(vi) // songs play right here, Apple Music style
		return
	}
	if viewer_handles(e) {
		for v, k in app.view do if v == vi {preview_open(k); return} // built-in viewer
	}
	if spawn({OPEN_TOOL, p}) == 0 do toastf(tr("「%s」を開けません"), e.name)
}

open_terminal :: proc() {
	terms := [?]string {
		cfg.terminal, os.get_env("TERMINAL", context.temp_allocator), "ame-terminal", "ghostty", "foot", "kgx", "gnome-terminal",
		"konsole", "alacritty", "kitty", "wezterm", "xfce4-terminal", "xterm", // the usual ones on Arch and FreeBSD
	}
	for t in terms {
		if t == "" do continue
		if spawn({t}, app.cwd) != 0 do return
	}
	toastf(tr("端末が見つかりません"))
}

name_problem :: proc(name: string, allow := "", dir := "") -> string {
	if name == "" do return " "
	if strings.contains_rune(name, '/') do return "名前に「/」は使えません"
	if name == "." || name == ".." do return "その名前は使えません"
	if name != allow {
		rel, _ := filepath.join({dir, name}, context.temp_allocator)
		if os.exists(full_path(rel)) do return "同じ名前のアイテムが既にあります"
	}
	if strings.has_prefix(name, ".") && !strings.has_prefix(allow, ".") do return "" // allowed, will be hidden
	return ""
}

dialog_ok :: proc() {
	switch app.dialog {
	case .New_File:       new_file_ok()
	case .Connect:        connect_ok()
	case .Uninstall:      uninstall_ok()
	case .Cleanup:        cleanup_ok()
	case .Overwrite:      chooser_overwrite_ok()
	case .Palette:        palette_key(K_RETURN)
	case .Conflict:       conflict_answer(.Rename if conflict_renaming() else .Replace)
	case .Select_Pattern: select_pattern_ok()
	case .Rename:
		vi := app.dialog_target
		old := app.entries[vi].name
		dir := filepath.dir(old) if strings.contains_rune(old, '/') else "" // search result in a subfolder
		name := strings.trim_space(edit_str(&app.dlg_edit))
		if name_problem(name, filepath.base(old), dir) != "" do return
		if dir != "" do name, _ = filepath.join({dir, name}, context.temp_allocator)
		if name != old {
			if st := gf.rename_path(full_path(old), full_path(name)); st != .Success {
				toastf(tr("名前を変更できません: %s"), status_text(st))
				return
			}
			push_undo(.Rename, {{full_path(old), full_path(name)}})
		}
		app.dialog = .None
		n := strings.clone(name, context.temp_allocator)
		reload()
		clear_sel()
		for k in 0 ..< len(app.view) do if app.entries[app.view[k]].name == n {
			app.entries[app.view[k]].sel = true
			app.focus, app.anchor = k, k
			ensure_visible(k)
		}
	case .Mkdir:
		name := strings.trim_space(edit_str(&app.dlg_edit))
		if name_problem(name) != "" do return
		if st := gf.create_directory(full_path(name)); st != .Success {
			toastf(tr("フォルダーを作成できません: %s"), status_text(st))
			return
		}
		push_undo(.Mkdir, {{"", full_path(name)}})
		app.dialog = .None
		n := strings.clone(name, context.temp_allocator)
		reload()
		clear_sel()
		for k in 0 ..< len(app.view) do if app.entries[app.view[k]].name == n {
			app.entries[app.view[k]].sel = true
			app.focus, app.anchor = k, k
			ensure_visible(k)
		}
	case .Compress:
		name := strings.trim_space(edit_str(&app.dlg_edit))
		if name_problem(name) != "" do return
		app.dialog = .None
		compress(name)
	case .Confirm_Delete:
		app.dialog = .None
		do_delete()
	case .Confirm_Empty_Trash:
		app.dialog = .None
		if gf.empty_trash() != .Success do toastf(tr("一部のアイテムを削除できませんでした"))
		if in_trash() do reload()
	case .Batch_Rename:
		batch_apply()
	case .Tag_Edit:
		tag_edit_ok()
	case .Tag_Pick:
		app.dialog = .None
	case .Props:
		props_close()
		app.dialog = .None
	case .None:
	}
	if app.dialog == .None && app.edit_focus == .Dialog do app.edit_focus = .None
}

begin_rename :: proc() {
	sel := selection()
	if len(sel) == 0 || in_trash() do return
	if len(sel) > 1 {
		app.dialog = .Batch_Rename
		edit_set(&app.dlg_edit, "*_##", true)
		app.edit_focus = .Dialog
		return
	}
	e := app.entries[sel[0]]
	app.dialog = .Rename
	app.dialog_target = sel[0]
	base := filepath.base(e.name)
	edit_set(&app.dlg_edit, base)
	// select the name without its extension, like GNOME
	ext := filepath.ext(base)
	if !e.is_dir && ext != "" && len(ext) < len(base) do app.dlg_edit.cur = len(base) - len(ext)
	app.dlg_edit.anchor = 0
	app.edit_focus = .Dialog
}

begin_mkdir :: proc() {
	if in_trash() || is_tag_view() do return
	app.dialog = .Mkdir
	edit_set(&app.dlg_edit, tr("名称未設定フォルダー"), true)
	app.edit_focus = .Dialog
}

run_pending :: proc() {
	for len(app.pending) > 0 {
		p := pop_front(&app.pending)
		// inside an archive only reading works; 取り出す gets things out
		if in_archive() && p.act in ARC_BLOCKED {
			toastf(tr("圧縮ファイルの中では使えません（「取り出す」で外に出せます）"))
			continue
		}
		switch p.act {
		case .None:
		case .Open:
			if p.i >= 0 && p.i < len(app.entries) do open_entry(p.i)
			else if chooser_active() && (chooser.mode != .Open || !selection_has_dir()) do chooser_accept() // Enter: choose (several files too)
			else do for vi in selection() {open_entry(vi); if app.entries[vi].is_dir do break}
		case .Back:
			if n := len(app.back); n > 0 {
				prev := app.back[n - 1]
				from := strings.clone(filepath.base(app.cwd), context.temp_allocator)
				if go_to(prev, .Back, from) {
					pop(&app.back)
					delete(prev)
				}
			}
		case .Forward:
			if n := len(app.fwd); n > 0 {
				next := app.fwd[n - 1]
				if go_to(next, .Forward) {
					pop(&app.fwd)
					delete(next)
				}
			}
		case .Up:
			if in_archive() && arc_up() do break
			if app.cwd != "/" && !in_trash() {
				from := strings.clone(filepath.base(app.cwd), context.temp_allocator)
				go_to(filepath.dir(app.cwd), .Push, from)
			}
		case .Home:      go_to(app.home)
		case .Navigate:  if p.s != app.cwd do go_to(p.s)
		case .Reveal:    go_to(filepath.dir(p.s), .Push, filepath.base(p.s)) // its folder, with it selected
		case .Path_Edit:
			edit_set(&app.path_edit, app.cwd, true)
			app.edit_focus = .Path
		case .Search:
			if app.searching && app.edit_focus == .Search {
				app.searching = false
				app.edit_focus = .None
			} else {
				if !app.searching do edit_set(&app.search, "")
				app.searching = true
				app.edit_focus = .Search
			}
			refilter()
		case .View_Grid: app.grid, app.tree = true, false; refilter(); save_view_prefs()
		case .View_List: app.grid, app.tree = false, false; refilter(); save_view_prefs()
		case .View_Tree: app.grid, app.tree = false, true; refilter(); save_view_prefs()
		case .Tree_Toggle: if p.i >= 0 && p.i < len(app.entries) do tree_toggle(p.i)
		case .Main_Menu: open_menu(p.i, true)
		case .Context:   open_menu(p.i, false)
		case .Copy:      if len(selection()) > 0 {clip_selection(false)} else {copy_path()} // nothing selected: the folder's path
		case .Cut:       clip_selection(true)
		case .Paste:     if !in_trash() && !is_tag_view() do do_paste()
		case .Rename:    begin_rename()
		case .Trash:     do_trash()
		case .Delete:    if len(selection()) > 0 do app.dialog = .Confirm_Delete
		case .Restore:   do_restore()
		case .Mkdir:     begin_mkdir()
		case .New_File:  begin_new_file()
		case .Select_Pattern: begin_select_pattern()
		case .Select_All: for vi in app.view do app.entries[vi].sel = true
		case .Terminal:  if !is_tag_view() do open_terminal()
		case .Hidden:
			app.show_hidden = !app.show_hidden
			refilter()
		case .Reload:    reload()
		case .Empty_Trash: app.dialog = .Confirm_Empty_Trash
		case .Sort:
			k := Sort_Key(p.i)
			if app.sort == k do app.sort_desc = !app.sort_desc
			else {app.sort = k; app.sort_desc = k != .Name}
			refilter()
			remember_sort()
		case .Sort_Menu:  open_sort_menu()
		case .Open_Menu:  open_open_menu()
		case .Open_With_Menu: open_with_menu()
		case .Open_With:  launch_app(p.i)
		case .Folder_Sizes: folder_sizes_start()
		case .Compare:      compare_selected()
		case .Lang_Filter_Menu: open_lang_filter_menu()
		case .Lang_Filter:  set_lang_filter(p.i)
		case .Palette:      open_palette()
		case .Term_Panel:   term_toggle()
		case .Bulk_Rename:  bulk_rename()
		case .Settings:     open_settings()
		case .Custom_Action: run_action(p.i)
		case .Arc_Extract:  arc_extract()
		case .Versions:     if sel := selection(); len(sel) == 1 do open_versions(full_path(app.entries[sel[0]].name))
		case .Restore_Version: if p.i >= 0 && p.i < len(versions) do restore_version(versions[p.i], versions_of)
		case .Type_Mode:
			cfg.type_jump = !cfg.type_jump
			toastf(tr("文字を打つと: %s（config.ame の input { type-to } で既定を変えられます）"), tr("名前へ移動") if cfg.type_jump else tr("検索"))
		case .Connect:      begin_connect()
		case .Group_Menu: open_group_menu()
		case .Sort_By:
			app.sort = Sort_Key(p.i)
			app.sort_desc = app.sort == .Modified || app.sort == .Created || app.sort == .Accessed || app.sort == .Size // newest / biggest first
			refilter()
			remember_sort()
			toastf(tr("%sで並べ替え（%s）"), tr(SORT_NAMES[app.sort]), tr("降順") if app.sort_desc else tr("昇順"))
		case .Sort_Dir:
			app.sort_desc = !app.sort_desc
			refilter()
			remember_sort()
		case .Dirs_First:
			app.dirs_first = !app.dirs_first
			refilter()
			remember_sort()
		case .Group_By:
			app.group = Group_By(p.i)
			refilter()
			remember_sort()
		case .Dialog_Ok: dialog_ok()
		case .Dialog_Cancel:
			if app.dialog == .Props do props_close()
			app.dialog = .None
			if app.edit_focus == .Dialog do app.edit_focus = .None
		case .Close:     app.running = false
		case .New_Tab:
			path := p.s
			if path == "" {
				sel := selection()
				path = app.cwd
				if len(sel) == 1 && app.entries[sel[0]].is_dir && p.i == -1 do path = full_path(app.entries[sel[0]].name)
			}
			new_tab(path)
		case .Close_Tab:  close_tab(p.i if p.i >= 0 else app.cur_tab)
		case .Switch_Tab: if p.i != app.cur_tab {save_tab(); activate_tab(p.i)}
		case .Convert:
			x, y := app.menu_pos.x, app.menu_pos.y
			if p.i != -1 do x, y = app.body.x + app.body.w / 2, app.body.y + app.body.h / 2
			donut_open(x, y, false)
		case .Split: toggle_split()
		case .Side_Menu: open_menu(-2, false)
		case .Bookmark:
			sel := selection()
			path := app.cwd
			if len(sel) == 1 && app.entries[sel[0]].is_dir do path = full_path(app.entries[sel[0]].name)
			add_bookmark(path)
		case .Remove_Bookmark: remove_bookmark(side_menu_path)
		case .Props:  props_open()
		case .Rule:   if !is_tag_view() do donut_open_rule(app.menu_pos.x, app.menu_pos.y)
		case .Unrule: remove_rule(app.cwd)
		case .Play_All: music_play_folder(0)
		case .Play_Entry: if p.i >= 0 && p.i < len(app.entries) do music_play_entry(p.i)
		case .Copy_Path:  copy_path()
		case .Play_Dir:
			sel := selection()
			if len(sel) == 1 && app.entries[sel[0]].is_dir do music_play_dir(full_path(app.entries[sel[0]].name))
		case .Tag_Pick: if len(selection()) > 0 do app.dialog = .Tag_Pick
		case .Tag_New:  tag_begin_edit(-1)
		case .Tag_Rename:
			id := menu_tag_id
			if id < 0 && is_tag_view() && !is_recent_view() {
				v, _ := strconv.parse_uint(app.cwd[4:])
				id = int(v)
			}
			if id >= 0 do tag_begin_edit(id)
		case .Tag_Delete: if menu_tag_id >= 0 do delete_tag(u8(menu_tag_id))
		case .Undo:  do_undo()
		case .Preview:
			sel := selection()
			k := app.focus
			if len(sel) > 0 && (k < 0 || !app.entries[app.view[k]].sel) {
				for vi2, j in app.view do if vi2 == sel[0] {k = j; break}
			}
			if k < 0 && len(app.view) > 0 do k = 0
			preview_open(k)
		case .Next_Tab:
			if len(app.tabs) > 1 {
				save_tab()
				activate_tab((app.cur_tab + p.i + len(app.tabs)) % len(app.tabs))
			}
		case .Extract:   for vi in selection() do extract(vi)
		case .Compress:
			sel := selection()
			if len(sel) == 0 || in_trash() || is_tag_view() do break
			name := "アーカイブ"
			if len(sel) == 1 do name, _, _ = archive_kind(app.entries[sel[0]].name)
			if len(sel) == 1 && name == "" do name = app.entries[sel[0]].name
			app.dialog = .Compress
			edit_set(&app.dlg_edit, fmt.tprintf("%s.zip", name))
			app.dlg_edit.anchor, app.dlg_edit.cur = 0, len(app.dlg_edit.buf) - 4
			app.edit_focus = .Dialog

		}
	}
}

open_menu :: proc(vi: int, main_menu: bool) {
	clear(&app.menu_items)
	add :: proc(label: string, act: Act, key := "", ok := true) {
		k := key
		if k != "" && !strings.contains(k, "ドラッグ") do k = command_keys_any(act) // as bound in config.ame
		append(&app.menu_items, Menu_Item{label = label, act = act, key = k, ok = ok})
	}
	sep :: proc() {append(&app.menu_items, Menu_Item{})}
	n := len(selection())
	if in_archive() && !main_menu && vi != -2 {
		if vi >= 0 && n == 1 do add("開く", .Open, "Enter")
		add("取り出す" if vi >= 0 else "すべて取り出す", .Arc_Extract)
		if vi >= 0 do add("プレビュー", .Preview, "Space")
		app.menu_open, app.menu_main = true, false
		app.prev_menu = false
		app.menu_pos = {app.mx, app.my}
		menu_tag_id = -1
		return
	}
	if main_menu {
		add("新しいフォルダー…", .Mkdir, "Shift+Ctrl+N", !in_trash())
		add("新しいファイル…", .New_File, "", !in_trash() && !is_tag_view())
		add("端末で開く", .Terminal, "", !in_trash())
		add("端末パネル", .Term_Panel, "F4")
		add("サーバーへ接続…", .Connect)
		add("コマンドパレット…", .Palette, "Ctrl+Shift+P")
		add("設定…", .Settings, "Ctrl+Comma")
		sep()
		add("アイコン表示", .View_Grid, "Ctrl+2")
		add("一覧表示", .View_List, "Ctrl+1")
		add("ツリー表示", .View_Tree, "Ctrl+3")
		add("2画面表示を閉じる" if app.split else "2画面表示", .Split, "F3")
		add("並べ替え…", .Sort_Menu)
		add("隠しファイルを隠す" if app.show_hidden else "隠しファイルを表示", .Hidden, "Ctrl+H")
		add("再読み込み", .Reload, "F5")
		sep()
		add("ゴミ箱を空にする", .Empty_Trash)
		add("閉じる", .Close, "Ctrl+Q")
	} else if vi >= 0 && in_trash() {
		add("元に戻す", .Restore)
		add("完全に削除…", .Delete, "Delete")
	} else if vi >= 0 {
		if n == 1 do add("開く…", .Open_Menu) // → 開く / 新しいタブで開く / アプリから開く…
		else do add("開く", .Open, "Enter")
		if n == 1 && app.entries[vi].is_dir do add("音楽を再生", .Play_Dir)
		if n == 1 {
			if _, _, ok := archive_kind(app.entries[vi].name); ok do add("ここに展開", .Extract)
		}
		if cat_of(app.entries[vi].name) != .None do add("変換…", .Convert, "Ctrl+ドラッグ")
		add("プレビュー", .Preview, "Space")
		if n == 2 {
			s := selection()
			if !app.entries[s[0]].is_dir && !app.entries[s[1]].is_dir do add("比較", .Compare)
		}
		add("圧縮…", .Compress)
		add_actions(false) // config.ame action "…" { }
		sep()
		add("切り取り", .Cut, "Ctrl+X")
		add("コピー", .Copy, "Ctrl+C")
		add("パスをコピー", .Copy_Path, "Shift+Ctrl+C")
		if app.entries[vi].is_dir do add("サイズを計算", .Folder_Sizes)
		add("名前を変更…" if n == 1 else "まとめて名前を変更…", .Rename, "F2")
		if n > 1 do add("エディターで名前を変更…", .Bulk_Rename, "Ctrl+Shift+R")
		if n == 1 && app.entries[vi].is_dir do add("ブックマークに追加", .Bookmark, "Ctrl+D")
		add("プロパティ", .Props, "Ctrl+I")
		if n == 1 && has_snapshots(full_path(app.entries[vi].name)) do add("以前の版…", .Versions)
		add("タグ…", .Tag_Pick)
		append(&app.menu_items, Menu_Item{label = "色", colors = true, ok = true})
		sep()
		add("ゴミ箱へ移動", .Trash, "Delete")
		add("完全に削除…", .Delete, "Shift+Delete")
	} else if is_tag_view() {
		add("すべて選択", .Select_All, "Ctrl+A")
		if !is_recent_view() do add("タグを編集…", .Tag_Rename)
	} else if in_trash() {
		add("すべて選択", .Select_All, "Ctrl+A")
		add("ゴミ箱を空にする", .Empty_Trash, "", len(app.view) > 0)
	} else {
		add("新しいフォルダー…", .Mkdir, "Shift+Ctrl+N")
		add("新しいファイル…", .New_File)
		add("貼り付け", .Paste, "Ctrl+V")
		add("すべて選択", .Select_All, "Ctrl+A")
		add("パターンで選択…", .Select_Pattern, "Ctrl+S")
		sep()
		add("端末で開く", .Terminal)
		add("パスをコピー", .Copy_Path, "Shift+Ctrl+C")
		add("フォルダーのサイズを計算", .Folder_Sizes)
		add("並べ替え…", .Sort_Menu)
		add("隠しファイルを隠す" if app.show_hidden else "隠しファイルを表示", .Hidden, "Ctrl+H")
		add("ブックマークに追加", .Bookmark, "Ctrl+D")
		if is_music_folder() do add("すべて再生", .Play_All)
		add_actions(true)
		sep()
		if r := rule_for(app.cwd); r != nil do add(fmt.tprintf(tr("自動変換を停止（→ %s）"), tr(r.target.label)), .Unrule)
		else do add("自動変換を設定…", .Rule)
	}
	if vi == -2 && menu_tag_id >= 0 {
		// sidebar tag: edit it; the arc picks its color
		clear(&app.menu_items)
		add("タグを編集…", .Tag_Rename)
		add("タグを削除", .Tag_Delete)
		append(&app.menu_items, Menu_Item{label = "色", colors = true, ok = true})
	} else if vi == -2 {
		// sidebar row
		clear(&app.menu_items)
		add("新しいタブで開く", .New_Tab)
		for b in bookmarks do if b.path == side_menu_path do add("ブックマークを削除", .Remove_Bookmark)
	} else {
		menu_tag_id = -1
	}
	app.menu_open, app.menu_main = true, main_menu
	app.prev_menu = false // restart the opening animation even if a menu was still fading out
	app.menu_pos = {app.mx, app.my}
}

ARC_BLOCKED :: bit_set[Act]{.Copy, .Cut, .Paste, .Rename, .Trash, .Delete, .Mkdir, .New_File, .Compress, .Convert, .Terminal, .Props, .Tag_Pick, .Bulk_Rename, .Rule, .Extract, .Bookmark, .Folder_Sizes, .Custom_Action}

// ---------------------------------------------------------------------------
// Text entry

edit_str :: proc(e: ^Edit) -> string {return string(e.buf[:])}

edit_set :: proc(e: ^Edit, s: string, select_all := false) {
	clear(&e.buf)
	append(&e.buf, s)
	e.cur = len(s)
	e.anchor = 0 if select_all else e.cur
}

edit_del_sel :: proc(e: ^Edit) -> bool {
	if e.cur == e.anchor do return false
	a, b := min(e.cur, e.anchor), max(e.cur, e.anchor)
	remove_range(&e.buf, a, b)
	e.cur, e.anchor = a, a
	return true
}

edit_insert :: proc(e: ^Edit, s: string) {
	edit_del_sel(e)
	inject_at(&e.buf, e.cur, s)
	e.cur += len(s)
	e.anchor = e.cur
}

prev_rune :: proc(b: []u8, i: int) -> int {
	i := i - 1
	for i > 0 && b[i] & 0xC0 == 0x80 do i -= 1
	return max(i, 0)
}
next_rune :: proc(b: []u8, i: int) -> int {
	i := i + 1
	for i < len(b) && b[i] & 0xC0 == 0x80 do i += 1
	return min(i, len(b))
}

edit_key :: proc(e: ^Edit, key: u32, ctrl, shift: bool) -> bool {
	switch key {
	case K_BACKSPACE:
		if !edit_del_sel(e) && e.cur > 0 {
			p := prev_rune(e.buf[:], e.cur)
			remove_range(&e.buf, p, e.cur)
			e.cur, e.anchor = p, p
		}
	case K_DELETE:
		if !edit_del_sel(e) && e.cur < len(e.buf) {
			remove_range(&e.buf, e.cur, next_rune(e.buf[:], e.cur))
		}
	case K_LEFT:
		if !shift && e.cur != e.anchor do e.cur = min(e.cur, e.anchor)
		else if e.cur > 0 do e.cur = prev_rune(e.buf[:], e.cur)
		if !shift do e.anchor = e.cur
	case K_RIGHT:
		if !shift && e.cur != e.anchor do e.cur = max(e.cur, e.anchor)
		else if e.cur < len(e.buf) do e.cur = next_rune(e.buf[:], e.cur)
		if !shift do e.anchor = e.cur
	case K_HOME:
		e.cur = 0
		if !shift do e.anchor = 0
	case K_END:
		e.cur = len(e.buf)
		if !shift do e.anchor = e.cur
	case K_A:
		if !ctrl do return false
		e.anchor, e.cur = 0, len(e.buf)
	case K_C, K_X:
		if !ctrl do return false
		if e.cur != e.anchor {
			s := string(e.buf[min(e.cur, e.anchor):max(e.cur, e.anchor)])
			plat_set_clipboard_text(s) // system clipboard: paste anywhere
			delete(app.text_clip)
			app.text_clip = strings.clone(s) // fallback without a data device
			if key == K_X do edit_del_sel(e)
		}
	case K_V:
		if !ctrl do return false
		t := plat_get_clipboard_text()
		if t == "" do t = app.text_clip
		if i := strings.index_any(t, "\r\n"); i >= 0 do t = t[:i] // entries are one line
		if t != "" do edit_insert(e, t)
	case:
		return false
	}
	return true
}

active_edit :: proc() -> ^Edit {
	switch app.edit_focus {
	case .Path:   return &app.path_edit
	case .Search: return &app.search
	case .Dialog:
		#partial switch app.dialog {
		case .Rename, .Mkdir, .Compress, .Batch_Rename, .Tag_Edit, .New_File, .Select_Pattern, .Connect, .Palette: return &app.dlg_edit
		case .Conflict: return &app.dlg_edit if conflict_renaming() else nil
		}
		return nil
	case .Chooser: return &chooser.name
	case .None:
	}
	return nil
}

draw_edit :: proc(e: ^Edit, r: Rect, focused: bool, icon: rune = 0) {
	if hovering(r) do app.text_cursor = true
	rrect(r, px(6), tint(18))
	if focused do rrect(r, px(6), with_alpha(ACCENT, 210), px(2))
	size := fs(14)
	x := r.x + px(10)
	if icon != 0 {
		glyph_center({r.x + px(4), r.y, px(28), r.h}, icon, fs(14), DIM)
		x = r.x + px(34)
	}
	inner := Rect{x, r.y, r.x + r.w - px(10) - x, r.h}
	s := edit_str(e)
	cur_x := f32(text_width_raw(s[:e.cur], size)) + f32(text_width_raw(e.pre, size))
	off := max(0, cur_x - inner.w + px(2))
	set_clip(inner)
	tx := inner.x - off
	bl := baseline(r, size)
	if e.cur != e.anchor {
		a, b := min(e.cur, e.anchor), max(e.cur, e.anchor)
		sx := tx + f32(text_width_raw(s[:a], size))
		fill({sx, r.y + px(7), f32(text_width_raw(s[a:b], size)), r.h - px(14)}, with_alpha(ACCENT, 110))
	}
	w := text_raw(tx, bl, s[:e.cur], size, FG)
	if e.pre != "" {
		pw := text_raw(tx + w, bl, e.pre, size, FG)
		fill({tx + w, bl + px(2), pw, px(1)}, FG)
		w += pw
	}
	text_raw(tx + w, bl, s[e.cur:], size, FG)
	if focused do fill({tx + cur_x, r.y + px(8), px(1.5), r.h - px(16)}, FG)
	reset_clip()
	if focused {
		app.ime_rect = {i32((tx + cur_x) / app.S), i32(r.y / app.S), 2, i32(r.h / app.S)}
	}
}

// ---------------------------------------------------------------------------
// Widgets

hovering :: proc(r: Rect) -> bool {
	if n := hot_rects.n; n < len(hot_rects.rects) {
		hot_rects.rects[n] = r
		hot_rects.n += 1
	} else do hot_rects.full = true
	return !app.blocked && contains(r, app.mx, app.my)
}

// What the last frame looked at under the pointer: if a move crosses none of these edges,
// the frame would come out the same, so it isn't drawn.
hot_rects: struct {
	rects: [1024]Rect,
	n:     int,
	full:  bool,
}

// Whether a pointer move from (ox, oy) to the current position can change the picture.
pointer_matters :: proc(ox, oy: f32) -> bool {
	// overlays, drags and the sunburst follow the exact position
	if hot_rects.full || app.held || app.blocked || app.menu_open || dn.open || pv.open || app.dnd_on || is_storage_view() do return true
	for r in hot_rects.rects[:hot_rects.n] do if contains(r, ox, oy) != contains(r, app.mx, app.my) do return true
	return false
}

clicked :: proc(r: Rect) -> bool {
	return hovering(r) && app.pressed && app.button == 1
}

hot :: proc(r: Rect) {
	if r.y < app.header_h do append(&app.hdr_hot, r)
}

icon_button :: proc(r: Rect, icon: rune, active := false, enabled := true) -> bool {
	hot(r)
	h := enabled && hovering(r)
	if active do rrect(r, px(6), ACTIVE)
	else if h do rrect(r, px(6), ACTIVE if app.held else HOVER)
	glyph_center(r, icon, fs(16), FG if enabled else with_alpha(FG, 70))
	return enabled && clicked(r)
}

text_button :: proc(r: Rect, label: string, style := 0) -> bool {
	// style: 0 normal, 1 suggested (accent), 2 destructive
	h := hovering(r)
	bg := tint(26 if h else 16)
	fg := FG
	if style == 1 {bg = with_alpha(ACCENT, 255 if h else 225); fg = ON_ACCENT}
	if style == 2 {bg = with_alpha(DANGER, 255 if h else 225); fg = ON_ACCENT}
	rrect(r, px(8), bg)
	size := fs(14)
	tw := f32(text_width(label, size, true))
	text(r.x + (r.w - tw) / 2, baseline(r, size), label, size, fg, true)
	return clicked(r)
}

ellipsize :: proc(s: string, size: i32, maxw: f32, bold := false, middle := false) -> string {
	s := tr(s)
	if f32(text_width(s, size, bold)) <= maxw do return s
	ell := f32(text_width("…", size, bold))
	if middle {
		half := (maxw - ell) / 2
		acc: f32
		head := 0
		for r, i in s {
			a := f32(get_glyph(r, size, bold).adv)
			if acc + a > half do break
			acc += a
			head = i + utf8.rune_size(r)
		}
		acc = 0
		tail := len(s)
		for tail > head {
			p := prev_rune(transmute([]u8)s, tail)
			r, _ := utf8.decode_rune_in_string(s[p:])
			a := f32(get_glyph(r, size, bold).adv)
			if acc + a > half do break
			acc += a
			tail = p
		}
		return strings.concatenate({s[:head], "…", s[tail:]}, context.temp_allocator)
	}
	acc: f32
	cut := 0
	for r, i in s {
		a := f32(get_glyph(r, size, bold).adv)
		if acc + a + ell > maxw do break
		acc += a
		cut = i + utf8.rune_size(r)
	}
	return strings.concatenate({s[:cut], "…"}, context.temp_allocator)
}

// Splits a name into at most two lines for the icon grid.
wrap2 :: proc(s: string, size: i32, maxw: f32) -> (string, string) {
	if f32(text_width(s, size)) <= maxw do return s, ""
	acc: f32
	cut, brk := len(s), -1
	for r, i in s {
		a := f32(get_glyph(r, size).adv)
		if acc + a > maxw {cut = i; break}
		acc += a
		if r == ' ' || r == '-' || r == '_' || r == '.' do brk = i + 1
	}
	if brk > cut / 2 do cut = brk
	if cut == 0 do cut = next_rune(transmute([]u8)s, 0)
	return s[:cut], ellipsize(s[cut:], size, maxw)
}

// ---------------------------------------------------------------------------
// Frame

GRID_CELL_W :: 112
GRID_CELL_H :: 124
LIST_ROW_H :: 40
LIST_HEAD_H :: 32

item_rect :: proc(k: int) -> Rect {
	// in body coordinates (before scroll)
	if k < len(app.lay) && len(app.lay) == len(app.view) do return app.lay[k]
	if app.grid {
		pad := px(12)
		cw := (app.body.w - 2 * pad) / f32(app.cols)
		return {pad + f32(k % app.cols) * cw, pad + f32(k / app.cols) * px(GRID_CELL_H), cw, px(GRID_CELL_H)}
	}
	if tree_mode() do return {0, px(TREE_HEAD) + px(4) + f32(k) * px(TREE_ROW), app.body.w, px(TREE_ROW)}
	return {0, px(LIST_HEAD_H) + f32(k) * px(LIST_ROW_H), app.body.w, px(LIST_ROW_H)}
}

content_height :: proc() -> f32 {
	n := len(app.view)
	if len(app.lay) == n && n > 0 do return app.lay_h
	if app.grid do return px(24) + f32((n + app.cols - 1) / max(app.cols, 1)) * px(GRID_CELL_H)
	if tree_mode() do return px(TREE_HEAD) + f32(n) * px(TREE_ROW) + px(48)
	return px(LIST_HEAD_H) + f32(n) * px(LIST_ROW_H) + px(48)
}

ensure_visible :: proc(k: int) {
	if k < 0 || app.body.h <= 0 do return
	r := item_rect(k)
	top := px(TREE_HEAD) if tree_mode() else (px(LIST_HEAD_H) if !app.grid else 0)
	if r.y - top < app.scroll_to do app.scroll_to = r.y - top
	if r.y + r.h > app.scroll_to + app.body.h do app.scroll_to = r.y + r.h - app.body.h
}

frame :: proc() {
	defer plat_cursor_text(app.text_cursor)
	app.text_cursor = false
	hot_rects.n, hot_rects.full = 0, false
	W, H := f32(cv.w), f32(cv.h)
	frame_no += 1
	t := now_s()
	app.dt = clamp(t - app.last_t, 0, 1.0 / 30)
	app.last_t, app.now = t, t
	app.animating = false
	if app.dialog != app.prev_dialog {
		if app.dialog != .None do app.dlg_t0 = t
		app.prev_dialog = app.dialog
	}
	if app.menu_open && !app.prev_menu do app.menu_t0 = t
	app.prev_menu = app.menu_open
	draw_alpha = 255

	reset_clip()
	clear_canvas(BG)
	clear(&app.hdr_hot)
	app.header_h = px(47)
	app.blocked = app.menu_open || app.dialog != .None || pv.open || dn.open || mu.full
	if app.released do app.band_on = false
	if app.idrag_on {
		if app.released || !app.held {
			app.idrag_on = false
		} else if math.hypot(app.mx - app.idrag_x, app.my - app.idrag_y) > px(8) {
			app.idrag_on = false
			drag_begin()
		}
	}
	drag_frame_begin()
	if app.cdrag_on {
		if app.released {
			if app.cdrag_toggle >= 0 && app.cdrag_toggle < len(app.entries) do app.entries[app.cdrag_toggle].sel = false
			app.cdrag_on = false
		} else if app.held && math.hypot(app.mx - app.cdrag_x, app.my - app.cdrag_y) > px(8) {
			app.cdrag_on = false
			donut_open(app.mx, app.my, true)
			app.blocked = true
		}
	}

	sidebar_w := px(220) if W > px(640) else 0
	if sidebar_w > 0 do draw_sidebar(sidebar_w, H)

	cx := sidebar_w + (1 if sidebar_w > 0 else 0)
	draw_header({cx, 0, W - cx, app.header_h})
	fill({cx, app.header_h - 1, W - cx, 1}, LINE)

	chh := chooser_height() // the open / save bar when picking a file for another app
	ph := player_height()
	th := min(term_height(), H - app.header_h - ph - chh - px(120)) // terminal panel (F4)
	area := Rect{cx, app.header_h, W - cx, H - app.header_h - ph - chh - th}
	// Now Playing fully open covers the panes: don't spend time drawing what can't be seen
	covered := mu.full && now_s() - mu.full_t0 > 0.45
	if covered {
	} else if app.split {
		// clicking into the inactive pane makes it the active one
		if app.pressed && !app.blocked && contains(pane_rect(area, app.other.is_right), app.mx, app.my) do swap_panes()
		draw_pane(pane_rect(area, app.is_right), true)
		swap_panes()
		saved := app.blocked
		app.blocked = true
		draw_pane(pane_rect(area, app.is_right), false)
		app.blocked = saved
		swap_panes()
		fill({area.x + area.w / 2, area.y, 1, area.h}, LINE)
	} else {
		draw_pane(area, true)
	}
	if tp.open {
		pr := Rect{cx, H - ph - chh - th, W - cx, th}
		if app.pressed && !contains(pr, app.mx, app.my) do tp.focused = false // clicked back into the files
		draw_term_panel(pr)
	}
	if !covered do draw_player({cx, H - ph - chh, W - cx, ph})
	draw_chooser_bar({cx, H - chh, W - cx, chh})

	app.blocked = app.menu_open || app.dialog != .None || pv.open || dn.open
	draw_now_playing({cx, app.header_h, W - cx, H - app.header_h})
	app.blocked = false
	if app.menu_open do draw_menu()
	#partial switch app.dialog {
	case .None:
	case .Props:        draw_props(W, H)
	case .Batch_Rename: draw_batch(W, H)
	case .Tag_Edit:     draw_tag_edit(W, H)
	case .Tag_Pick:     draw_tag_pick(W, H)
	case .Palette:      draw_palette(W, H)
	case .Conflict:     draw_conflict(W, H)
	case:               draw_dialog(W, H)
	}
	draw_preview(W, H)
	draw_donut()
	app.ops_h = draw_ops(W, H)
	draw_toast(W, H)
	draw_drag_overlay(W, H)
}


draw_header :: proc(r: Rect) {
	bs := px(34)
	y := r.y + px(6.5)
	x := r.x + px(6)
	if icon_button({x, y, bs, bs}, I_BACK, false, len(app.back) > 0) do push(.Back)
	x += bs + px(2)
	if icon_button({x, y, bs, bs}, I_FWD, false, len(app.fwd) > 0) do push(.Forward)
	x += bs + px(8)

	right := r.x + r.w - px(6)
	// close button: round, like libadwaita window controls
	cr := Rect{right - bs, y, bs, bs}
	hot(cr)
	circ := Rect{cr.x + px(5), cr.y + px(5), px(24), px(24)}
	rrect(circ, px(12), tint(40 if hovering(cr) else 22))
	glyph_center(circ, I_CLOSE, fs(12), FG)
	if clicked(cr) do push(.Close)
	right -= bs + px(8)
	right -= bs
	next_icon, next_act := rune(I_LIST), Act.View_List
	if !app.grid && !app.tree do next_icon, next_act = I_SITEMAP, .View_Tree
	if app.tree do next_icon, next_act = I_GRID, .View_Grid
	if icon_button({right, y, bs, bs}, next_icon) do push(next_act)
	right -= bs + px(2)
	if icon_button({right, y, bs, bs}, I_SORT_MENU, app.group != .None) {
		app.mx, app.my = right + bs / 2, y + bs + px(150)
		app.menu_pos = {app.mx, app.my}
		push(.Sort_Menu)
	}
	right -= bs + px(2)
	if icon_button({right, y, bs, bs}, I_SEARCH, app.searching) do push(.Search)
	if visible_jobs() || app.walking {
		right -= bs + px(2)
		cx, cy := right + bs / 2, y + bs / 2
		head := int(app.now * 12) % 8
		redraw_in(84, {right, y, bs, bs}) // the next dot lights up in 1/12 s
		for i in 0 ..< 8 {
			a := f32(i) / 8 * 2 * math.PI
			fade := u8(60 + 195 * ((8 + i - head) % 8) / 7)
			d := px(3)
			rrect({cx + math.cos(a) * px(9) - d / 2, cy + math.sin(a) * px(9) - d / 2, d, d}, d / 2, with_alpha(ACCENT, fade))
		}
	}
	right -= px(8)

	bar := Rect{x, y, max(right - x, px(60)), bs}
	hot(bar)
	switch {
	case app.edit_focus == .Path:
		draw_edit(&app.path_edit, bar, true)
	case app.searching:
		// "中身" toggle at the end of the bar: also search inside files
		tw := f32(text_width("中身", fs(12), true))
		tog := Rect{bar.x + bar.w - tw - px(22), bar.y + px(5), tw + px(16), bar.h - px(10)}
		draw_edit(&app.search, {bar.x, bar.y, bar.w - tog.w - px(8), bar.h}, app.edit_focus == .Search, I_SEARCH)
		rrect(tog, tog.h / 2, ACCENT if content_search_on else tint(22))
		text(tog.x + px(8), baseline(tog, fs(12)), "中身", fs(12), ON_ACCENT if content_search_on else DIM, true)
		if content_running() do progress_ring(shrink(tog, tog.h / 2 - px(3)), 2, false)
		if clicked(tog) {
			content_search_on = !content_search_on
			app.walk_q = "\x00" // search again
			refilter()
		} else if clicked(bar) do app.edit_focus = .Search
	case:
		draw_pathbar(bar)
	}
}

draw_pathbar :: proc(bar: Rect) {
	rrect(bar, px(6), tint(14))
	Seg :: struct {
		label: string,
		path:  string,
		icon:  rune,
	}
	segs := make([dynamic]Seg, context.temp_allocator)
	if is_tag_view() {
		append(&segs, Seg{location_name(), app.cwd, I_RECENT if is_recent_view() else (I_STORAGE if is_storage_view() else I_TAG)})
	} else if in_trash() {
		append(&segs, Seg{"ゴミ箱", app.trash_files, I_TRASH})
	} else {
		cwd := app.cwd
		archive := ""
		if in_archive() {
			archive, _, _ = arc_split(cwd)
			cwd = cwd[len(ARC_PREFIX):]
		}
		rest := cwd
		base := root_of(cwd)
		if cwd == app.home || strings.has_prefix(cwd, strings.concatenate({app.home, filepath.SEPARATOR_STRING}, context.temp_allocator)) {
			append(&segs, Seg{"ホーム", app.home, I_HOME})
			rest = cwd[len(app.home):]
			base = app.home
		} else {
			append(&segs, Seg{base if ODIN_OS == .Windows else "", base, I_DRIVE}) // C:\ by its name
			rest = cwd[len(base):]
		}
		acc := base
		for part in strings.split(strings.trim(rest, filepath.SEPARATOR_STRING), filepath.SEPARATOR_STRING, context.temp_allocator) {
			if part == "" do continue
			acc, _ = filepath.join({acc, part}, context.temp_allocator)
			icon: rune = 0xf1c6 if acc == archive else 0 // file-archive
			append(&segs, Seg{part, arc_segment_path(acc, archive) if archive != "" else acc, icon})
		}
	}
	size := fs(14)
	seg_w :: proc(s: Seg, size: i32, last: bool) -> f32 {
		w := f32(text_width(s.label, size, last)) + px(20)
		if s.icon != 0 do w += px(20) if s.label != "" else px(8)
		return w
	}
	sep_w := px(14)
	total: f32
	for s, i in segs do total += seg_w(s, size, i == len(segs) - 1) + sep_w
	first := 0
	avail := bar.w - px(8)
	for total > avail && first < len(segs) - 1 {
		total -= seg_w(segs[first], size, false) + sep_w
		first += 1
	}
	x := bar.x + px(4)
	on_seg := false
	for i in first ..< len(segs) {
		s := segs[i]
		last := i == len(segs) - 1
		w := min(seg_w(s, size, last), bar.x + bar.w - px(4) - x)
		r := Rect{x, bar.y + px(3), w, bar.h - px(6)}
		if hovering(r) {
			on_seg = true
			if !last do rrect(r, px(5), HOVER)
		}
		tx := r.x + px(10)
		if s.icon != 0 {
			glyph_center({tx - px(2), r.y, px(18), r.h}, s.icon, fs(13), FG)
			tx += px(20) if s.label != "" else px(8)
		}
		set_clip(r)
		text(tx, baseline(r, size), s.label, size, FG if last else DIM, last)
		reset_clip()
		if clicked(r) && !last do push(.Navigate, 0, s.path)
		x += w
		if !last {
			text(x + px(3), baseline(r, size), "/", size, with_alpha(FG, 90))
			x += sep_w
		}
	}
	if clicked(bar) && !on_seg do push(.Path_Edit)
}

draw_body :: proc() {
	if is_storage_view() {
		draw_storage(app.body)
		return
	}
	b := app.body
	n := len(app.view)
	app.cols = max(1, int((b.w - px(24)) / px(GRID_CELL_W)))
	layout_items() // rects for every item (and group headers) at this width
	max_scroll := max(0, content_height() - b.h)
	drag_autoscroll(b, max_scroll)
	if app.wheel != 0 && hovering(b) do app.scroll_to -= app.wheel * px(72)
	app.scroll_to = clamp(app.scroll_to, 0, max_scroll)
	if d := app.scroll_to - app.scroll; abs(d) < 0.5 {
		app.scroll = app.scroll_to
	} else {
		app.scroll += d * (1 - math.exp(-app.dt * 16 * anim_k())) // frame-rate independent easing
		app.animating = true
	}
	app.scroll = clamp(app.scroll, 0, max_scroll)

	if n == 0 {
		msg := "結果が見つかりません" if app.searching else ("ゴミ箱は空です" if in_trash() else "フォルダーは空です")
		icon: rune = I_SEARCH if app.searching else (I_TRASH if in_trash() else I_FOLDER_OPEN)
		cy := b.y + b.h / 2
		glyph_center({b.x, cy - px(90), b.w, px(80)}, icon, fs(64), with_alpha(FG, 90))
		size := fs(20)
		tw := f32(text_width(msg, size, true))
		text(b.x + (b.w - tw) / 2, cy + px(20), msg, size, DIM, true)
		if hovering(b) && app.pressed && app.button == 3 do push(.Context, -1)
		body_drop(b)
		return
	}

	set_clip(b)
	hit_item := false
	bx, by := b.x, b.y - app.scroll

	// rubber band selection
	band: Rect
	if app.band_on {
		x0, y0 := app.band_x, app.band_y
		x1, y1 := app.mx - b.x, app.my - b.y + app.scroll
		band = {min(x0, x1), min(y0, y1), abs(x1 - x0), abs(y1 - y0)}
		ctrl := .Ctrl in app.mod
		for vi, k in app.view {
			r := item_rect(k)
			if app.grid do r = shrink(r, px(3))
			inter := r.x < band.x + band.w && band.x < r.x + r.w && r.y < band.y + band.h && band.y < r.y + r.h
			if inter do app.entries[vi].sel = true
			else if !ctrl do app.entries[vi].sel = false
		}
	}

	tree := tree_mode()
	head_h := px(LIST_HEAD_H)
	if tree do head_h = px(TREE_HEAD)
	if tree do draw_tree_header(b)
	else if !app.grid do draw_list_header(b)
	// visible range from the layout table (rects grow with k)
	first, last := 0, n
	for first < n && app.lay[first].y + app.lay[first].h < app.scroll do first += 1
	last = first
	for last < n && app.lay[last].y < app.scroll + b.h do last += 1
	if !app.grid do set_clip({b.x, b.y + head_h, b.w, b.h - head_h})
	draw_group_headers(b)
	for k in first ..< last {
		vi := app.view[k]
		e := &app.entries[vi]
		ir := item_rect(k)
		r := Rect{bx + ir.x, by + ir.y, ir.w, ir.h}
		ip := progress(app.nav_t0 + f32(min(k - first, 30)) * 0.016, 0.3)
		if tree {
			// children of a just-expanded folder slide in one after another
			if slash := strings.last_index_byte(e.name, '/'); slash > 0 {
				parent := e.name[:slash]
				if t0, ok := app.expanded[parent]; ok {
					pk := k - 1 // the parent row sits above its children
					for pk > 0 && app.entries[app.view[pk]].name != parent do pk -= 1
					ip = min(ip, progress(t0 + f32(min(k - pk, 20)) * 0.018, 0.22))
				}
			}
		}
		if ip < 1 {
			draw_alpha = u32(ip * 255)
			r.x += (1 - ip) * px(22) * app.nav_dir
			r.y += (1 - ip) * px(10)
		}
		defer draw_alpha = 255
		hit := shrink(r, px(3)) if app.grid else Rect{r.x + px(6), r.y + px(1), r.w - px(12), r.h - px(2)}
		hov := hovering(hit) && !app.band_on
		drop_t, spring: f32 = 0, -1
		if e.is_dir do _, drop_t, spring = drop_hover(hit, .Dir, full_path(e.name), filepath.base(e.name), px(10 if app.grid else 8))
		pop := 1 + 0.12 * drop_t + (bounce_of(full_path(e.name)) if dd.bounce != "" else 0)
		if e.sel && dragging_own() && app.cwd == dd.src_dir do draw_alpha = min(draw_alpha, 110) // lifted out
		if e.sel do rrect(hit, px(10 if app.grid else (6 if tree else 8)), with_alpha(OBSIDIAN, 70) if tree else SEL)
		else if hov do rrect(hit, px(10 if app.grid else (6 if tree else 8)), HOVER)
		col := with_alpha(FG, 150) if e.hidden else FG
		if tree {
			draw_tree_row(e, r, hit, hov)
		} else if app.grid {
			is := px(64) * pop
			ix, iy := r.x + (r.w - is) / 2, r.y + px(8) - (is - px(64)) / 2
			th: ^Thumb
			if !e.is_dir && (e.kind == .Image || e.kind == .Video || e.kind == .Audio || e.kind == .Pdf) && !in_archive() do th = thumb_get(full_path(e.name), e.mtime, e.kind)
			if e.is_dir {
				pi := place_icon_for(full_path(e.name))
				folder_icon(ix, iy, is, pi, tint_of(e.name))
				if pi == 0 do project_badge(ix, iy, is, full_path(e.name))
			} else if th != nil do draw_thumb(ix, iy, is, th, e.kind)
			else do file_icon(ix, iy, is, e.kind, e.name)
			if spring > 0 do progress_ring({ix, iy, is, is}, spring, false)
			if !e.is_dir do file_tag_dots(ix + px(6), iy + px(10), px(6), e.name) // folders show it as their own color
			git_dot(ix + is - px(4), iy + is - px(6), px(6), e.name)
			if len(jobs) > 0 {if f := converting(e.name); f >= 0 do progress_ring({ix, iy, is, is}, f)}
			if is_now_playing(e.name) do eq_badge(ix + is - px(14), iy + is - px(18), px(16))
			if e.is_link do glyph_center({ix + is - px(20), iy + is - px(20), px(20), px(20)}, I_LINK, fs(12), FG)
			size := fs(14)
			l1, l2 := wrap2(filepath.base(e.name), size, hit.w - px(8))
			ty := iy + is + px(20)
			text(r.x + (r.w - f32(text_width(l1, size))) / 2, ty, l1, size, col)
			if l2 != "" do text(r.x + (r.w - f32(text_width(l2, size))) / 2, ty + px(18), l2, size, col)
		} else {
			is := px(28) * pop
			ix, iy := r.x + px(16) - (is - px(28)) / 2, r.y + (r.h - is) / 2
			th: ^Thumb
			if !e.is_dir && (e.kind == .Image || e.kind == .Video || e.kind == .Audio || e.kind == .Pdf) && !in_archive() do th = thumb_get(full_path(e.name), e.mtime, e.kind)
			if e.is_dir {
				folder_icon(ix, iy, is, 0, tint_of(e.name))
			} else if th != nil do draw_thumb(ix, iy, is, th, e.kind)
			else do file_icon(ix, iy, is, e.kind, e.name)
			if spring > 0 do progress_ring({ix, iy, is, is}, spring, false)
			if !e.is_dir do file_tag_dots(ix + px(2), iy + px(4), px(5), e.name)
			git_dot(ix + is, iy + is - px(2), px(5), e.name)
			if is_now_playing(e.name) do eq_badge(ix + is - px(8), iy + is - px(12), px(12))
			if len(jobs) > 0 {if f := converting(e.name); f >= 0 do progress_ring({ix, iy, is, is}, f)}
			size := fs(14)
			bl := baseline(r, size)
			date_w, size_w := px(150), px(100)
			name_w := r.w - px(60) - date_w - size_w - px(16)
			nw := text(r.x + px(56), bl, ellipsize(filepath.base(e.name), size, name_w, false, true), size, col)
			if e.is_dir && nw < name_w - px(90) do project_chip(r.x + px(66) + nw, r.y + r.h / 2, full_path(e.name))
			else if strings.contains_rune(e.name, '/') && nw < name_w - px(40) { // search hit in a subfolder
				text(r.x + px(66) + nw, bl, ellipsize(filepath.dir(e.name), fs(12), name_w - nw - px(12), false, true), fs(12), with_alpha(FG, 110))
			}
			sz := format_size(e.size)
			if e.is_dir {
				if n, ok := folder_size_of(full_path(e.name)); ok do sz = format_size(n)
				else {
					c := dir_count(full_path(e.name))
					sz = "—" if c < 0 else fmt.tprintf(tr("%d 個"), c)
				}
			}
			sx := r.x + r.w - date_w - px(16) - f32(text_width(sz, size))
			text(sx, bl, sz, size, DIM)
			text(r.x + r.w - date_w, bl, format_time(e.mtime), size, DIM)
		}
		if hov && app.pressed {
			hit_item = true
			ctrl := .Ctrl in app.mod
			shift := .Shift in app.mod
			if app.button == 1 {
				if ctrl {
					// deselect on release only: a Ctrl+drag of a selection must keep it selected
					app.cdrag_toggle = vi if e.sel else -1
					e.sel = true
					app.cdrag_on, app.cdrag_x, app.cdrag_y = true, app.mx, app.my
					app.anchor = k
				} else if shift && app.anchor >= 0 {
					clear_sel()
					for j in min(app.anchor, k) ..= max(app.anchor, k) do app.entries[app.view[j]].sel = true
				} else {
					if !e.sel {clear_sel(); e.sel = true}
					app.anchor = k
					app.idrag_on, app.idrag_x, app.idrag_y = true, app.mx, app.my
				}
				app.focus = k
				if is_audio(e^) && !ctrl && !shift && app.clicks == 1 {
					push(.Play_Entry, vi) // one click plays
				}
				if tree && e.is_dir && !ctrl && !shift {
					if app.clicks == 1 do push(.Tree_Toggle, vi) // like Obsidian: a click folds/unfolds
				} else if app.clicks >= 2 && !ctrl && !shift {
					clear_sel()
					e.sel = true
					push(.Open, vi)
				}
			} else if app.button == 3 {
				if !e.sel {clear_sel(); e.sel = true; app.anchor = k}
				app.focus = k
				push(.Context, vi)
			} else if app.button == 2 && e.is_dir {
				push(.New_Tab, 0, full_path(e.name))
			}
		}
	}
	set_clip(b)
	body_drop(b)
	if app.lang_filter != "" { // "Odin のみ ×": what is hidden, and how to show it again
		label := fmt.tprintf(tr("%s のみ"), app.lang_filter)
		tw := f32(text_width(label, fs(12), true))
		pill := Rect{b.x + px(12), b.y + b.h - px(42), tw + px(52), px(30)}
		rrect({pill.x, pill.y + px(2), pill.w, pill.h}, pill.h / 2, hex(0x000000, 60))
		rrect(pill, pill.h / 2, POP_BG)
		rrect(pill, pill.h / 2, with_alpha(ACCENT, 160), px(1))
		glyph_center({pill.x + px(4), pill.y, px(22), pill.h}, 0xf0b0, fs(11), ACCENT) // filter
		text(pill.x + px(26), baseline(pill, fs(12)), label, fs(12), FG, true)
		glyph_center({pill.x + pill.w - px(24), pill.y, px(20), pill.h}, I_CLOSE, fs(10), DIM)
		if clicked(pill) {
			app.lang_filter = ""
			refilter()
		}
		if hovering(pill) && app.pressed do hit_item = true // not a background click
	}

	if app.band_on && band.w > 0 && band.h > 0 {
		br := Rect{bx + band.x, by + band.y, band.w, band.h}
		fill(br, with_alpha(ACCENT, 40))
		rrect(br, 0, with_alpha(ACCENT, 160), px(1))
	}

	if hovering(b) && app.pressed && !hit_item {
		ctrl := .Ctrl in app.mod
		if app.button == 1 {
			if !ctrl do clear_sel()
			app.band_on = true
			app.band_x, app.band_y = app.mx - b.x, app.my - b.y + app.scroll
			if app.edit_focus == .Path do app.edit_focus = .None
		} else if app.button == 3 {
			clear_sel()
			push(.Context, -1)
		}
	}

	// overlay scrollbar
	ch := content_height()
	if ch > b.h {
		th := max(px(40), b.h * b.h / ch)
		ty := b.y + (b.h - th) * (app.scroll / (ch - b.h))
		rrect({b.x + b.w - px(8), ty + px(2), px(4), th - px(4)}, px(2), tint(60))
	}
	reset_clip()
	draw_floating_bar(b)
	draw_jump_hint(b)
}

draw_list_header :: proc(b: Rect) {
	h := Rect{b.x, b.y, b.w, px(LIST_HEAD_H)}
	fill({h.x, h.y + h.h - 1, h.w, 1}, LINE)
	size := fs(13)
	bl := baseline(h, size)
	date_w, size_w := px(150), px(100)
	cols := [3]struct {
		label: string,
		r:     Rect,
		key:   Sort_Key,
	} {
		{"名前", {h.x + px(6), h.y, h.w - date_w - size_w - px(28), h.h}, .Name},
		{"サイズ", {h.x + h.w - date_w - size_w - px(16), h.y, size_w, h.h}, .Size},
		{"更新日時", {h.x + h.w - date_w - px(8), h.y, date_w, h.h}, .Modified},
	}
	for c in cols {
		if hovering(c.r) do rrect(shrink(c.r, px(2)), px(5), HOVER)
		active := app.sort == c.key
		tx := c.r.x + px(50) if c.key == .Name else c.r.x + px(8)
		w := text(tx, bl, c.label, size, FG if active else DIM, active)
		if active do glyph_center({tx + w + px(2), h.y, px(16), h.h}, I_SORT_DOWN if app.sort_desc else I_SORT_UP, fs(11), FG)
		if clicked(c.r) do push(.Sort, int(c.key))
	}
}

draw_floating_bar :: proc(b: Rect) {
	sel := selection()
	if len(sel) == 0 do return
	msg: string
	if len(sel) == 1 {
		e := app.entries[sel[0]]
		msg = fmt.tprintf(tr("「%s」を選択しました"), ellipsize(e.name, fs(13), px(260)))
		if !e.is_dir do msg = fmt.tprintf("%s (%s)", msg, format_size(e.size))
	} else {
		total: i64
		files := 0
		for vi in sel do if !app.entries[vi].is_dir {total += app.entries[vi].size; files += 1}
		msg = fmt.tprintf(tr("%d 個のアイテムを選択しました"), len(sel))
		if files > 0 do msg = fmt.tprintf("%s (%s)", msg, format_size(total))
	}
	size := fs(13)
	w := f32(text_width(msg, size)) + px(24)
	r := Rect{b.x + b.w - w - px(12), b.y + b.h - px(42), w, px(30)}
	rrect(r, px(8), POP_BG)
	rrect(r, px(8), LINE, px(1))
	text(r.x + px(12), baseline(r, size), msg, size, FG)
}

draw_dialog :: proc(W, H: f32) {
	p := progress(app.dlg_t0, 0.22)
	fill({0, 0, W, H}, hex(0x000000, u8(90 * p)))
	draw_alpha = u32(p * 255)
	defer draw_alpha = 255
	w := min(px(400), W - px(32))
	is_input := app.dialog == .Rename || app.dialog == .Mkdir || app.dialog == .Compress || app.dialog == .New_File || app.dialog == .Select_Pattern || app.dialog == .Connect
	h := px(196) if is_input else px(170)
	r := Rect{(W - w) / 2, (H - h) / 2 + (1 - p) * px(24), w, h}
	rrect(r, px(14), POP_BG)
	rrect(r, px(14), LINE, px(1))

	title, body, ok := "", "", ""
	style := 1
	problem := ""
	n := len(selection())
	switch app.dialog {
	case .Rename:
		e := app.entries[app.dialog_target]
		title = "フォルダー名の変更" if e.is_dir else "ファイル名の変更"
		ok = "名前を変更"
		problem = name_problem(strings.trim_space(edit_str(&app.dlg_edit)), filepath.base(e.name), filepath.dir(e.name) if strings.contains_rune(e.name, '/') else "")
	case .Compress:
		title, ok = "圧縮（.zip / .tar.gz / .tar.xz / .7z）", "作成"
		problem = name_problem(strings.trim_space(edit_str(&app.dlg_edit)))
	case .Mkdir:
		title, ok = "新しいフォルダー", "作成"
		problem = name_problem(strings.trim_space(edit_str(&app.dlg_edit)))
	case .Connect:
		title, ok = "サーバーへ接続（SFTP・SMB）", "接続"
		if !server_ok(strings.trim_space(edit_str(&app.dlg_edit))) do problem = "ユーザー@ホスト:/パス か smb://ホスト/共有 の形で入力してください"
	case .New_File:
		title, ok = "新しいファイル", "作成"
		problem = name_problem(strings.trim_space(edit_str(&app.dlg_edit)))
	case .Select_Pattern:
		title, ok = "パターンで選択（例: *.jpg *.png）", "選択"
		pat := strings.trim_space(edit_str(&app.dlg_edit))
		hits := 0
		for vi in app.view do if pattern_matches(pat, app.entries[vi].name) do hits += 1
		if pat != "" && hits == 0 do problem = "一致するものがありません"
	case .Confirm_Delete:
		if n == 1 do title = fmt.tprintf(tr("「%s」を完全に削除しますか？"), ellipsize(app.entries[selection()[0]].name, fs(14), px(200)))
		else do title = fmt.tprintf(tr("%d 個のアイテムを完全に削除しますか？"), n)
		body, ok, style = "完全に削除したアイテムは元に戻せません。", "削除", 2
	case .Confirm_Empty_Trash:
		title = "ゴミ箱を空にしますか？"
		body, ok, style = "ゴミ箱内のすべてのアイテムが完全に削除されます。", "ゴミ箱を空にする", 2
	case .Uninstall:
		title, body = uninstall_text()
		ok, style = "アンインストール", 2
	case .Cleanup:
		title, body = cleanup_text()
		ok, style = "削除", 2
	case .Overwrite:
		title = fmt.tprintf(tr("「%s」は既にあります。上書きしますか？"), filepath.base(chooser.overwrite))
		body, ok, style = "今の内容は置き換えられます。", "上書き", 2
	case .None, .Props, .Batch_Rename, .Tag_Edit, .Tag_Pick, .Palette, .Conflict: // drawn elsewhere
	}
	tsize := fs(16)
	tw := f32(text_width(title, tsize, true))
	text(r.x + (r.w - min(tw, r.w)) / 2, r.y + px(40), ellipsize(title, tsize, r.w - px(32), true), tsize, FG, true)
	if is_input {
		er := Rect{r.x + px(24), r.y + px(64), r.w - px(48), px(36)}
		draw_edit(&app.dlg_edit, er, true)
		if problem != "" && problem != " " do text(er.x + px(2), er.y + er.h + px(22), problem, fs(13), DANGER)
	} else {
		bsize := fs(14)
		bw := f32(text_width(body, bsize))
		text(r.x + (r.w - min(bw, r.w)) / 2, r.y + px(76), ellipsize(body, bsize, r.w - px(32)), bsize, DIM)
	}
	bw := (r.w - px(24 * 2 + 12)) / 2
	by := r.y + r.h - px(24 + 36)
	if text_button({r.x + px(24), by, bw, px(36)}, "キャンセル") do push(.Dialog_Cancel)
	if text_button({r.x + px(36) + bw, by, bw, px(36)}, ok, style if problem == "" else 0) && problem == "" do push(.Dialog_Ok)
}

draw_toast :: proc(W, H: f32) {
	if app.toast == "" || ticks_ms() > app.toast_until do return
	size := fs(14)
	msg := ellipsize(app.toast, size, W - px(80))
	w := f32(text_width(msg, size)) + px(36)
	p := progress(app.toast_t0, 0.3)
	left := f32(app.toast_until - ticks_ms()) / 300 // fade out over the last 300 ms
	if left < 1 do app.animating = true
	draw_alpha = u32(p * clamp(left, 0, 1) * 255)
	defer draw_alpha = 255
	ub := f32(text_width("元に戻す", size, true)) + px(28)
	if app.toast_undo do w += ub
	r := Rect{(W - w) / 2, H - px(96) - app.ops_h + (1 - p) * px(48), w, px(40)}
	rrect(r, px(20), hex(0x1e2230, 245))
	text(r.x + px(18), baseline(r, size), msg, size, FG)
	if app.toast_undo {
		br := Rect{r.x + r.w - ub - px(4), r.y + px(4), ub, r.h - px(8)}
		rrect(br, px(16), with_alpha(ACCENT, 255 if hovering(br) else 220))
		text(br.x + px(14), baseline(br, size), "元に戻す", size, ON_ACCENT, true)
		if clicked(br) {
			app.toast_until = ticks_ms() + 300
			push(.Undo)
		}
	}
}

// ---------------------------------------------------------------------------
// Input

// Window move/resize from the client-drawn header and edges (no server decorations).
window_grab :: proc(x, y: f32) -> bool {
	if app.menu_open || app.dialog != .None || pv.open || dn.open do return false
	W, H, e := f32(cv.w), f32(cv.h), px(5)
	left, right, top, bottom := x < e, x > W - e, y < e, y > H - e
	edge: Maybe(Edge)
	switch {
	case top && left:     edge = .Top_Left
	case top && right:    edge = .Top_Right
	case bottom && left:  edge = .Bottom_Left
	case bottom && right: edge = .Bottom_Right
	case left:            edge = .Left
	case right:           edge = .Right
	case top:             edge = .Top
	case bottom:          edge = .Bottom
	}
	if e, ok := edge.?; ok {
		plat_resize(e)
		return true
	}
	if y < app.header_h {
		for r in app.hdr_hot do if contains(r, x, y) do return false
		plat_move()
		return true
	}
	return false
}

move_focus :: proc(delta: int, shift: bool) {
	n := len(app.view)
	if n == 0 do return
	k := app.focus
	if k < 0 do k = 0 if delta > 0 else n - 1
	else do k = clamp(k + delta, 0, n - 1)
	app.focus = k
	clear_sel()
	if shift && app.anchor >= 0 {
		for j in min(app.anchor, k) ..= max(app.anchor, k) do app.entries[app.view[j]].sel = true
	} else {
		app.entries[app.view[k]].sel = true
		app.anchor = k
	}
	ensure_visible(k)
}

on_key :: proc(ev: Ev) {
	key := ev.key
	ctrl, shift, alt := .Ctrl in ev.mods, .Shift in ev.mods, .Alt in ev.mods

	if term_focused() && app.dialog == .None && !app.menu_open && !pv.open && !dn.open && term_key(ev) do return
	if app.dialog == .None && app.edit_focus == .None && music_key(key) do return
	if dn.open {
		if !dn.closing do donut_key(key)
		return
	}
	if pv.open {
		viewer_key(key, ctrl)
		return
	}
	if app.menu_open {
		menu_key(key)
		return
	}
	if app.dialog != .None {
		if app.dialog == .Palette && palette_key(key) do return
		if app.dialog == .Conflict && conflict_key(key) do return
		if e := active_edit(); e != nil && e.pre == "" {
			if edit_key(e, key, ctrl, shift) do return
			if ev.text != "" {
				edit_insert(e, ev.text)
				pal_sel = 0
				return
			}
		}
		switch key {
		case K_ESCAPE: push(.Dialog_Cancel)
		case K_RETURN, K_KP_ENTER: push(.Dialog_Ok)
		}
		return
	}
	if e := active_edit(); e != nil {
		if e.pre != "" do return // IME is composing
		if key == K_TAB && app.edit_focus == .Path {
			path_complete()
			return
		}
		if edit_key(e, key, ctrl, shift) || ev.text != "" {
			if ev.text != "" && !(ctrl && key == K_V) do edit_insert(e, ev.text)
			if app.edit_focus == .Search do refilter()
			return
		}
		switch key {
		case K_ESCAPE:
			if app.edit_focus == .Search {
				app.searching = false
				refilter()
			}
			app.edit_focus = .None
			return
		case K_RETURN, K_KP_ENTER:
			if app.edit_focus == .Path {
				app.edit_focus = .None
				p := strings.clone(strings.trim_space(edit_str(&app.path_edit)), context.temp_allocator)
				if strings.has_prefix(p, "~") do p = strings.concatenate({app.home, p[1:]}, context.temp_allocator)
				// not a path here: words of a folder name → the folder used most (like zoxide's z)
				if !filepath.is_abs(p) && !os.is_dir(full_path(p)) {
					if m := frecent_matches(p, time.time_to_unix(time.now()), 1); len(m) > 0 do p = m[0].path
				}
				push(.Navigate, 0, p)
			} else if app.edit_focus == .Chooser {
				chooser_accept() // the save name: Enter saves
			} else {
				app.edit_focus = .None
				if len(selection()) == 0 && len(app.view) > 0 do move_focus(-len(app.view), false)
				push(.Open, -1)
			}
			return
		case K_DOWN:
			if app.edit_focus == .Search {
				app.edit_focus = .None
				move_focus(1, false)
			}
			return
		}
		if !ctrl && !alt do return
	}

	if vim_key(key, ev.mods) do return
	if c, ok := key_command(key, ev.mods); ok { // bindings: defaults or config.ame keys { }
		run_command(c)
		return
	}
	cols := app.cols if app.grid else 1
	switch {
	case tree_mode() && (key == K_RIGHT || key == K_LEFT) && app.focus >= 0: tree_key(key == K_RIGHT)
	case key == K_LEFT && app.grid: move_focus(-1, shift)
	case key == K_RIGHT && app.grid: move_focus(1, shift)
	case key == K_UP: move_focus(-cols, shift)
	case key == K_DOWN: move_focus(cols, shift)
	case key == K_HOME: move_focus(-len(app.view), shift)
	case key == K_END: move_focus(len(app.view), shift)
	case key == K_ESCAPE && chooser_active() && !app.searching && len(selection()) == 0:
		chooser_cancel()
	case key == K_ESCAPE:
		if app.searching {app.searching = false; refilter()}
		else do clear_sel()
	case key == K_MENU || (shift && key == K_F10):
		app.mx, app.my = app.body.x + app.body.w / 3, app.body.y + app.body.h / 3
		sel := selection()
		push(.Context, sel[0] if len(sel) > 0 else -1)
	case key == K_TAB && app.split && !ctrl: swap_panes()
	case !ctrl && !alt && ev.text != "" && cfg.type_jump:
		type_jump(ev.text) // move to the first name starting with what was typed
	case !ctrl && !alt && ev.text != "":
		// type-ahead search like GNOME Files
		edit_set(&app.search, ev.text)
		app.searching = true
		app.edit_focus = .Search
		refilter()
	}
}

// Applies one event; returns true when a frame should run right away
// (clicks and keys are processed one by one so none get merged).
on_event :: proc(ev: Ev) -> bool {
	defer if ev.kind != .Preedit do delete(ev.text)
	app.mod = ev.mods
	switch ev.kind {
	case .None:
	case .Quit:
		app.running = false
	case .Motion:
		app.mx, app.my = ev.x * app.S, ev.y * app.S
	case .Down:
		app.mx, app.my = ev.x * app.S, ev.y * app.S
		if ev.button == 1 && window_grab(app.mx, app.my) do return false
		if ev.button == 8 || ev.button == 9 { // mouse side buttons, as in every file manager
			if app.blocked || app.menu_open || app.dialog != .None do return false
			push(.Back if ev.button == 8 else .Forward)
			return true
		}
		app.pressed, app.held = true, true
		app.button, app.clicks = ev.button, ev.clicks
		if app.edit_focus == .Path && app.my > app.header_h do app.edit_focus = .None
		return true
	case .Up:
		app.released, app.held = true, false
		return true
	case .Wheel:
		app.wheel += ev.wheel
		app.mx, app.my = ev.x * app.S, ev.y * app.S
		if swipe(ev.hwheel, ev.wheel) do return true
	case .Key:
		on_key(ev)
		return true
	case .Text:
		if term_focused() && app.dialog == .None {
			term_text(ev.text) // IME input into the terminal panel
			return true
		}
		if e := active_edit(); e != nil {
			edit_insert(e, ev.text)
			if app.edit_focus == .Search do refilter()
		}
		return true
	case .Preedit:
		if e := active_edit(); e != nil {
			delete(e.pre)
			e.pre = ev.text
		} else do delete(ev.text)
	case .Focus:
		if ev.button == 0 do refresh_devices() // drives may have been plugged in meanwhile
		if ev.button == 0 && is_storage_view() do packages_rescan() // back from a removal's terminal
	case .Dnd_Motion:
		app.dnd_on, app.dnd_x, app.dnd_y = true, ev.x * app.S, ev.y * app.S
		dd.mods = ev.mods
		plat_drag_icon_show(false) // over our window we draw the ghost ourselves
	case .Dnd_Leave:
		app.dnd_on = false
		plat_drag_icon_show(true)
	case .Drag_End:
		app.held, app.idrag_on = false, false
		if dd.fly_t0 == 0 do drag_clear()
	case .Dnd_Drop:
		app.dnd_on = false
		drag_drop(ev.text, ev.button)
		return true
	}
	return false
}

// ---------------------------------------------------------------------------

build_places :: proc() {
	add :: proc(label: string, icon: rune, path: string) {
		if os.is_dir(path) do append(&app.places, Place{label, icon, strings.clone(path)})
	}
	add("ホーム", I_HOME, app.home)
	dirs := [?]struct {
		key, fallback, label: string,
		icon:                 rune,
	} {
		{"XDG_DESKTOP_DIR", "Desktop", "デスクトップ", I_DESKTOP},
		{"XDG_DOCUMENTS_DIR", "Documents", "ドキュメント", I_DOCS},
		{"XDG_DOWNLOAD_DIR", "Downloads", "ダウンロード", I_DOWNLOAD},
		{"XDG_MUSIC_DIR", "Music", "ミュージック", I_MUSIC},
		{"XDG_PICTURES_DIR", "Pictures", "ピクチャ", I_PICTURES},
		{"XDG_VIDEOS_DIR", "Videos", "ビデオ", I_VIDEO},
	}
	// ~/.config/user-dirs.dirs (localized folder names)
	user_dirs := make(map[string]string, context.temp_allocator)
	cfg, _ := filepath.join({app.home, ".config/user-dirs.dirs"}, context.temp_allocator)
	if data, err := os.read_entire_file_from_path(cfg, context.temp_allocator); err == nil {
		text := string(data)
		for line in strings.split_lines_iterator(&text) {
			k, _, v := strings.partition(line, "=")
			v = strings.trim(v, "\"")
			if strings.has_prefix(v, "$HOME") do v = strings.concatenate({app.home, v[5:]}, context.temp_allocator)
			if k != "" && v != "" && v != app.home do user_dirs[k] = v
		}
	}
	for d in dirs {
		p, ok := user_dirs[d.key]
		if !ok do p, _ = filepath.join({app.home, d.fallback}, context.temp_allocator)
		if d.key == "XDG_DOCUMENTS_DIR" && !os.is_dir(p) do _ = os.make_directory_all(p) // always offer Documents (standard XDG folder)
		add(d.label, d.icon, p)
	}
	when ODIN_OS != .Windows do os.make_directory_all(app.trash_files)
	append(&app.places, Place{"ゴミ箱", I_TRASH, app.trash_files})
	append(&app.places, Place{"コンピューター", I_DRIVE, "/"})
}

dump_frame :: proc(path: string) {
	// debug: raw premultiplied ARGB with a 8-byte w/h header (see tools/dump2png.py)
	buf := make([]u8, 8 + int(cv.w * cv.h) * 4, context.temp_allocator)
	(^[2]i32)(&buf[0])^ = {cv.w, cv.h}
	for y in 0 ..< cv.h {
		copy(buf[8 + int(y * cv.w) * 4:][:cv.w * 4], ([^]u8)(&cv.px[y * cv.stride])[:cv.w * 4])
	}
	_ = os.write_entire_file(path, buf)
}

main :: proc() {
	if len(os.args) >= 2 && os.args[1] == "--render" do os.exit(render_helper_main(os.args[2:])) // document renderer (viewer.odin)
	if len(os.args) >= 2 && os.args[1] == "--hold" do os.exit(hold_main(os.args[2:])) // inside a removal's terminal (pkgs.odin)
	when ODIN_OS != .Darwin && ODIN_OS != .Windows {
		if len(os.args) >= 2 && os.args[1] == "--portal" do os.exit(portal_main()) // the file chooser service (portal.odin)
	}
	settings_load() // config.ame: theme, keys, actions
	frecent_load()

	if !font_init() {
		fmt.eprintln("Ame-FileManager: no usable font found")
		os.exit(1)
	}
	if !plat_init("Ame-FileManager", "ame-filemanager", 1000, 640) {
		fmt.eprintln("Ame-FileManager: cannot open a window:", PLAT_NEEDS)
		os.exit(1)
	}

	app.home, _ = os.user_home_dir(context.allocator) // $HOME; %USERPROFILE% on Windows
	if app.home == "" do app.home = "/"
	app.trash_files = gf.trash_files_dir()
	app.grid = true
	load_view_prefs()
	app.focus, app.anchor = -1, -1
	app.running = true
	app.S = 1
	build_places()
	load_bookmarks()
	load_tags()
	load_servers()
	append(&app.tabs, Tab{})

	project_async = true
	start := app.home // a plain start always opens Home
	if len(os.args) > 2 && os.args[1] == "--choose" { // a file chooser for another app (chooser.odin)
		if f := chooser_parse(os.args[2:]); f != "" && os.is_dir(f) do start = f
	}
	selects := make([dynamic]string, context.temp_allocator) // files given on the command line (FileManager1.ShowItems): shown selected
	if len(os.args) > 1 && os.args[1] != "--choose" {
		for a in os.args[1:] {
			p := uri_path(a) if strings.has_prefix(a, "file://") else a
			if p == "" do continue
			if !filepath.is_abs(p) do p, _ = filepath.abs(p, context.temp_allocator)
			if os.is_dir(p) && len(selects) == 0 {start = p; break}
			if len(selects) == 0 do start = filepath.dir(p)
			if filepath.dir(p) == start do append(&selects, filepath.base(p))
		}
	}
	if !go_to(start) do go_to(app.home)
	for name in selects do for vi, k in app.view do if app.entries[vi].name == name {
		app.entries[vi].sel = true
		app.focus, app.anchor = k, k
		ensure_visible(k)
	}
	dump_path := os.get_env("GF_DUMP", context.allocator)
	watch_init()
	load_rules()
	refresh_devices()










	dirty, urgent, starved := true, false, false
	timer_dirty := false // only redraw_in's rects are due (a partial frame may do)
	stats.on = os.get_env("GF_STATS", context.temp_allocator) == "1"
	when ODIN_OS == .Linux {
		// let the kernel batch our timer wake-ups with others' (up to 2 ms late; input isn't timed)
		c_prctl(PR_SET_TIMERSLACK, 2_000_000)
	}
	refresh_at, other_refresh_at: i64 // debounced reloads after directory changes
	for app.running && !plat_closed() {
		now := ticks_ms()
		if refresh_at != 0 && now >= refresh_at {
			refresh_at = 0
			if app.dialog == .None do reload()
			dirty = true
		}
		if other_refresh_at != 0 && now >= other_refresh_at && app.split {
			other_refresh_at = 0
			swap_panes()
			reload()
			swap_panes()
			dirty = true
		}
		if rules_tick() do dirty = true
		if devices_tick() do dirty = true
		if project_tick() {
			dirty = true
			// folders' languages arrive from the worker: re-sort / re-filter by them
			if app.sort == .Lang || app.group == .Lang || app.lang_filter != "" do refilter()
		}
		if folder_sizes_poll() do dirty = true
		if storage_poll() do dirty = true
		if content_poll() {
			refilter()
			dirty = true
		}
		if git_poll() do dirty = true
		if music_poll() do dirty = true
		if app.walking {
			// draw when results came in or the walk ended; the spinner books its own frames
			if step_walk() {
				refilter()
				dirty = true
			}
			if !app.walking do dirty = true
		}
		// clicks/keys draw at once; hover/scroll wait for the compositor's frame callback
		if (dirty || timer_dirty) && (urgent || plat_can_draw()) {
			buf, bw, bh := plat_begin()
			starved = buf == nil
			if buf != nil {
				app.S = plat_scale()
				prev := plat_last()
				whole := [4]i32{0, 0, bw, bh}
				// only a spinner / progress bar is due: draw inside its rect, over the frame on screen
				limit := whole
				partial := !dirty && !urgent && prev != nil && !redraw_whole && redraw_area[2] > redraw_area[0]
				if partial {
					limit = {max(redraw_area[0], 0), max(redraw_area[1], 0), min(redraw_area[2], bw), min(redraw_area[3], bh)}
					if buf != prev do dmg_catch_up(buf.px, prev.px, bw, bw, bh, buf.seq)
				}
				cv = Canvas{px = buf.px, w = bw, h = bh, stride = bw, clip = limit, limit = limit}
				redraw_at, redraw_area, redraw_whole = 0, {}, false // this frame is the one asked for
				t0 := time.tick_now() if stats.on else {}
				frame()
				app.pressed, app.released, app.wheel = false, false, 0
				if len(app.pending) > 0 {
					run_pending()
					frame()
				}
				// what changed against the frame on screen
				dmg: Damage
				full := prev == nil || urgent || (buf == prev && !partial)
				if !full {
					if buf == prev do dmg_add(&dmg, limit) // drawn over it: no copy left to compare with
					else if app.animating && !partial do full = true // things moving: most of it changes, skip comparing
					else do dmg = frame_diff(buf.px, prev.px, bw, limit)
				}
				sent := full || dmg.n > 0
				if sent {
					plat_present(buf, nil if full else &dmg)
					buf.seq = dmg_presented(dmg, full)
				}
				if stats.on {
					stats.frames += 1
					stats.draw_us += i64(time.duration_microseconds(time.tick_since(t0)))
					if partial do stats.partial += 1
					if !sent do stats.unchanged += 1
					if full do stats.sent_px += i64(bw) * i64(bh)
					else do for r in dmg.r[:dmg.n] do stats.sent_px += i64(r[2] - r[0]) * i64(r[3] - r[1])
				}
				dirty, urgent, timer_dirty = false, false, false
				// next frame comes with the frame callback; none was asked for if nothing was sent
				if app.animating {
					if sent do dirty = true
					else do redraw_in(16)
				}
				if dump_path != "" && (!app.animating || frame_no > 60) { // dump the settled frame (or give up waiting)
					dump_frame(dump_path)
					break
				}
			}
		}
		if stats.on do stats_tick()
		want := (app.edit_focus != .None && active_edit() != nil) || term_focused()
		plat_text_input(want, app.ime_rect)
		free_all(context.temp_allocator)

		timeout := -1
		if app.toast != "" && app.toast_until > ticks_ms() do timeout = int(app.toast_until - ticks_ms()) + 10
		// waiting for a frame callback or a buffer release: both arrive on the Wayland fd.
		// Only if no buffer could be had, look again after a while in case a release was lost.
		if (dirty || timer_dirty) && starved && (timeout < 0 || timeout > 250) do timeout = 250
		when ODIN_OS != .Linux {
			if len(spawned) > 0 && (timeout < 0 || timeout > 100) do timeout = 100 // reap children (no pidfd)
		}
		if app.walking do timeout = 0 // keep searching between events
		// playing: the mini player's equalizer at ~12 fps; Now Playing only needs its clock
		// and seek bar (4 fps) — lyrics scrolling and video drive their own frames
		tick := 250 if mu.full else 80
		if music_playing() && !mu.paused && plat_visible() && (timeout < 0 || timeout > tick) do timeout = tick
		for deadline in ([]i64{refresh_at, other_refresh_at, rules_deadline(), project_deadline(), devices_deadline(), jump_deadline()}) {
			if deadline == 0 do continue
			d := int(max(deadline - ticks_ms(), 0))
			timeout = d if timeout < 0 else min(timeout, d)
		}
		// a wake-up for these needs the whole window; redraw_at's may need only its rect
		other_timeout, wait_from := timeout, ticks_ms()
		if redraw_at != 0 {
			d := int(max(redraw_at - ticks_ms(), 0))
			timeout = d if timeout < 0 else min(timeout, d)
		}
		dirs := make([dynamic]string, context.temp_allocator)
		if !is_arc_path(app.cwd) do append(&dirs, app.cwd)
		if app.split && !is_arc_path(app.other.cwd) do append(&dirs, app.other.cwd)
		settings_watch_dirs(&dirs) // config.ame applies when saved
		for r in rules do append(&dirs, r.dir)
		project_watch_dirs(&dirs) // project badges follow edits, downloads and new files live
		devices_watch_dirs(&dirs) // phones and drives show up when plugged in
		watch_set(dirs[:])
		if len(jobs) > 0 do update_progress()
		term_follow() // the terminal panel cds along with the view
		wfds := make([dynamic]Wfd, context.temp_allocator)
		append(&wfds, ..watch_fds())
		term_fds(&wfds)
		child_fds(&wfds) // finished children wake us (Linux pidfd, Windows handle) instead of polling
		alive, redraw, timed_out := plat_wait(timeout, wfds[:])
		if !alive {
			fmt.eprintln("Ame-FileManager:", plat_error())
			break
		}
		for d in watch_poll() {
			if d == app.cwd do refresh_at = ticks_ms() + 150
			if app.split && d == app.other.cwd do other_refresh_at = ticks_ms() + 150
			rule_dir_changed(d)
			project_changed(d)
			devices_changed(d)
			if settings_changed(d) do dirty = true
		}
		if reap_jobs() || reap_ops() {
			if app.dialog == .None do reload()
			dirty = true // the progress panel goes, the list changes
		}
		if term_poll() do dirty = true
		// timeout = toast expired or retrying a busy buffer
		if redraw || (timed_out && other_timeout >= 0 && ticks_ms() - wait_from >= i64(other_timeout)) do dirty = true
		if redraw_at != 0 && ticks_ms() >= redraw_at {
			redraw_at = 0
			if redraw_whole do dirty = true
			else do timer_dirty = true
		}
		if redraw do urgent = true // configure (e.g. move/resize): answer with a new-size buffer at once, never leave it unpainted
		if len(events) == 0 do continue
		// apply events; stop at the first click/key so it gets its own frame
		n := 0
		for n < len(events) {
			ev := events[n]
			n += 1
			ox, oy := app.mx, app.my
			handled := on_event(ev)
			if ev.kind != .Motion || pointer_matters(ox, oy) do dirty = true
			if handled {
				if len(app.pending) > 0 do run_pending()
				urgent = true
				break
			}
		}
		remove_range(&events, 0, n)
	}
	frecent_save()
	// leave nothing running behind
	music_stop()
	term_shutdown()
	for op in ops do sync.atomic_store(&op.prog.cancel, true)
	for len(ops) > 0 do reap_ops()
}

// ---------------------------------------------------------------------------
// Tabs

save_tab :: proc() {
	t := &app.tabs[app.cur_tab]
	delete(t.cwd)
	t.cwd = strings.clone(app.cwd)
	t.back, t.fwd, t.scroll = app.back, app.fwd, app.scroll_to
}

// Makes tab i current. The previous tab must have been saved (or freed) first.
activate_tab :: proc(i: int) {
	t := &app.tabs[i]
	app.cur_tab = i
	app.back, app.fwd = t.back, t.fwd
	app.searching = false
	if app.edit_focus == .Search || app.edit_focus == .Path do app.edit_focus = .None
	if !go_to(t.cwd, .Replace) do go_to(app.home, .Replace)
	app.scroll_to = t.scroll
	app.nav_t0, app.nav_dir = now_s(), 0
}

new_tab :: proc(path: string) {
	save_tab()
	append(&app.tabs, Tab{cwd = strings.clone(path)})
	activate_tab(len(app.tabs) - 1)
}

close_tab :: proc(i: int) {
	if len(app.tabs) <= 1 {
		app.running = false
		return
	}
	free_history :: proc(back, fwd: ^[dynamic]string) {
		for s in back do delete(s)
		for s in fwd do delete(s)
		delete(back^)
		delete(fwd^)
	}
	t := &app.tabs[i]
	if i == app.cur_tab do free_history(&app.back, &app.fwd) // the live copies are the real ones
	else do free_history(&t.back, &t.fwd)
	delete(t.cwd)
	ordered_remove(&app.tabs, i)
	if i < app.cur_tab {
		app.cur_tab -= 1
	} else if i == app.cur_tab {
		activate_tab(min(i, len(app.tabs) - 1))
	}
}

tab_title :: proc(i: int) -> string {
	if i == app.cur_tab do return location_name()
	c := app.tabs[i].cwd
	if c == app.trash_files do return "ゴミ箱"
	if c == app.home do return "ホーム"
	return filepath.base(c)
}

draw_tabbar :: proc(r: Rect) {
	fill({r.x, r.y + r.h - 1, r.w, 1}, LINE)
	n := len(app.tabs)
	tw := min(px(240), (r.w - px(12) - px(40)) / f32(n)) // room for the + button
	x0 := r.x + px(6)
	target := x0 + f32(app.cur_tab) * tw
	if app.tab_x == 0 do app.tab_x = target
	if d := target - app.tab_x; abs(d) > 0.5 {
		app.tab_x += d * (1 - math.exp(-app.dt * 18 * anim_k()))
		app.animating = true
	} else do app.tab_x = target
	rrect({app.tab_x + px(2), r.y + px(4), tw - px(4), r.h - px(9)}, px(7), ACTIVE)
	size := fs(13)
	for i in 0 ..< n {
		tr := Rect{x0 + f32(i) * tw + px(2), r.y + px(4), tw - px(4), r.h - px(9)}
		hov := hovering(tr)
		if hov && i != app.cur_tab do rrect(tr, px(7), HOVER)
		tab_drag_hover(tr, i)
		title := ellipsize(tab_title(i), size, tr.w - px(44), i == app.cur_tab)
		ttw := f32(text_width(title, size, i == app.cur_tab))
		text(tr.x + (tr.w - ttw) / 2, baseline(tr, size), title, size, FG if i == app.cur_tab else DIM, i == app.cur_tab)
		cr := Rect{tr.x + tr.w - px(28), tr.y + (tr.h - px(22)) / 2, px(22), px(22)}
		if hov || i == app.cur_tab {
			if hovering(cr) do rrect(cr, px(11), HOVER)
			glyph_center(cr, I_CLOSE, fs(10), DIM)
		}
		switch {
		case clicked(cr) && (hov || i == app.cur_tab): push(.Close_Tab, i)
		case clicked(tr):                              push(.Switch_Tab, i)
		case hov && app.pressed && app.button == 2:    push(.Close_Tab, i)
		}
	}
	plus := Rect{x0 + f32(n) * tw + px(4), r.y + px(5), px(30), r.h - px(11)}
	if icon_button(plus, I_PLUS) do push(.New_Tab)
}

// ---------------------------------------------------------------------------
// Recursive search: walks subfolders a few ms per frame so typing stays smooth

MAX_SEARCH_RESULTS :: 5000

stop_walk :: proc() {
	content_stop()
	clear(&content_names)
	virtual.arena_free_all(&app.search_arena)
	clear(&app.tree_loaded) // its keys and the tree's child entries lived in that arena
	app.walk_stack = {}
	app.walk_q = ""
	app.walking = false
	app.base_count = len(app.entries)
}

start_walk :: proc(q: string) {
	resize(&app.entries, app.base_count)
	base := app.base_count
	stop_walk()
	app.base_count = base
	if q == "" do return
	a := virtual.arena_allocator(&app.search_arena)
	app.walk_q = strings.clone(q, a)
	app.walk_stack = make([dynamic]string, a)
	for e in app.entries[:app.base_count] {
		if e.is_dir && !e.is_link && (app.show_hidden || !e.hidden) do append(&app.walk_stack, e.name)
	}
	app.walking = len(app.walk_stack) > 0
}

// Returns true if new results were added.
step_walk :: proc(budget_ms: i64 = 6) -> bool {
	a := virtual.arena_allocator(&app.search_arena)
	t0 := ticks_ms()
	added := false
	for len(app.walk_stack) > 0 && ticks_ms() - t0 < budget_ms {
		if len(app.entries) - app.base_count >= MAX_SEARCH_RESULTS {
			clear(&app.walk_stack)
			break
		}
		rel := pop(&app.walk_stack)
		infos, err := os.read_all_directory_by_path(full_path(rel), context.temp_allocator)
		if err != nil do continue
		for fi in infos {
			hidden := strings.has_prefix(fi.name, ".")
			if hidden && !app.show_hidden do continue
			child, _ := filepath.join({rel, fi.name}, a)
			is_dir := fi.type == .Directory
			if is_dir do append(&app.walk_stack, child) // symlinks are not followed (no loops)
			if strings.contains(strings.to_lower(fi.name, context.temp_allocator), app.walk_q) && child not_in content_names {
				append(&app.entries, Entry {
					name = child, size = fi.size, mtime = fi.modification_time._nsec / 1_000_000_000,
					btime = fi.creation_time._nsec / 1_000_000_000, atime = fi.access_time._nsec / 1_000_000_000,
					is_dir = is_dir, is_link = fi.type == .Symlink, hidden = hidden, kind = kind_of(fi.name, fi.mode),
				})
				added = true
			}
		}
	}
	app.walking = len(app.walk_stack) > 0
	return added
}

// ---------------------------------------------------------------------------
// Split view (F3): two independent panes, Tab switches the active one

swap_panes :: proc() {
	app.pane, app.other = app.other, app.pane
	apply_folder_prefs(app.cwd) // header/menus show the now-active folder's order
}

pane_rect :: proc(area: Rect, right: bool) -> Rect {
	if !app.split do return area
	half := math.floor(area.w / 2)
	return {area.x + half + 1, area.y, area.w - half - 1, area.h} if right else {area.x, area.y, half, area.h}
}

draw_pane :: proc(r: Rect, active: bool) {
	draw_tabbar({r.x, r.y, r.w, px(38)}) // always shown, like a browser
	if app.split && active do fill({r.x, r.y, r.w, px(2)}, ACCENT)
	app.body = {r.x, r.y + px(38), r.w, r.h - px(38)}
	draw_body()
	if app.split && !active do fill(r, hex(0x000000, 40))
}

toggle_split :: proc() {
	if !app.split {
		cwd := strings.clone(app.cwd, context.temp_allocator)
		swap_panes()
		app.pane = {is_right = true}
		app.focus, app.anchor = -1, -1
		append(&app.tabs, Tab{})
		go_to(cwd)
		swap_panes()
		app.split = true
		return
	}
	// closing: keep the active pane, drop the other one
	o := &app.other
	virtual.arena_destroy(&o.listing)
	virtual.arena_destroy(&o.search_arena)
	for t, i in o.tabs {
		delete(t.cwd)
		if i == o.cur_tab do continue // its history is the live o.back/o.fwd below
		for x in t.back do delete(x)
		for x in t.fwd do delete(x)
		delete(t.back)
		delete(t.fwd)
	}
	for x in o.back do delete(x)
	for x in o.fwd do delete(x)
	delete(o.back)
	delete(o.fwd)
	delete(o.cwd)
	delete(o.entries)
	delete(o.view)
	delete(o.tabs)
	delete(o.search.buf)
	clear_git(&o.git)
	delete(o.git)
	app.other = {}
	app.is_right = false
	app.split = false
}

// Copies the selected items' paths (or the current folder's) as text.
copy_path :: proc() {
	paths := make([dynamic]string, context.temp_allocator)
	for vi in selection() do append(&paths, full_path(app.entries[vi].name))
	if len(paths) == 0 {
		if is_tag_view() do return
		append(&paths, app.cwd)
	}
	plat_set_clipboard_text(strings.join(paths[:], "\n", context.temp_allocator))
	if len(paths) == 1 do toastf(tr("パスをコピーしました: %s"), paths[0])
	else do toastf(tr("%d 個のパスをコピーしました"), len(paths))
}
