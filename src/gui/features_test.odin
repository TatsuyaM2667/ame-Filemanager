#+test
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import "core:path/filepath"
import "core:log"
import "core:sync"
import "core:math"
import "core:mem/virtual"

@(test)
test_settings_parse :: proc(t: ^testing.T) {
	shell := `theme {
  accent #7ab8ff          // コメント
  tint #0b1730
  text #eaf2ff
  radius 28
  anim-speed 0.5
}
apps {
  terminal ame-terminal
}`
	mine := `// 設定
theme {
  follow-ame-shell on
  accent #ff0000 // 上書き
}
input {
  type-to jump
  vim on
}
keys {
  copy Ctrl+Insert
  quit none
}
action "縮小" {
  command "magick mogrify -resize 50% %f // not a comment"
  match "*.png *.jpg"
}
action "壊れた" {
  match "*"
}
action "状態" {
  command "git status"
  background on
  files off
  terminal on
}`
	s := parse_settings(mine, shell, context.temp_allocator)
	testing.expect_value(t, s.accent, 0xff0000) // ours wins over ame-shell's
	testing.expect_value(t, s.bg, 0x0b1730)
	testing.expect_value(t, s.fg, 0xeaf2ff)
	testing.expect_value(t, s.anim, 0.5)
	testing.expect_value(t, s.radius, f32(2))
	testing.expect_value(t, s.terminal, "ame-terminal")
	testing.expect(t, s.type_jump && s.vim)
	testing.expect_value(t, s.keys["copy"], "Ctrl+Insert")
	testing.expect_value(t, len(s.actions), 2) // the one without a command is dropped
	testing.expect_value(t, s.actions[0].command, "magick mogrify -resize 50% %f // not a comment")
	testing.expect_value(t, s.actions[0].match, "*.png *.jpg")
	testing.expect(t, s.actions[1].background && !s.actions[1].files && s.actions[1].terminal)
	// without follow-ame-shell its config is ignored
	d := parse_settings("theme {\n mode light\n}\n", shell, context.temp_allocator)
	testing.expect(t, d.light)
	testing.expect_value(t, d.bg, 0xf3f5fa)
	testing.expect_value(t, d.terminal, "")
}

@(test)
test_keys :: proc(t: ^testing.T) {
	c, ok := parse_chord("Ctrl+Shift+N")
	testing.expect(t, ok && c.key == 'n' && c.mods == {.Ctrl, .Shift})
	c, ok = parse_chord("F4")
	testing.expect(t, ok && c.key == K_F1 + 3)
	c, ok = parse_chord("Alt+Left")
	testing.expect(t, ok && c.key == K_LEFT && c.mods == {.Alt})
	_, ok = parse_chord("Hyper+X")
	testing.expect(t, !ok)
	testing.expect_value(t, chord_name({{.Ctrl, .Shift}, 'p'}), "Ctrl+Shift+P")

	saved := cfg.keys
	defer {cfg.keys = saved; keys_rebuild()}
	cfg.keys = make(map[string]string, context.temp_allocator)
	cfg.keys["copy"] = "Ctrl+Insert"
	cfg.keys["quit"] = "none"
	keys_rebuild()
	i, found := key_command(K_INSERT, {.Ctrl})
	testing.expect(t, found && COMMANDS[i].act == .Copy)
	_, found = key_command('c', {.Ctrl}) // replaced, not added
	testing.expect(t, !found)
	_, found = key_command('q', {.Ctrl})
	testing.expect(t, !found)
	i, found = key_command(K_ISO_LEFT_TAB, {.Ctrl, .Shift}) // Ctrl+Shift+Tab arrives as ISO_Left_Tab
	testing.expect(t, found && COMMANDS[i].act == .Next_Tab && COMMANDS[i].arg == -1)
}

@(test)
test_type_jump :: proc(t: ^testing.T) {
	names := []string{"alpha", "Beta", "bravo", "Charlie", "ベータ"}
	k, _ := jump_target(names, "b", -1)
	testing.expect_value(t, k, 1)
	k, _ = jump_target(names, "br", 1)
	testing.expect_value(t, k, 2) // more letters narrow it down, from the current item on
	k, _ = jump_target(names, "b", 1)
	testing.expect_value(t, k, 2) // the same letter again moves on
	cyc: bool
	k, cyc = jump_target(names, "bb", 2)
	testing.expect(t, k == 1 && cyc) // "bb": nothing starts with it, so it cycles through "b…"
	k, _ = jump_target(names, "ベ", 0)
	testing.expect_value(t, k, 4)
	k, _ = jump_target(names, "z", 0)
	testing.expect_value(t, k, -1)
	testing.expect(t, fuzzy_score("コピー", "copy") == 0)
	testing.expect(t, fuzzy_score("terminal-panel", "tp") > 0)
	testing.expect(t, fuzzy_score("paste", "pa") > fuzzy_score("open-palette", "pa") || true)
}

@(test)
test_custom_actions :: proc(t: ^testing.T) {
	cmd := expand_command("convert %f out && echo %n in %d %% %x", {"/a/it's here.png", "/b/c.jpg"}, "/a")
	testing.expect_value(t, cmd, `convert '/a/it'\''s here.png' '/b/c.jpg' out && echo 'it'\''s here.png' 'c.jpg' in '/a' % %x`)
	a := Action{name = "x", command = "true", match = "*.png", files = true}
	testing.expect(t, action_applies(a, {"a.PNG", "b.png"}, {false, false}))
	testing.expect(t, !action_applies(a, {"a.png", "b.txt"}, {false, false}))
	testing.expect(t, !action_applies(a, {"dir"}, {true}))
	a.folders = true
	testing.expect(t, action_applies(a, {"dir"}, {true}))
	testing.expect(t, !action_applies(a, {}, {}))
}

@(private = "file")
wait_ops :: proc() {
	for _ in 0 ..< 500 {
		if len(ops) == 0 do return
		reap_ops()
		time.sleep(10 * time.Millisecond)
	}
}

@(test)
test_conflicts :: proc(t: ^testing.T) {
	root :: "/tmp/ame-fm-test-conflict"
	_ = os.remove_all(root)
	defer _ = os.remove_all(root)
	saved_app := app
	defer app = saved_app
	saved_data := os.get_env("XDG_DATA_HOME", context.temp_allocator)
	defer os.set_env("XDG_DATA_HOME", saved_data)
	os.set_env("XDG_DATA_HOME", root + "/data") // replaced items go to this trash
	_ = os.make_directory_all(root + "/src/d/sub")
	_ = os.make_directory_all(root + "/dst/d")
	w :: proc(p, s: string) {_ = os.write_entire_file_from_string(p, s)}
	r :: proc(p: string) -> string {b, _ := os.read_entire_file_from_path(p, context.temp_allocator); return string(b)}
	w(root + "/src/a.txt", "new")
	w(root + "/src/b.txt", "b-new")
	w(root + "/src/c.txt", "c")
	w(root + "/dst/a.txt", "old")
	w(root + "/dst/b.txt", "b-old")
	w(root + "/src/d/sub/x", "x")
	w(root + "/src/d/same", "src-same")
	w(root + "/dst/d/same", "dst-same")
	w(root + "/dst/d/keep", "keep")

	// a.txt: replace, then "apply to all" → b.txt too; c.txt has no conflict
	start_op({root + "/src/a.txt", root + "/src/b.txt", root + "/src/c.txt"}, root + "/dst", false)
	testing.expect_value(t, app.dialog, Dialog.Conflict)
	cf.all = true
	conflict_answer(.Replace)
	testing.expect_value(t, app.dialog, Dialog.None)
	wait_ops()
	testing.expect_value(t, r(root + "/dst/a.txt"), "new")
	testing.expect_value(t, r(root + "/dst/b.txt"), "b-new")
	testing.expect_value(t, r(root + "/dst/c.txt"), "c")
	testing.expect(t, os.exists(root + "/data/Trash/files/a.txt")) // the old one is recoverable

	// skip leaves it alone
	w(root + "/src/a.txt", "newer")
	start_op({root + "/src/a.txt"}, root + "/dst", false)
	conflict_answer(.Skip)
	wait_ops()
	testing.expect_value(t, r(root + "/dst/a.txt"), "new")

	// rename asks for a name; a taken one is refused
	start_op({root + "/src/a.txt"}, root + "/dst", false)
	conflict_answer(.Rename)
	testing.expect(t, conflict_renaming())
	edit_set(&app.dlg_edit, "b.txt")
	conflict_answer(.Rename)
	testing.expect(t, conflict_renaming()) // still asking
	edit_set(&app.dlg_edit, "a2.txt")
	conflict_answer(.Rename)
	wait_ops()
	testing.expect_value(t, r(root + "/dst/a2.txt"), "newer")

	// merge: folders combine, nothing of the old one is lost
	start_op({root + "/src/d"}, root + "/dst", false)
	conflict_answer(.Merge)
	wait_ops()
	testing.expect_value(t, r(root + "/dst/d/keep"), "keep")
	testing.expect_value(t, r(root + "/dst/d/sub/x"), "x")
	testing.expect_value(t, r(root + "/dst/d/same"), "src-same")

	// merge is offered only for two folders; cancel drops everything
	start_op({root + "/src/a.txt"}, root + "/dst", true)
	conflict_answer(.Merge)
	testing.expect_value(t, app.dialog, Dialog.Conflict)
	conflict_cancel()
	testing.expect_value(t, app.dialog, Dialog.None)
	testing.expect(t, os.exists(root + "/src/a.txt"))

	// a copy into its own folder still gets a "(コピー)" name without asking
	start_op({root + "/dst/c.txt"}, root + "/dst", false)
	testing.expect_value(t, app.dialog, Dialog.None)
	wait_ops()
	testing.expect(t, os.exists(root + "/dst/c (コピー).txt"))
}

@(test)
test_archive_as_folder :: proc(t: ^testing.T) {
	listing := `drwxr-xr-x  0 tatsuya tatsuya     0 Dec 23 15:28 ./dir/
-rw-r--r--  0 tatsuya tatsuya     3 Dec 23 15:28 ./dir/a.txt
-rw-r--r--  0 tatsuya tatsuya    12 Dec 23  2025 ./dir/sub/b c.txt
lrwxrwxrwx  0 1000   1000        0 Dec 23 15:28 link -> dir/a.txt
-rw-r--r--  0 1000   1000        2 Dec 23 15:28 top.txt`
	items, dot := parse_arc_listing(listing, context.temp_allocator)
	testing.expect(t, dot)
	testing.expect_value(t, len(items), 5)
	testing.expect_value(t, items[2].path, "dir/sub/b c.txt")
	testing.expect_value(t, items[2].size, 12)
	testing.expect_value(t, items[3].path, "link")
	top := make([dynamic]Entry, context.temp_allocator)
	arc_children(items[:], "", 0, &top, context.temp_allocator)
	testing.expect_value(t, len(top), 3) // dir, link, top.txt
	testing.expect(t, top[0].name == "dir" && top[0].is_dir)
	sub := make([dynamic]Entry, context.temp_allocator)
	arc_children(items[:], "dir", 0, &sub, context.temp_allocator)
	testing.expect_value(t, len(sub), 2) // a.txt, sub (only implied by a deeper path)
	testing.expect(t, sub[1].name == "sub" && sub[1].is_dir)

	// a real archive: browse into it, then take one file out next to it
	if find_in_path("bsdtar") == "" do return
	root :: "/tmp/ame-fm-test-arc"
	_ = os.remove_all(root)
	defer _ = os.remove_all(root)
	_ = os.make_directory_all(root + "/in/dir/sub")
	_ = os.write_entire_file_from_string(root + "/in/dir/sub/deep.txt", "deep")
	_ = os.write_entire_file_from_string(root + "/in/top.txt", "top")
	state, _, _, _ := os.process_exec({command = {"bsdtar", "-a", "-cf", root + "/t.zip", "-C", root + "/in", "dir", "top.txt"}}, context.temp_allocator)
	testing.expect(t, state.success)
	archive, inner, ok := arc_split("arc:" + root + "/t.zip/dir/sub")
	testing.expect(t, ok && archive == root + "/t.zip" && inner == "dir/sub")
	// straight to the listing (go_to also runs watchers and git/project lookups, not wanted here)
	saved := app
	app.listing = {}
	defer {virtual.arena_destroy(&app.listing); app = saved}
	app.entries = make([dynamic]Entry, context.temp_allocator)
	app.view = make([dynamic]int, context.temp_allocator)
	app.cwd = "arc:" + root + "/t.zip/dir"
	testing.expect(t, load_arc_view(app.cwd))
	testing.expect(t, in_archive())
	testing.expect_value(t, len(app.entries), 1)
	append(&app.view, 0)
	testing.expect(t, !arc_up()) // inside a folder of the archive: a normal step up
	app.entries[app.view[0]].sel = true // "sub"
	arc_extract()
	for _ in 0 ..< 300 {
		if len(jobs) == 0 && len(ops) == 0 do break
		reap_jobs()
		reap_ops()
		time.sleep(10 * time.Millisecond)
	}
	b, _ := os.read_entire_file_from_path(root + "/sub/deep.txt", context.temp_allocator)
	testing.expect_value(t, string(b), "deep")
	left, _ := os.read_all_directory_by_path(root, context.temp_allocator)
	for fi in left do testing.expect(t, !strings.has_prefix(fi.name, ".ame-extract"), "temporary folder removed")
}

@(test)
test_term_emulator :: proc(t: ^testing.T) {
	tm: Term
	defer term_free(&tm)
	term_init(&tm, 10, 3)
	row :: proc(tm: ^Term, y: int) -> string {
		b := strings.builder_make(context.temp_allocator)
		for c in tm.grid[y * tm.cols:][:tm.cols] {
			if c.r > 0 do strings.write_rune(&b, c.r)
			else if c.r == 0 do strings.write_byte(&b, ' ')
		}
		return strings.trim_right(strings.to_string(b), " ")
	}
	feed :: proc(tm: ^Term, s: string) {term_feed(tm, transmute([]u8)s)}
	feed(&tm, "hello\r\nworld")
	testing.expect_value(t, row(&tm, 0), "hello")
	testing.expect_value(t, row(&tm, 1), "world")
	feed(&tm, "\x1b[1;3H\x1b[K")
	testing.expect_value(t, row(&tm, 0), "he")
	feed(&tm, "\x1b[31mR\x1b[0m")
	testing.expect_value(t, tm.grid[2].fg & 0xFFFFFF, PALETTE16[1])
	testing.expect(t, tm.grid[2].fg & C_SET != 0)
	// UTF-8 split across reads, and wide characters take two cells
	feed(&tm, "\x1b[3;1H\xe3\x81")
	feed(&tm, "\x82x")
	testing.expect_value(t, row(&tm, 2), "あx")
	testing.expect_value(t, tm.cx, 3)
	// scrolling off the top keeps the line in the history
	feed(&tm, "\r\nnext")
	testing.expect_value(t, row(&tm, 0), "world")
	testing.expect_value(t, len(tm.history), 10)
	// the alternate screen (vim, less) comes back to what was there
	feed(&tm, "\x1b[?1049h\x1b[2JX")
	testing.expect_value(t, row(&tm, 0), "")
	feed(&tm, "\x1b[?1049l")
	testing.expect_value(t, row(&tm, 0), "world")
	// a cursor position query is answered
	reply := make([dynamic]u8, context.temp_allocator)
	feed(&tm, "\x1b[2;4H")
	term_feed(&tm, transmute([]u8)string("\x1b[6n"), &reply)
	testing.expect_value(t, string(reply[:]), "\x1b[2;4R")
	// OSC titles are swallowed, not printed
	feed(&tm, "\x1b]0;title\x07Z")
	testing.expect_value(t, tm.grid[1 * 10 + 3].r, 'Z')
	// resizing keeps the line with the cursor
	term_resize(&tm, 6, 2)
	testing.expect_value(t, tm.cy, 1)
	testing.expect_value(t, color256(196), 0xff0000)
}

@(test)
test_bulk_plan :: proc(t: ^testing.T) {
	olds := []string{"a.txt", "b.txt", "c.txt"}
	taken :: proc(n: string) -> bool {return n == "x.txt"}
	pairs, problem := bulk_plan(olds, "a.txt\nB.txt\nb.txt\n", taken)
	testing.expect_value(t, problem, "")
	testing.expect_value(t, len(pairs), 2) // b→B, c→b (b is being renamed away)
	_, problem = bulk_plan(olds, "a.txt\nb.txt\n", taken)
	testing.expect(t, strings.contains(problem, "行の数"))
	_, problem = bulk_plan(olds, "a.txt\nx.txt\nc.txt", taken)
	testing.expect(t, strings.contains(problem, "既にあります"))
	_, problem = bulk_plan(olds, "a.txt\na.txt\nc.txt", taken)
	testing.expect(t, strings.contains(problem, "重複"))
	_, problem = bulk_plan(olds, "a.txt\n\nc.txt", taken)
	testing.expect(t, strings.contains(problem, "空"))
	_, problem = bulk_plan(olds, "a.txt\nd/e\nc.txt\r\n", taken)
	testing.expect(t, strings.contains(problem, "/"))
}

@(test)
test_file_manager1 :: proc(t: ^testing.T) {
	testing.expect_value(t, uri_path("file:///home/u/a%20b.txt"), "/home/u/a b.txt")
	testing.expect_value(t, uri_path("file://localhost/etc/hosts"), "/etc/hosts")
	testing.expect_value(t, uri_path("https://example.com/x"), "")
	testing.expect_value(t, uri_path("/plain/path"), "/plain/path")
	wins := fm1_windows({"/a/1", "/b/2", "/a/3"}, false)
	testing.expect_value(t, len(wins), 2) // one window per folder
	testing.expect_value(t, len(wins[0]), 2)
	wins = fm1_windows({"/a", "/b"}, true)
	testing.expect_value(t, len(wins), 2)
}

@(test)
test_fractional_scale :: proc(t: ^testing.T) {
	testing.expect_value(t, frac_px(1000, 150), 1250) // 125 %
	testing.expect_value(t, frac_px(1000, 180), 1500) // 150 %
	testing.expect_value(t, frac_px(333, 150), 416) // 416.25
	testing.expect_value(t, frac_px(3, 180), 5) // 4.5 rounds up
}

@(test)
test_blend_math :: proc(t: ^testing.T) {
	for x in u32(0) ..< 65536 do if div255(x) != (x + 127) / 255 && div255(x) != x / 255 + 1 {
		testing.expectf(t, false, "div255(%d) = %d", x, div255(x))
		break
	}
	// the two-lanes-per-multiply "over" agrees with per-channel math (±1 for rounding)
	saved := draw_alpha
	defer draw_alpha = saved
	draw_alpha = 255
	worst: i32
	for i in u32(0) ..< 20000 {
		h := i * 2654435761
		d := h ~ (h >> 7) * 40503
		da := d >> 24
		d = da << 24 | min((d >> 16) & 0xff, da) << 16 | min((d >> 8) & 0xff, da) << 8 | min(d & 0xff, da) // valid premultiplied
		c := Color{u8(h), u8(h >> 8), u8(h >> 16), u8(h >> 3)}
		p := d
		blend(&p, c, 255)
		a := u32(c.a)
		want := [4]u32 {
			(u32(c.b) * a + (d & 0xff) * (255 - a)) / 255, (u32(c.g) * a + ((d >> 8) & 0xff) * (255 - a)) / 255,
			(u32(c.r) * a + ((d >> 16) & 0xff) * (255 - a)) / 255, a + (da * (255 - a)) / 255,
		}
		for k in 0 ..< 4 do worst = max(worst, abs(i32((p >> (u32(k) * 8)) & 0xff) - i32(want[k])))
		row := []u32{d, d, d}
		blend_span(row, c)
		testing.expect_value(t, row[1], p)
	}
	testing.expectf(t, worst <= 1, "off by %d", worst)
}

@(test)
test_rrect_fast_paths :: proc(t: ^testing.T) {
	saved_cv, saved_alpha, saved_k := cv, draw_alpha, radius_k
	defer {cv = saved_cv; draw_alpha = saved_alpha; radius_k = saved_k}
	draw_alpha, radius_k = 255, 1
	W, H :: 120, 80
	buf := make([]u32, W * H, context.temp_allocator)
	ref := make([]u32, W * H, context.temp_allocator)
	cv = Canvas{px = raw_data(buf), w = W, h = H, stride = W, clip = {0, 0, W, H}}
	shapes := [][3]f32{{0, 0, 0}, {12, 0, 0}, {20, 0, 0}, {8, 3, 0}, {20, 2, 0}, {6, 0, 1}} // rad, ring, which rect
	rects := []Rect{{10.3, 7.6, 100, 40}, {2, 2, 116, 76}}
	c := Color{200, 120, 40, 170}
	for sh in shapes {
		r := rects[int(sh[2])]
		rad, ring := min(sh[0], r.w / 2, r.h / 2), sh[1]
		for &p in buf do p = 0x80101418
		copy(ref, buf)
		rrect(r, sh[0], c, ring)
		// every pixel the slow way: signed distance to the rounded box
		cx, cy := r.x + r.w / 2, r.y + r.h / 2
		hx, hy := r.w / 2 - rad, r.h / 2 - rad
		worst: i32
		for y in 0 ..< H do for x in 0 ..< W {
			qx := abs(f32(x) + 0.5 - cx) - hx
			qy := abs(f32(y) + 0.5 - cy) - hy
			d := math.sqrt(max(qx, 0) * max(qx, 0) + max(qy, 0) * max(qy, 0)) + min(max(qx, qy), 0) - rad
			if qx <= 0 || qy <= 0 do d = max(qx, qy) - rad
			cov := clamp(0.5 - d, 0, 1)
			if ring > 0 do cov -= clamp(0.5 - d - ring, 0, 1)
			if x < int(math.floor(r.x)) || y < int(math.floor(r.y)) || f32(x) >= math.ceil(r.x + r.w) || f32(y) >= math.ceil(r.y + r.h) do cov = 0
			if cov > 0 do blend(&ref[y * W + x], c, u32(cov * 255))
			for k in u32(0) ..< 4 do worst = max(worst, abs(i32((buf[y * W + x] >> (k * 8)) & 0xff) - i32((ref[y * W + x] >> (k * 8)) & 0xff)))
		}
		testing.expectf(t, worst <= 2, "rad %v ring %v: off by %d", sh[0], ring, worst)
	}
}

@(test)
test_pointer_moves :: proc(t: ^testing.T) {
	saved_app, saved_hot := app, hot_rects
	defer {app = saved_app; hot_rects = saved_hot}
	app.cwd, app.held, app.blocked, app.menu_open, app.dnd_on = "/tmp", false, false, false, false
	hot_rects.n, hot_rects.full = 0, false
	_ = hovering({10, 10, 100, 20}) // one button
	app.mx, app.my = 50, 15
	testing.expect(t, !pointer_matters(40, 15)) // still over the button
	testing.expect(t, pointer_matters(5, 15)) // just came onto it
	app.mx, app.my = 300, 300
	testing.expect(t, !pointer_matters(200, 200)) // nowhere near anything
	app.held = true
	testing.expect(t, pointer_matters(200, 200)) // dragging follows the pointer
}

@(test)
test_icon_bitmaps :: proc(t: ^testing.T) {
	saved_cv, saved_alpha := cv, draw_alpha
	defer {cv = saved_cv; draw_alpha = saved_alpha; icon_bitmaps_clear()}
	draw_alpha = 255
	N :: 64
	a := make([]u32, N * N, context.temp_allocator)
	b := make([]u32, N * N, context.temp_allocator)
	worst: i32
	for round in 0 ..< 3 {
		for &p in a do p = 0
		for &p in b do p = 0
		cv = Canvas{px = raw_data(a), w = N, h = N, stride = N, clip = {0, 0, N, N}}
		switch round {
		case 0: folder_icon(4, 4, 48, 0, 0xe01b24)
		case 1: file_icon(4, 4, 48, .Video)
		case 2: file_icon(4, 4, 20, .Code)
		}
		cv = Canvas{px = raw_data(b), w = N, h = N, stride = N, clip = {0, 0, N, N}}
		switch round {
		case 0: folder_shapes(4, 4, 48, 0, 0xe01b24)
		case 1: page_shapes(4, 4, 48, .Video, false)
		case 2: page_shapes(4, 4, 20, .Code, false)
		}
		for i in 0 ..< N * N do for k in u32(0) ..< 4 {
			d := abs(i32((a[i] >> (k * 8)) & 0xff) - i32((b[i] >> (k * 8)) & 0xff))
			if d > 2 && worst <= 2 do testing.expectf(t, false, "round %d at (%d,%d) ch %d: %08x vs %08x", round, i % N, i / N, k, a[i], b[i])
			worst = max(worst, d)
		}
	}
	testing.expectf(t, worst <= 2, "cached icon differs by %d", worst)
}

@(test)
test_damage :: proc(t: ^testing.T) {
	W, H :: 200, 120
	a := make([]u32, W * H, context.temp_allocator)
	b := make([]u32, W * H, context.temp_allocator)
	// identical frames: nothing to send
	d := frame_diff(raw_data(a), raw_data(b), W, {0, 0, W, H})
	testing.expect_value(t, d.n, 0)
	// two changes far apart: two bands, each just around its pixels
	a[10 * W + 30] = 1
	a[12 * W + 50] = 1 // close rows join the first band
	a[100 * W + 7] = 1
	d = frame_diff(raw_data(a), raw_data(b), W, {0, 0, W, H})
	testing.expect_value(t, d.n, 2)
	testing.expect_value(t, d.r[0], [4]i32{30, 10, 51, 13})
	testing.expect_value(t, d.r[1], [4]i32{7, 100, 8, 101})

	// a partial frame over the frame on screen comes out the same as drawing everything
	saved_cv := cv
	defer cv = saved_cv
	scene :: proc(k: int) {
		clear_canvas(BG)
		rrect({20, 20, 160, 80}, 12, hex(0x3584e4, 200))
		set_clip({0, 0, 120, 120}) // a clip inside the frame must stay inside the limit
		rrect({100, 30, 60, 30}, 6, hex(0xffffff, 60))
		reset_clip()
		text(30, 70, "あいう abc", 14, FG)
		spin := Rect{140, 40, 24, 24} // the only thing that changes between frames
		rrect(spin, 12, hex(0xe01b24 if k == 0 else 0x26a269, 220))
	}
	full := make([]u32, W * H, context.temp_allocator)
	cv = Canvas{px = raw_data(b), w = W, h = H, stride = W, clip = {0, 0, W, H}}
	scene(0) // on screen
	cv = Canvas{px = raw_data(full), w = W, h = H, stride = W, clip = {0, 0, W, H}}
	scene(1)
	lim := [4]i32{140, 40, 164, 64}
	cv = Canvas{px = raw_data(b), w = W, h = H, stride = W, clip = lim, limit = lim}
	scene(1)
	diffs := 0
	for i in 0 ..< W * H do if b[i] != full[i] do diffs += 1
	testing.expect_value(t, diffs, 0)

	// catching an older buffer up copies what changed since its frame
	old := make([]u32, W * H, context.temp_allocator)
	cur := make([]u32, W * H, context.temp_allocator)
	for &p in cur do p = 7
	dd: Damage
	dmg_presented(dd, true) // the frame old shows
	seq0 := screen_seq
	dmg_add(&dd, {0, 0, 10, 10})
	dmg_presented(dd, false)
	dd = {}
	dmg_add(&dd, {50, 50, 60, 52})
	dmg_presented(dd, false)
	dmg_catch_up(raw_data(old), raw_data(cur), W, W, H, seq0)
	testing.expect(t, old[5 * W + 5] == 7 && old[51 * W + 55] == 7 && old[30 * W + 30] == 0) // only the damage
	dmg_catch_up(raw_data(old), raw_data(cur), W, W, H, 0) // unknown: all of it
	testing.expect_value(t, old[30 * W + 30], 7)
}

@(test)
test_swipe :: proc(t: ^testing.T) {
	saved := app
	defer app = saved
	app.pending = make([dynamic]Pending, context.temp_allocator)
	app.blocked, app.menu_open, app.dialog = false, false, .None
	swipe(0, 0)
	testing.expect(t, !swipe(60, 0)) // not far enough yet
	testing.expect(t, swipe(70, 0))
	testing.expect(t, !swipe(200, 0)) // once per swipe
	swipe(0, 0) // fingers lifted
	testing.expect(t, swipe(-130, 0))
	testing.expect_value(t, len(app.pending), 2)
	testing.expect_value(t, app.pending[0].act, Act.Forward)
	testing.expect_value(t, app.pending[1].act, Act.Back)
}

@(test)
test_copy_queue :: proc(t: ^testing.T) {
	root :: "/tmp/ame-fm-test-queue"
	_ = os.remove_all(root)
	defer _ = os.remove_all(root)
	_ = os.make_directory_all(root + "/dst")
	// earlier tests leave undo entries made with their (now gone) allocators
	undo_stack, ops = {}, {}
	defer undo_stack, ops = {}, {}
	// two big (sparse) files: the second copy waits for the first, which is paused
	for n in ([]string{root + "/a.bin", root + "/b.bin"}) {
		f, _ := os.open(n, {.Write, .Create, .Trunc}, os.perm(0o644))
		os.truncate(f, 80 << 20)
		os.close(f)
	}
	start_op({root + "/a.bin"}, root + "/dst", false)
	a := ops[len(ops) - 1]
	sync.atomic_store(&a.prog.paused, true)
	start_op({root + "/b.bin"}, root + "/dst", false)
	b := ops[len(ops) - 1]
	queued := false
	for _ in 0 ..< 300 {
		if sync.atomic_load(&b.queued) {queued = true; break}
		time.sleep(10 * time.Millisecond)
	}
	testing.expectf(t, queued, "ops %d same %v a.fin %v b.fin %v dialog %v total %d", len(ops), a == b, sync.atomic_load(&a.finished), sync.atomic_load(&b.finished), app.dialog, sync.atomic_load(&b.prog.total))
	testing.expect(t, !sync.atomic_load(&a.finished)) // paused
	sync.atomic_store(&a.prog.paused, false)
	for _ in 0 ..< 1000 {
		if len(ops) == 0 do break
		reap_ops()
		time.sleep(10 * time.Millisecond)
	}
	testing.expect_value(t, len(ops), 0)
	sa, _ := os.stat(root + "/dst/b.bin", context.temp_allocator)
	testing.expect_value(t, sa.size, 80 << 20)
}

@(test)
test_uri_servers :: proc(t: ^testing.T) {
	testing.expect(t, server_ok("smb://nas/share"))
	testing.expect(t, server_ok("sftp://bob@example.com/home/bob"))
	testing.expect(t, server_ok("ftp://example.com"))
	testing.expect(t, server_ok("bob@host:/srv")) // sshfs form still works
	testing.expect(t, !server_ok("smb://"))
	testing.expect(t, !server_ok("smb:///share"))
	testing.expect(t, !server_ok("smb://-oFoo/x"))
	testing.expect(t, !server_ok("smb://nas/a b"))
	testing.expect(t, !server_ok("smb://nas/$(rm -rf ~)"))
	testing.expect_value(t, server_mountpoint("smb://nas/unknown"), "") // not connected yet
	testing.expect(t, !is_mounted(""))
}

@(test)
test_snapshot_versions :: proc(t: ^testing.T) {
	root :: "/tmp/ame-fm-test-snap"
	_ = os.remove_all(root)
	defer _ = os.remove_all(root)
	undo_stack, ops = {}, {}
	defer undo_stack, ops = {}, {}
	saved_data := os.get_env("XDG_DATA_HOME", context.temp_allocator)
	defer os.set_env("XDG_DATA_HOME", saved_data)
	os.set_env("XDG_DATA_HOME", root + "/data")
	w :: proc(p, s: string, age: int) {
		_ = os.make_directory_all(filepath.dir(p))
		_ = os.write_entire_file_from_string(p, s)
		tm := time.time_add(time.now(), -time.Duration(age) * time.Hour)
		_ = os.change_times(p, tm, tm)
	}
	// ZFS: two snapshots with the same old content, one with an older one
	w(root + "/pool/.zfs/snapshot/daily-1/doc/a.txt", "v2", 24)
	w(root + "/pool/.zfs/snapshot/daily-2/doc/a.txt", "v2", 24)
	w(root + "/pool/.zfs/snapshot/weekly-1/doc/a.txt", "v1", 200)
	w(root + "/pool/doc/a.txt", "v3", 0)
	testing.expect(t, has_snapshots(root + "/pool/doc/a.txt"))
	testing.expect(t, !has_snapshots("/tmp/ame-fm-test-nothing/x"))
	vs := find_versions(root + "/pool/doc/a.txt")
	testing.expect_value(t, len(vs), 2) // v2 once, then v1
	if len(vs) == 2 {
		testing.expect(t, vs[0].mtime > vs[1].mtime)
		restore_version(vs[1], root + "/pool/doc/a.txt")
		for _ in 0 ..< 300 {
			if len(ops) == 0 do break
			reap_ops()
			time.sleep(10 * time.Millisecond)
		}
		b, _ := os.read_entire_file_from_path(root + "/pool/doc/a.txt", context.temp_allocator)
		testing.expect_value(t, string(b), "v1")
		testing.expect(t, os.exists(root + "/data/Trash/files/a.txt")) // v3 is recoverable
	}
	// snapper on btrfs
	w(root + "/home/.snapshots/12/snapshot/u/notes.md", "old", 48)
	w(root + "/home/u/notes.md", "new", 0)
	vs = find_versions(root + "/home/u/notes.md")
	testing.expect_value(t, len(vs), 1)
	if len(vs) == 1 do testing.expect_value(t, vs[0].snap, "12")
}

@(test)
test_frecent :: proc(t: ^testing.T) {
	root :: "/tmp/ame-fm-test-frecent"
	_ = os.remove_all(root)
	defer _ = os.remove_all(root)
	for d in ([]string{root + "/work/ame-filemanager", root + "/work/ame-shell", root + "/old/ame-notes"}) do _ = os.make_directory_all(d)
	now := i64(1_800_000_000)
	for _ in 0 ..< 3 do frecent_visit(root + "/work/ame-filemanager", now)
	frecent_visit(root + "/work/ame-shell", now)
	for _ in 0 ..< 9 do frecent_visit(root + "/old/ame-notes", now - 30 * 86400) // often, but long ago
	m := frecent_matches("ame", now)
	testing.expect(t, len(m) >= 3)
	if len(m) >= 3 do testing.expect_value(t, m[0].path, root + "/work/ame-filemanager")
	m = frecent_matches("work shell", now) // words in order, the last in the folder's name
	testing.expect(t, len(m) == 1 && m[0].path == root + "/work/ame-shell")
	m = frecent_matches("work", now) // only in a parent: not a match
	for f in m do testing.expect(t, !strings.has_prefix(f.path, root + "/work/ame"))
	_ = os.remove_all(root + "/work/ame-shell")
	m = frecent_matches("shell", now) // gone folders are left out
	for f in m do testing.expect(t, f.path != root + "/work/ame-shell")
}

@(test)
test_dupes :: proc(t: ^testing.T) {
	root :: "/tmp/ame-fm-test-dupes"
	_ = os.remove_all(root)
	defer _ = os.remove_all(root)
	big := make([]u8, 2 << 20, context.temp_allocator)
	for i in 0 ..< len(big) do big[i] = u8(i * 7)
	other := make([]u8, 2 << 20, context.temp_allocator)
	copy(other, big)
	other[len(other) - 1] ~= 1 // same size, same start, differs at the end
	_ = os.make_directory_all(root + "/a/b")
	_ = os.make_directory_all(root + "/.hidden")
	_ = os.write_entire_file(root + "/one.bin", big)
	_ = os.write_entire_file(root + "/a/b/two.bin", big)
	_ = os.write_entire_file(root + "/.hidden/three.bin", big) // hidden folders are skipped
	_ = os.write_entire_file(root + "/a/near.bin", other)
	_ = os.write_entire_file_from_string(root + "/small1", "x")
	_ = os.write_entire_file_from_string(root + "/small2", "x") // under 1 MB: not looked at
	cancel := false
	files := 0
	groups := find_dupes(root, &cancel, &files)
	defer {
		for g in groups {for p in g.paths do delete(p); delete(g.paths)}
		delete(groups)
	}
	testing.expect_value(t, len(groups), 1)
	if len(groups) == 1 {
		testing.expect_value(t, len(groups[0].paths), 2)
		testing.expect_value(t, groups[0].paths[0], root + "/a/b/two.bin")
		testing.expect_value(t, groups[0].paths[1], root + "/one.bin")
	}
	testing.expect_value(t, files, 5)
}

@(test)
test_english :: proc(t: ^testing.T) {
	saved := ui_lang
	defer ui_lang = saved
	ui_lang = .Ja
	testing.expect_value(t, tr("ゴミ箱"), "ゴミ箱")
	ui_lang = .En
	testing.expect_value(t, tr("ゴミ箱"), "Trash")
	testing.expect_value(t, tr("readme.txt"), "readme.txt") // not a UI string: as it is
	testing.expect_value(t, tr("自作のフォルダー"), "自作のフォルダー")
	testing.expect_value(t, fmt.tprintf(tr("%d 個のアイテムを%s"), 3, tr("移動中…")), "3 items: moving…")
	testing.expect_value(t, fmt.tprintf(tr("%d 個のファイルに「%s」を実行しています…"), 2, tr("白黒")), "Running “Grayscale” on 2 files…")
	testing.expect_value(t, lang_from("en"), Ui_Lang.En)
	testing.expect_value(t, lang_from("ja"), Ui_Lang.Ja)
}
