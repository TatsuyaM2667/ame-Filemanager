package main

// Duplicate files (storage page): files of 1 MB or more under home with exactly the same
// content. Found in the background: same size → same first 64 KB → same whole content
// (xxh3), so most files are never read. Shown by the space the extra copies waste; a click
// opens the folder with the file selected (deleting stays a deliberate step).

import "base:runtime"
import "core:hash/xxhash"
import "core:mem/virtual"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:thread"

DUP_MIN :: 1 << 20

Dup_Group :: struct {
	size:  i64,
	paths: []string,
}

@(private = "file") dup: struct {
	mu:       sync.Mutex,
	groups:   [dynamic]Dup_Group, // heap; replaced whole when a search ends
	running:  bool, // atomic
	cancel:   bool, // atomic
	files:    int, // looked at so far (atomic)
	gen:      int, // bumped when something changed (atomic)
	searched: bool,
	th:       ^thread.Thread,
}

dupes_running :: proc() -> bool {return sync.atomic_load(&dup.running)}
dupes_searched :: proc() -> bool {return dup.searched}
dupes_files :: proc() -> int {return sync.atomic_load(&dup.files)}
dupes_gen :: proc() -> int {return sync.atomic_load(&dup.gen)}

dupes_start :: proc(root: string) {
	if dupes_running() do return
	if dup.th != nil {thread.join(dup.th); thread.destroy(dup.th)}
	sync.atomic_store(&dup.running, true)
	sync.atomic_store(&dup.cancel, false)
	sync.atomic_store(&dup.files, 0)
	dup.searched = true
	dup.th = thread.create_and_start_with_poly_data(strings.clone(root, runtime.heap_allocator()), dupes_worker)
}

dupes_stop :: proc() {sync.atomic_store(&dup.cancel, true)}

// The groups, under the lock (call dupes_unlock after reading).
dupes_lock :: proc() -> []Dup_Group {
	sync.mutex_lock(&dup.mu)
	return dup.groups[:]
}
dupes_unlock :: proc() {sync.mutex_unlock(&dup.mu)}

@(private = "file")
dupes_worker :: proc(root: string) {
	context.allocator = runtime.heap_allocator()
	defer delete(root)
	groups := find_dupes(root, &dup.cancel, &dup.files)
	sync.mutex_lock(&dup.mu)
	for g in dup.groups {
		for p in g.paths do delete(p)
		delete(g.paths)
	}
	delete(dup.groups)
	dup.groups = groups
	sync.mutex_unlock(&dup.mu)
	sync.atomic_store(&dup.running, false)
	sync.atomic_add(&dup.gen, 1)
	wake()
}

// The duplicate groups under root, most wasted space first (at most 50; heap).
find_dupes :: proc(root: string, cancel: ^bool, files: ^int) -> [dynamic]Dup_Group {
	File :: struct {
		path: string,
		size: i64,
	}
	// what is kept (the candidates, the folders still to read) vs. each folder's listing,
	// which is dropped right after: memory stays small even for a huge home
	all := make([dynamic]File)
	stack := make([dynamic]string)
	defer {
		for f in all do delete(f.path)
		delete(all)
		for d in stack do delete(d)
		delete(stack)
	}
	scratch: virtual.Arena
	_ = virtual.arena_init_growing(&scratch)
	defer virtual.arena_destroy(&scratch)
	tmp := virtual.arena_allocator(&scratch)
	append(&stack, strings.clone(root))
	for len(stack) > 0 && !sync.atomic_load(cancel) {
		dir := pop(&stack)
		infos, err := os.read_all_directory_by_path(dir, tmp)
		delete(dir)
		if err == nil do for fi in infos {
			if strings.has_prefix(fi.name, ".") do continue // caches, configs, trash: not what people mean
			#partial switch fi.type {
			case .Directory: append(&stack, strings.clone(fi.fullpath))
			case .Regular:
				sync.atomic_add(files, 1)
				if fi.size >= DUP_MIN do append(&all, File{strings.clone(fi.fullpath), fi.size})
			}
		}
		free_all(tmp)
	}
	slice.sort_by(all[:], proc(a, b: File) -> bool {return a.size < b.size})
	out := make([dynamic]Dup_Group)
	buf := make([]u8, 64 << 10, context.temp_allocator)
	for i := 0; i < len(all) && !sync.atomic_load(cancel); {
		j := i
		for j < len(all) && all[j].size == all[i].size do j += 1
		if j - i >= 2 {
			// same size: compare the start, then (only for those still equal) everything
			Key :: struct {head, full: u64}
			by := make(map[Key][dynamic]string, context.temp_allocator)
			heads := make(map[u64]int, context.temp_allocator)
			hs := make([]u64, j - i, context.temp_allocator)
			for k in i ..< j {
				hs[k - i] = hash_file(all[k].path, buf, true)
				heads[hs[k - i]] += 1
			}
			for k in i ..< j {
				h := hs[k - i]
				if h == 0 || heads[h] < 2 do continue
				key := Key{h, hash_file(all[k].path, buf, false) if all[k].size > i64(len(buf)) else h}
				if key.full == 0 do continue
				if key not_in by do by[key] = make([dynamic]string, context.temp_allocator)
				append(&by[key], all[k].path)
			}
			for _, paths in by {
				if len(paths) < 2 do continue
				g := Dup_Group{all[i].size, make([]string, len(paths))}
				for p, n in paths do g.paths[n] = strings.clone(p)
				slice.sort(g.paths)
				append(&out, g)
			}
		}
		i = j
	}
	slice.sort_by(out[:], proc(a, b: Dup_Group) -> bool {return a.size * i64(len(a.paths) - 1) > b.size * i64(len(b.paths) - 1)})
	for len(out) > 50 {
		g := pop(&out)
		for p in g.paths do delete(p)
		delete(g.paths)
	}
	return out
}

// xxh3 of the first len(buf) bytes (head) or of the whole file; 0 if it can't be read.
@(private = "file")
hash_file :: proc(path: string, buf: []u8, head: bool) -> u64 {
	f, err := os.open(path)
	if err != nil do return 0
	defer os.close(f)
	if head {
		n, _ := os.read_full(f, buf)
		if n <= 0 do return 0
		return u64(xxhash.XXH3_64(buf[:n])) | 1 // never 0
	}
	state, serr := xxhash.XXH3_create_state(context.temp_allocator)
	if serr != nil do return 0
	xxhash.XXH3_64_reset(state)
	for {
		n, rerr := os.read(f, buf)
		if n > 0 do xxhash.XXH3_64_update(state, buf[:n])
		if n <= 0 || rerr != nil do break
	}
	return u64(xxhash.XXH3_64_digest(state)) | 1
}

// Storage page section; returns the y below it.
draw_dupes :: proc(x, y, w: f32) -> f32 {
	y := y
	running := dupes_running()
	if !dup.searched || running {
		row := Rect{x, y, w, px(46)}
		note := "ホーム以下の 1 MB 以上のファイルで、中身がまったく同じものを探します（隠しフォルダーは除く）"
		if running {
			note = strings.concatenate({"調べています… ", itoa_tmp(dupes_files()), " 個"}, context.temp_allocator)
			redraw_in(250, row)
		}
		text(x + px(10), baseline(row, fs(12)), ellipsize(note, fs(12), w - px(150)), fs(12), DIM)
		btn := Rect{x + w - px(130), row.y + (row.h - px(28)) / 2, px(120), px(28)}
		if running {
			if text_button(btn, "中止") do dupes_stop()
		} else if text_button(btn, "探す", 1) do dupes_start(app.home)
		return y + px(56)
	}
	groups := dupes_lock()
	defer dupes_unlock()
	if len(groups) == 0 {
		text(x + px(10), y + px(20), "重複は見つかりませんでした", fs(13), DIM)
		btn := Rect{x + w - px(130), y, px(120), px(28)}
		if text_button(btn, "もう一度") do dupes_start(app.home)
		return y + px(48)
	}
	for g in groups {
		head := Rect{x, y, w, px(30)}
		text(x + px(10), baseline(head, fs(14)), strings.concatenate({filepath.base(g.paths[0]), "  ×", itoa_tmp(len(g.paths))}, context.temp_allocator), fs(14), FG, true)
		waste := strings.concatenate({"余分 ", format_size(g.size * i64(len(g.paths) - 1))}, context.temp_allocator)
		text(x + w - px(16) - f32(text_width(waste, fs(13))), baseline(head, fs(13)), waste, fs(13), FG)
		y += px(30)
		for p in g.paths {
			row := Rect{x + px(20), y, w - px(20), px(24)}
			if hovering(row) do rrect(row, px(6), HOVER)
			text(row.x + px(8), baseline(row, fs(12)), ellipsize(tilde_path(p), fs(12), row.w - px(16)), fs(12), DIM)
			if clicked(row) do push(.Reveal, 0, strings.clone(p, context.temp_allocator))
			y += px(24)
		}
		y += px(8)
	}
	return y + px(8)
}
