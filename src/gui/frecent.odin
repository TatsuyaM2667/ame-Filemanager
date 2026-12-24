package main

// Frequently used folders (like zoxide): each visit counts, recent visits count more.
// Ctrl+L, a few letters of a folder's name, Enter → the best match; the command palette
// lists them too. Kept in ~/.config/ame-filemanager/frecent (path \t visits \t last visit).

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"

@(private = "file")
Visit :: struct {
	count: f64,
	last:  i64, // unix seconds
}
@(private = "file") visits: map[string]Visit
@(private = "file") visits_changed: bool

@(private = "file")
frecent_file :: proc() -> string {
	p, _ := filepath.join({app_config_dir(), "frecent"}, context.temp_allocator)
	return p
}

// The map lives on the heap whatever context.allocator is (it outlives everything).
@(private = "file")
visits_init :: proc() {
	if visits == nil do visits = make(map[string]Visit, runtime.heap_allocator())
}

frecent_load :: proc() {
	visits_init()
	data, err := os.read_entire_file_from_path(frecent_file(), context.temp_allocator)
	if err != nil do return
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		parts := strings.split(line, "\t", context.temp_allocator)
		if len(parts) != 3 || !filepath.is_abs(parts[0]) do continue
		c, _ := strconv.parse_f64(parts[1])
		l, _ := strconv.parse_i64(parts[2])
		visits[strings.clone(parts[0], runtime.heap_allocator())] = {c, l}
	}
}

frecent_save :: proc() {
	if !visits_changed do return
	b := strings.builder_make(context.temp_allocator)
	for p, v in visits do fmt.sbprintf(&b, "%s\t%.2f\t%d\n", p, v.count, v.last)
	if write_config(frecent_file(), strings.to_string(b)) do visits_changed = false
}

// A folder was opened (real folders only: not archives, tags, the trash…).
frecent_visit :: proc(path: string, now: i64) {
	if !filepath.is_abs(path) || strings.contains_any(path, "\t\n") do return
	visits_init()
	if v, ok := &visits[path]; ok {
		v.count += 1
		v.last = now
	} else do visits[strings.clone(path, runtime.heap_allocator())] = {1, now}
	visits_changed = true
	// like zoxide: when the total gets large, everything ages and the forgotten go
	total: f64
	for _, v in visits do total += v.count
	if total > 2000 {
		gone := make([dynamic]string, context.temp_allocator)
		for p, &v in visits {
			v.count *= 0.9
			if v.count < 1 do append(&gone, p)
		}
		for p in gone {
			k, _ := delete_key(&visits, p)
			delete(k, runtime.heap_allocator())
		}
	}
}

@(private = "file")
frecency :: proc(v: Visit, now: i64) -> f64 {
	age := now - v.last
	switch {
	case age < 3600:     return v.count * 4
	case age < 86400:    return v.count * 2
	case age < 7 * 86400: return v.count * 0.5
	}
	return v.count * 0.25
}

Frecent :: struct {
	path:  string,
	score: f64,
}

// Folders matching the words of q (in order, the last one in the folder's own name),
// best first. Folders that are gone are left out.
frecent_matches :: proc(q: string, now: i64, limit := 8) -> [dynamic]Frecent {
	out := make([dynamic]Frecent, context.temp_allocator)
	words := strings.fields(strings.to_lower(q, context.temp_allocator), context.temp_allocator)
	if len(words) == 0 do return out
	outer: for p, v in visits {
		lp := strings.to_lower(p, context.temp_allocator)
		at := 0
		for wd in words {
			i := strings.index(lp[at:], wd)
			if i < 0 do continue outer
			at += i + len(wd)
		}
		if !strings.contains(strings.to_lower(filepath.base(p), context.temp_allocator), words[len(words) - 1]) do continue
		append(&out, Frecent{p, frecency(v, now)})
	}
	slice.sort_by(out[:], proc(a, b: Frecent) -> bool {return a.score > b.score})
	kept := 0
	for f in out {
		if kept == limit do break
		if !os.is_dir(f.path) do continue
		out[kept] = f
		kept += 1
	}
	resize(&out, kept)
	return out
}

// /home/me/x → ~/x
tilde_path :: proc(p: string) -> string {
	if app.home != "" && strings.has_prefix(p, app.home) && (len(p) == len(app.home) || p[len(app.home)] == '/') {
		return strings.concatenate({"~", p[len(app.home):]}, context.temp_allocator)
	}
	return p
}
