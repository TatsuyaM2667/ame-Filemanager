package main

// Background copy/move with progress + cancel, and undo (Ctrl+Z) for file operations.

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:thread"
import "core:time"
import gf "../core"

Op :: struct {
	move:     bool,
	pairs:    [dynamic][2]string, // src, dst (absolute, heap)
	hows:     [dynamic]Conflict_Act, // per pair: what to do with an existing dst
	cleanup:  string, // a temporary folder to remove when done (archive extraction)
	prog:     gf.Progress,
	finished: bool, // set by the worker (atomic)
	failed:   int,
	last_err: gf.OperationStatus,
	th:       ^thread.Thread,
	t0:       f32, // for the panel's slide-in
	queued:   bool, // waiting for an earlier big copy onto the same disk (atomic)
	sized:    bool, // its size is known (atomic)
	big:      bool, // and it is big enough to queue (atomic)
	dev:      u64,
}

// Big copies onto one disk run one after another (side by side they only make the disk
// seek between them); small ones never wait. The line is in the order the copies started.
@(private = "file") QUEUE_MIN :: 64 << 20
@(private = "file") disk_line: [dynamic]^Op
@(private = "file") disk_mu: sync.Mutex

@(private = "file")
join_disk_line :: proc(op: ^Op) {
	st: posix.stat_t
	if len(op.pairs) > 0 && posix.stat(strings.clone_to_cstring(filepath.dir(op.pairs[0][1]), context.temp_allocator), &st) == .OK {
		op.dev = u64(st.st_dev)
	}
	sync.mutex_lock(&disk_mu)
	if disk_line == nil do disk_line = make([dynamic]^Op, runtime.heap_allocator()) // shared with the workers
	append(&disk_line, op)
	sync.mutex_unlock(&disk_mu)
}

// Waits until no earlier copy to the same disk is big (or still being sized);
// false: cancelled meanwhile.
@(private = "file")
wait_for_disk :: proc(op: ^Op) -> bool {
	for {
		ahead := false
		sync.mutex_lock(&disk_mu)
		for o in disk_line {
			if o == op do break
			if o.dev == op.dev && (sync.atomic_load(&o.big) || !sync.atomic_load(&o.sized)) {ahead = true; break}
		}
		sync.mutex_unlock(&disk_mu)
		sync.atomic_store(&op.queued, ahead)
		if !ahead do return true
		if sync.atomic_load(&op.prog.cancel) do return false
		time.sleep(200 * time.Millisecond)
	}
}

@(private = "file")
leave_disk_line :: proc(op: ^Op) {
	sync.mutex_lock(&disk_mu)
	defer sync.mutex_unlock(&disk_mu)
	for o, i in disk_line do if o == op {
		ordered_remove(&disk_line, i)
		return
	}
}

ops: [dynamic]^Op

// What to do when the destination already has an item of the same name.
Conflict_Act :: enum u8 {
	None, // no conflict
	Replace, // the existing item goes to the trash, then the copy is made
	Skip,
	Merge, // folder into folder: contents are combined (same-name files are replaced)
	Rename, // the copy gets another name
	Ask, // still to be answered in the dialog
}

Plan_Item :: struct {
	src, dst:         string, // heap
	how:              Conflict_Act,
	src_dir, dst_dir: bool,
}

// The operation waiting for answers in the conflict dialog.
cf: struct {
	items:   [dynamic]Plan_Item,
	dir:     string,
	move:    bool,
	cleanup: string,
	k:       int, // the item being asked about
	all:     bool, // 以降すべてに適用
	rename:  bool, // the name field is open
}

// Plans copying/moving srcs into dir. Same names ask first (conflict dialog);
// a copy into its own folder gets a "(コピー)" name like everywhere else.
// cleanup: a folder of ours to delete after the operation (or if it is cancelled).
start_op :: proc(srcs: []string, dir: string, move: bool, cleanup := "") {
	items := make([dynamic]Plan_Item)
	asks := 0
	for src in srcs {
		if move && filepath.dir(src) == dir do continue
		if strings.has_prefix(dir, src) && (len(dir) == len(src) || dir[len(src)] == '/') {
			toastf(tr("フォルダーをそれ自身の中には入れられません"))
			continue
		}
		dst, _ := filepath.join({dir, filepath.base(src)}, context.temp_allocator)
		it := Plan_Item{src_dir = os.is_dir(src)}
		if os.exists(dst) {
			if !move && filepath.dir(src) == dir {
				dst = unique_dest(dir, filepath.base(src)) // duplicate in place
			} else {
				it.how, it.dst_dir = .Ask, os.is_dir(dst)
				asks += 1
			}
		}
		it.src, it.dst = strings.clone(src), strings.clone(dst)
		append(&items, it)
	}
	if asks == 0 {
		launch_op(items, move, cleanup)
		return
	}
	conflict_free()
	cf.items, cf.dir, cf.move, cf.cleanup = items, strings.clone(dir), move, strings.clone(cleanup)
	cf.k, cf.all, cf.rename = -1, false, false
	conflict_next()
}

@(private = "file")
launch_op :: proc(items: [dynamic]Plan_Item, move: bool, cleanup: string) {
	op := new(Op)
	op.move = move
	op.t0 = now_s()
	op.cleanup = strings.clone(cleanup)
	for it in items {
		if it.how == .Skip || it.how == .Ask {
			delete(it.src)
			delete(it.dst)
			continue
		}
		append(&op.pairs, [2]string{it.src, it.dst})
		append(&op.hows, it.how)
	}
	delete(items)
	if len(op.pairs) == 0 {
		if op.cleanup != "" do os.remove_all(op.cleanup)
		free_op(op)
		return
	}
	join_disk_line(op)
	op.th = thread.create_and_start_with_poly_data(op, op_worker)
	append(&ops, op)
}

// Whether an answer can be applied to this item ("merge" needs two folders).
conflict_fits :: proc(how: Conflict_Act, it: Plan_Item) -> bool {
	return how != .Merge || (it.src_dir && it.dst_dir)
}

// Moves to the next unanswered item; answers it right away when "apply to all" fits.
@(private = "file")
conflict_next :: proc() {
	prev := cf.items[cf.k].how if cf.k >= 0 else Conflict_Act.None
	for i in cf.k + 1 ..< len(cf.items) {
		it := &cf.items[i]
		if it.how != .Ask do continue
		if cf.all && conflict_fits(prev, it^) {
			it.how = prev
			if prev == .Rename do it.dst = replace_str(it.dst, unique_dest(cf.dir, filepath.base(it.src)))
			continue
		}
		cf.k, cf.rename = i, false
		app.dialog = .Conflict
		app.edit_focus = .None
		return
	}
	// all answered
	app.dialog = .None
	items := cf.items
	cf.items = nil
	launch_op(items, cf.move, cf.cleanup)
	conflict_free()
}

@(private = "file")
replace_str :: proc(old, new: string) -> string {
	delete(old)
	return strings.clone(new)
}

@(private = "file")
conflict_free :: proc() {
	for it in cf.items {
		delete(it.src)
		delete(it.dst)
	}
	delete(cf.items)
	delete(cf.dir)
	delete(cf.cleanup)
	cf.items, cf.dir, cf.cleanup = nil, "", ""
}

conflict_renaming :: proc() -> bool {return app.dialog == .Conflict && cf.rename}

// The user's answer for the current item.
conflict_answer :: proc(how: Conflict_Act) {
	if cf.k < 0 || cf.k >= len(cf.items) do return
	it := &cf.items[cf.k]
	if !conflict_fits(how, it^) do return
	if how == .Rename {
		if !cf.rename { // first click: show the name field with a free name
			cf.rename = true
			edit_set(&app.dlg_edit, filepath.base(unique_dest(cf.dir, filepath.base(it.src))))
			app.dlg_edit.anchor = 0
			app.edit_focus = .Dialog
			return
		}
		name := strings.trim_space(edit_str(&app.dlg_edit))
		if conflict_name_problem(name) != "" do return
		dst, _ := filepath.join({cf.dir, name}, context.temp_allocator)
		it.dst = replace_str(it.dst, dst)
	}
	it.how = how
	app.edit_focus = .None
	conflict_next()
}

conflict_name_problem :: proc(name: string) -> string {
	if name == "" do return " "
	if strings.contains_rune(name, '/') || name == "." || name == ".." do return "その名前は使えません"
	p, _ := filepath.join({cf.dir, name}, context.temp_allocator)
	if os.exists(p) do return "同じ名前のアイテムが既にあります"
	for it, i in cf.items do if i != cf.k && it.how != .Skip && it.dst == p do return "同じ名前のアイテムが既にあります"
	return ""
}

conflict_cancel :: proc() {
	if cf.rename { // back from the name field to the choices
		cf.rename = false
		app.edit_focus = .None
		app.dialog = .Conflict
		return
	}
	if cf.cleanup != "" do os.remove_all(cf.cleanup)
	conflict_free()
	app.dialog = .None
}

// Keys in the conflict dialog: R replace, S skip, M merge, N rename, A apply to all (Enter = replace).
conflict_key :: proc(key: u32) -> bool {
	if cf.rename do return false // typing the new name
	switch key {
	case 'r': conflict_answer(.Replace)
	case 's': conflict_answer(.Skip)
	case 'm': conflict_answer(.Merge)
	case 'n': conflict_answer(.Rename)
	case 'a': cf.all = !cf.all
	case:     return false
	}
	return true
}

draw_conflict :: proc(W, H: f32) {
	if cf.k < 0 || cf.k >= len(cf.items) do return
	it := cf.items[cf.k]
	p := progress(app.dlg_t0, 0.22)
	fill({0, 0, W, H}, hex(0x000000, u8(90 * p)))
	draw_alpha = u32(p * 255)
	defer draw_alpha = 255
	left := 0
	for x, i in cf.items do if i > cf.k && x.how == .Ask do left += 1
	w := min(px(500), W - px(32))
	h := px(250) if left > 0 || cf.rename else px(214)
	r := Rect{(W - w) / 2, (H - h) / 2 + (1 - p) * px(24), w, h}
	rrect(r, px(14), POP_BG)
	rrect(r, px(14), LINE, px(1))
	title := ellipsize(fmt.tprintf(tr("「%s」は既にあります"), filepath.base(it.dst)), fs(16), r.w - px(40), true)
	tw := f32(text_width(title, fs(16), true))
	text(r.x + (r.w - tw) / 2, r.y + px(38), title, fs(16), FG, true)
	describe :: proc(path: string) -> string {
		fi, err := os.stat(path, context.temp_allocator)
		if err != nil do return "—"
		when_ := format_time(fi.modification_time._nsec / 1_000_000_000)
		if fi.type == .Directory do return fmt.tprintf(tr("フォルダー・%s"), when_)
		return fmt.tprintf(tr("%s・%s"), format_size(fi.size), when_)
	}
	y := r.y + px(70)
	bw2 := (r.w - px(24 * 2 + 12)) / 2
	by := r.y + r.h - px(24 + 36)
	if cf.rename {
		text(r.x + px(24), y, "新しい名前:", fs(13), DIM)
		er := Rect{r.x + px(24), y + px(12), r.w - px(48), px(36)}
		draw_edit(&app.dlg_edit, er, true)
		pr := conflict_name_problem(strings.trim_space(edit_str(&app.dlg_edit)))
		if pr != "" && pr != " " do text(er.x, er.y + er.h + px(22), pr, fs(13), DANGER)
		if text_button({r.x + px(24), by, bw2, px(36)}, "戻る") do push(.Dialog_Cancel)
		if text_button({r.x + px(36) + bw2, by, bw2, px(36)}, "この名前で移動" if cf.move else "この名前でコピー", 1 if pr == "" else 0) do conflict_answer(.Rename)
		return
	}
	text(r.x + px(24), y, strings.concatenate({tr("今ある: "), describe(it.dst)}, context.temp_allocator), fs(13), DIM)
	text(r.x + px(24), y + px(22), strings.concatenate({tr("移動元: " if cf.move else "コピー元: "), describe(it.src)}, context.temp_allocator), fs(13), DIM)
	if left > 0 {
		cb := Rect{r.x + px(24), y + px(38), r.w - px(48), px(30)}
		box := Rect{cb.x, cb.y + px(7), px(16), px(16)}
		rrect(box, px(4), ACCENT if cf.all else tint(30))
		if cf.all do glyph_center(box, 0xf00c, fs(10), ON_ACCENT) // check mark
		text(box.x + px(24), baseline(cb, fs(13)), fmt.tprintf(tr("以降すべてに適用（残り %d 件）"), left), fs(13), FG)
		if clicked(cb) do cf.all = !cf.all
	}
	both_dirs := it.src_dir && it.dst_dir
	labels := [4]string{"スキップ", "名前を変える", "統合", "置き換え"}
	acts := [4]Conflict_Act{.Skip, .Rename, .Merge, .Replace}
	n := 4 if both_dirs else 3
	gap := px(8)
	bw := (r.w - px(48) - gap * f32(n - 1)) / f32(n)
	x := r.x + px(24)
	for i in 0 ..< 4 {
		if acts[i] == .Merge && !both_dirs do continue
		style := 2 if acts[i] == .Replace else (1 if acts[i] == .Merge else 0)
		if text_button({x, by, bw, px(36)}, labels[i], style) do conflict_answer(acts[i])
		x += bw + gap
	}
}

@(private = "file")
op_worker :: proc(op: ^Op) {
	// moves within a filesystem are instant renames; everything else is streamed.
	// Not in the temp allocator: it is freed (and zeroed) after each item below.
	todo := make([dynamic]int)
	defer delete(todo)
	fail :: proc(op: ^Op, st: gf.OperationStatus) {
		op.failed += 1
		op.last_err = st
	}
	for pr, i in op.pairs {
		how := op.hows[i]
		if how == .Replace {
			// the existing item goes to the trash (recoverable); never when it holds the source
			if strings.has_prefix(pr[0], strings.concatenate({pr[1], "/"}, context.temp_allocator)) {
				fail(op, .ErrorInvalidPath)
				continue
			}
			if st := gf.trash_path(pr[1]); st != .Success {
				fail(op, st)
				continue
			}
		}
		if op.move && how != .Merge {
			err := os.rename(pr[0], pr[1])
			if err == nil do continue
			if !gf.is_cross_device(err) { // permissions, bad path…: report, don't copy + delete
				fail(op, gf.status_of(err))
				continue
			}
		}
		append(&todo, i)
	}
	total: i64
	for i in todo do total += gf.tree_size(op.pairs[i][0], &op.prog)
	sync.atomic_store(&op.prog.total, total)
	if total >= QUEUE_MIN do sync.atomic_store(&op.big, true)
	sync.atomic_store(&op.sized, true)
	if sync.atomic_load(&op.big) {
		if !wait_for_disk(op) {
			fail(op, .Cancelled)
			clear(&todo)
		}
		wake() // the panel shows it running
	}
	for i in todo {
		pr := op.pairs[i]
		st := merge_tree(pr[0], pr[1], &op.prog) if op.hows[i] == .Merge else gf.copy_tree(pr[0], pr[1], &op.prog)
		if st == .Success && op.move do st = gf.delete_path(pr[0])
		if st != .Success {
			fail(op, st)
			if st == .Cancelled do break
		}
		free_all(context.temp_allocator)
	}
	leave_disk_line(op)
	sync.atomic_store(&op.finished, true)
	wake()
}

// Copies src into an existing folder dst: folders are combined, a file of the same
// name is moved to the trash first (so nothing is lost for good).
merge_tree :: proc(src, dst: string, p: ^gf.Progress) -> gf.OperationStatus {
	if sync.atomic_load(&p.cancel) do return .Cancelled
	if !os.exists(dst) do return gf.copy_tree(src, dst, p)
	if os.is_dir(src) && os.is_dir(dst) {
		infos, err := os.read_all_directory_by_path(src, context.temp_allocator)
		if err != nil do return gf.status_of(err)
		for fi in infos {
			d, _ := filepath.join({dst, fi.name}, context.temp_allocator)
			if st := merge_tree(fi.fullpath, d, p); st != .Success do return st
		}
		return .Success
	}
	if st := gf.trash_path(dst); st != .Success do return st
	return gf.copy_tree(src, dst, p)
}

@(private = "file")
free_op :: proc(op: ^Op) {
	for pr in op.pairs {
		delete(pr[0])
		delete(pr[1])
	}
	delete(op.pairs)
	delete(op.hows)
	delete(op.cleanup)
	free(op)
}

// Collects finished operations; returns true if any finished.
reap_ops :: proc() -> bool {
	done := false
	for i := len(ops) - 1; i >= 0; i -= 1 {
		op := ops[i]
		if !sync.atomic_load(&op.finished) do continue
		thread.join(op.th)
		thread.destroy(op.th)
		ok := make([dynamic][2]string, context.temp_allocator)
		undoable := make([dynamic][2]string, context.temp_allocator)
		for pr, k in op.pairs do if os.exists(pr[1]) {
			append(&ok, pr)
			if op.hows[k] != .Merge do append(&undoable, pr) // undoing a merge would take the old contents too
		}
		if op.cleanup != "" do os.remove_all(op.cleanup)
		if op.last_err == .Cancelled {
			toastf(tr("キャンセルしました"))
		} else if op.failed > 0 {
			toastf(tr("%d 個のアイテムを移動できませんでした: %s") if op.move else tr("%d 個のアイテムをコピーできませんでした: %s"), op.failed, status_text(op.last_err))
		} else if len(ok) > 0 {
			toast_undo(fmt_items(len(ok), "移動しました" if op.move else "コピーしました"))
		}
		if len(undoable) > 0 do push_undo(.Move if op.move else .Copy, undoable[:])
		if op.move do for pr in ok do tags_moved(pr[0], pr[1])
		free_op(op)
		ordered_remove(&ops, i)
		done = true
	}
	return done
}

fmt_items :: proc(n: int, verb: string) -> string {
	return fmt.tprintf(tr("%d 個のアイテムを%s"), n, tr(verb))
}

itoa_tmp :: proc(n: int) -> string {
	buf: [24]u8
	i := len(buf)
	v := n
	for {
		i -= 1
		buf[i] = u8('0' + v % 10)
		v /= 10
		if v == 0 do break
	}
	return strings.clone(string(buf[i:]), context.temp_allocator)
}

// Operations panel (bottom-right), like GNOME's file operations popover.
draw_ops :: proc(W, H: f32) -> f32 {
	if len(ops) == 0 do return 0
	w := min(px(360), W - px(32))
	h := px(64)
	y := H - px(16)
	for op, k in ops {
		p := progress(op.t0, 0.25)
		r := Rect{W - w - px(16) + (1 - p) * px(40), y - h, w, h}
		draw_alpha = u32(p * 255)
		rrect(r, px(12), POP_BG)
		rrect(r, px(12), LINE, px(1))
		total := sync.atomic_load(&op.prog.total)
		done := sync.atomic_load(&op.prog.done)
		frac := f32(done) / f32(total) if total > 0 else 0
		paused := sync.atomic_load(&op.prog.paused)
		label := fmt_items(len(op.pairs), "移動中…" if op.move else "コピー中…")
		if sync.atomic_load(&op.queued) do label = "待機中: 同じディスクへの前のコピーが先"
		else if paused do label = fmt_items(len(op.pairs), "一時停止中")
		text(r.x + px(14), r.y + px(24), label, fs(13), FG, true)
		info := strings.concatenate({format_size(done), " / ", format_size(total)}, context.temp_allocator) if total > 0 else "準備中…"
		iw := f32(text_width(info, fs(11)))
		text(r.x + r.w - px(80) - iw, r.y + px(24), info, fs(11), DIM)
		bar := Rect{r.x + px(14), r.y + px(38), r.w - px(96), px(6)}
		rrect(bar, px(3), tint(26))
		if total > 0 do rrect({bar.x, bar.y, max(bar.w * frac, px(6)), bar.h}, px(3), ACCENT)
		else {
			// indeterminate shimmer while sizing
			x := bar.x + (bar.w - px(60)) * (0.5 + 0.5 * f32(sin_fast(app.now * 3)))
			rrect({x, bar.y, px(60), bar.h}, px(3), ACCENT)
		}
		cb := Rect{r.x + r.w - px(42), r.y + (r.h - px(30)) / 2, px(30), px(30)}
		if hovering(cb) do rrect(cb, px(15), HOVER)
		glyph_center(cb, I_CLOSE, fs(12), FG)
		if clicked(cb) do sync.atomic_store(&op.prog.cancel, true)
		pb := Rect{cb.x - px(32), cb.y, cb.w, cb.h}
		if hovering(pb) do rrect(pb, px(15), HOVER)
		glyph_center(pb, I_PLAY if paused else I_PAUSE, fs(11), FG)
		if clicked(pb) do sync.atomic_store(&op.prog.paused, !paused)
		draw_alpha = 255
		redraw_in(50 if total == 0 else 125, r) // the bar moves on its own: 8 updates/s (the shimmer 20)
		y -= h + px(8)
		_ = k
	}
	return H - y
}

@(private = "file")
sin_fast :: proc(x: f32) -> f32 {
	// cheap sine for the shimmer (no need for precision)
	t := x - 6.2831853 * f32(int(x / 6.2831853))
	if t > 3.1415927 do t -= 6.2831853
	return 1.27323954 * t - 0.405284735 * t * abs(t)
}

// ---------------------------------------------------------------------------
// Undo

Undo_Kind :: enum {
	Trash, Rename, Move, Copy, Mkdir,
}

Undo :: struct {
	kind:  Undo_Kind,
	pairs: [dynamic][2]string, // Trash: original path, trash name; Rename/Move: old, new; Copy/Mkdir: -, created path
}

undo_stack: [dynamic]Undo

push_undo :: proc(kind: Undo_Kind, pairs: [][2]string) {
	u := Undo{kind = kind}
	for pr in pairs do append(&u.pairs, [2]string{strings.clone(pr[0]), strings.clone(pr[1])})
	if len(undo_stack) >= 30 {
		free_undo(undo_stack[0])
		ordered_remove(&undo_stack, 0)
	}
	append(&undo_stack, u)
}

@(private = "file")
free_undo :: proc(u: Undo) {
	for pr in u.pairs {
		delete(pr[0])
		delete(pr[1])
	}
	delete(u.pairs)
}

// Toast with a 元に戻す button.
toast_undo :: proc(msg: string) {
	toastf("%s", msg)
	app.toast_undo = true
}

do_undo :: proc() {
	if len(undo_stack) == 0 {
		toastf(tr("元に戻せる操作はありません"))
		return
	}
	u := pop(&undo_stack)
	defer free_undo(u)
	failed := 0
	#reverse for pr in u.pairs {
		switch u.kind {
		case .Trash:
			if gf.restore_from_trash(pr[1]) != .Success do failed += 1
		case .Rename:
			if os.exists(pr[0]) || gf.rename_path(pr[1], pr[0]) != .Success do failed += 1
			else do tags_moved(pr[1], pr[0])
		case .Move:
			// back to where it came from; cross-device moves go through a background op
			if os.exists(pr[0]) {
				failed += 1
			} else if os.rename(pr[1], pr[0]) != nil {
				start_op({pr[1]}, filepath.dir(pr[0]), true)
			} else do tags_moved(pr[1], pr[0])
		case .Copy:
			if gf.trash_path(pr[1]) != .Success do failed += 1 // to the trash, not gone forever
		case .Mkdir:
			if !remove_if_empty(pr[1]) do failed += 1
		}
	}
	reload()
	if failed > 0 do toastf(tr("%d 個は元に戻せませんでした"), failed)
	else do toastf(tr("元に戻しました"))
}

// Undo of "new folder / new file": removes it only while still empty, never anything written into.
remove_if_empty :: proc(path: string) -> bool {
	fi, err := os.stat(path, context.temp_allocator)
	if err != nil || (fi.type != .Directory && fi.size > 0) do return false
	return os.remove(path) == nil // a folder only goes when empty
}
