package main

// Chooser mode (`ame-filemanager --choose open|folder|save …`, started by portal.odin for
// other apps' "open" / "save as"): the normal window with a bar at the bottom — the choice,
// a type filter, the name to save as — and 開く / 保存 / キャンセル. The chosen paths go to
// stdout, one per line; closing or cancelling prints nothing.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

Chooser_Filter :: struct {
	name:     string,
	patterns: string, // "*.png *.jpg" (globs only; MIME filters become "*")
}

Chooser_Mode :: enum u8 {
	Off, Open, Folder, Save,
}

chooser: struct {
	mode:     Chooser_Mode,
	multiple: bool,
	title:    string,
	accept:   string,
	filters:  [dynamic]Chooser_Filter,
	filter:   int, // current filter (index), when there are any
	name:     Edit, // save: the file name
	overwrite: string, // save: path waiting for "上書きしますか？"
}

chooser_active :: proc() -> bool {return chooser.mode != .Off}

// --choose MODE [--multiple] [--title T] [--accept L] [--name N] [--folder F] [--filter "Name|*.a *.b"]…
// Returns the folder to start in ("" = home).
chooser_parse :: proc(args: []string) -> (folder: string) {
	if len(args) == 0 do return
	switch args[0] {
	case "open":   chooser.mode = .Open
	case "folder": chooser.mode = .Folder
	case "save":   chooser.mode = .Save
	case:          return
	}
	for i := 1; i < len(args); i += 1 {
		val := args[i + 1] if i + 1 < len(args) else ""
		switch args[i] {
		case "--multiple": chooser.multiple = true; continue
		case "--title":    chooser.title = val
		case "--accept":   chooser.accept = val
		case "--name":     edit_set(&chooser.name, val)
		case "--folder":   folder = val
		case "--filter":
			name, _, pats := strings.partition(val, "|")
			append(&chooser.filters, Chooser_Filter{name, pats})
		case: continue
		}
		i += 1
	}
	if chooser.mode == .Save {
		// select the name without its extension, ready to type over
		n := edit_str(&chooser.name)
		dot := strings.last_index_byte(n, '.')
		chooser.name.anchor, chooser.name.cur = 0, dot if dot > 0 else len(n)
		app.edit_focus = .Chooser
	}
	return
}

// Files the current filter hides (folders always show; a folder chooser shows only folders).
chooser_hides :: proc(e: ^Entry) -> bool {
	if !chooser_active() || e.is_dir do return false
	if chooser.mode == .Folder do return true
	if len(chooser.filters) == 0 do return false
	pats := chooser.filters[clamp(chooser.filter, 0, len(chooser.filters) - 1)].patterns
	return pats != "" && pats != "*" && !pattern_matches(pats, e.name)
}

chooser_height :: proc() -> f32 {return px(64) if chooser_active() else 0}

// Prints the answer and closes the window.
@(private = "file")
finish :: proc(paths: []string) {
	for p in paths {
		if strings.contains_rune(p, '\n') do continue // one path per line
		_, _ = os.write(os.stdout, transmute([]u8)strings.concatenate({p, "\n"}, context.temp_allocator))
	}
	app.running = false
}

// Enter / double-click / the button in open mode: the selected files (and folder mode: the
// selected folder, or the one on screen).
chooser_accept :: proc() {
	switch chooser.mode {
	case .Off:
	case .Open:
		paths := make([dynamic]string, context.temp_allocator)
		for vi in selection() do if !app.entries[vi].is_dir do append(&paths, full_path(app.entries[vi].name))
		if len(paths) == 0 do return
		if !chooser.multiple do resize(&paths, 1)
		finish(paths[:])
	case .Folder:
		sel := selection()
		if len(sel) == 1 && app.entries[sel[0]].is_dir do finish({full_path(app.entries[sel[0]].name)})
		else if !is_tag_view() do finish({app.cwd})
	case .Save:
		name := strings.trim_space(edit_str(&chooser.name))
		if name == "" || strings.contains_rune(name, '/') || is_tag_view() {
			toastf(tr("保存する名前を入力してください"))
			return
		}
		path, _ := filepath.join({app.cwd, name}, context.temp_allocator)
		if os.is_dir(path) {
			go_to(path) // a folder's name: go in, like other choosers
			return
		}
		if os.exists(path) {
			delete(chooser.overwrite)
			chooser.overwrite = strings.clone(path)
			app.dialog = .Overwrite
			return
		}
		finish({path})
	}
}

chooser_overwrite_ok :: proc() {
	app.dialog = .None
	finish({chooser.overwrite})
}

chooser_cancel :: proc() {finish(nil)}

selection_has_dir :: proc() -> bool {
	for vi in selection() do if app.entries[vi].is_dir do return true
	return false
}

// Opening a file in chooser mode chooses it (save mode: takes its name).
chooser_open :: proc(vi: int) {
	e := app.entries[vi]
	if chooser.mode == .Save {
		edit_set(&chooser.name, filepath.base(e.name))
		chooser_accept()
		return
	}
	if chooser.mode == .Open {
		clear_sel()
		app.entries[vi].sel = true
		chooser_accept()
	}
}

draw_chooser_bar :: proc(r: Rect) {
	if !chooser_active() do return
	fill(r, hex(0x0b0f1a, 235))
	fill({r.x, r.y, r.w, 1}, LINE)
	y := r.y + (r.h - px(36)) / 2
	right := r.x + r.w - px(16)
	ok_label := chooser.accept
	if ok_label == "" do ok_label = "保存" if chooser.mode == .Save else ("このフォルダーを選択" if chooser.mode == .Folder else "開く")
	okw := max(px(100), f32(text_width(ok_label, fs(14), true)) + px(32))
	ok := Rect{right - okw, y, okw, px(36)}
	cancel := Rect{ok.x - px(108), y, px(100), px(36)}
	sel_files := 0
	for vi in selection() do if !app.entries[vi].is_dir do sel_files += 1
	enabled := chooser.mode != .Open || sel_files > 0
	if text_button(ok, ok_label, 1 if enabled else 0) && enabled do chooser_accept()
	if text_button(cancel, "キャンセル") do finish(nil)
	x := r.x + px(16)
	// type filter: a button that cycles through the app's filters
	if len(chooser.filters) > 0 {
		f := chooser.filters[clamp(chooser.filter, 0, len(chooser.filters) - 1)]
		label := fmt.tprintf("%s ▾", f.name)
		fw := min(f32(text_width(label, fs(12))) + px(24), px(220))
		fr := Rect{cancel.x - fw - px(12), y + px(4), fw, px(28)}
		rrect(fr, px(14), tint(22))
		text(fr.x + px(12), baseline(fr, fs(12)), ellipsize(label, fs(12), fw - px(16)), fs(12), FG)
		if clicked(fr) {
			chooser.filter = (chooser.filter + 1) % len(chooser.filters)
			refilter()
		}
		cancel.x = fr.x + px(108) // the name field / summary ends before the filter
	}
	limit := cancel.x - px(120) - x
	switch chooser.mode {
	case .Save:
		text(x, baseline({x, y, 0, px(36)}, fs(13)), "名前", fs(13), DIM)
		er := Rect{x + px(44), y, max(limit - px(44), px(120)), px(36)}
		draw_edit(&chooser.name, er, app.edit_focus == .Chooser)
		if clicked(er) do app.edit_focus = .Chooser
	case .Open, .Folder:
		label := chooser.title if chooser.title != "" else ("ファイルを選択" if chooser.mode == .Open else "フォルダーを選択")
		sel := selection()
		if len(sel) > 0 {
			label = filepath.base(app.entries[sel[0]].name)
			if len(sel) > 1 do label = fmt.tprintf(tr("%d 個のファイル"), len(sel))
		}
		text(x, baseline({x, y, 0, px(36)}, fs(14)), ellipsize(label, fs(14), limit, true), fs(14), FG, true)
	case .Off:
	}
}
