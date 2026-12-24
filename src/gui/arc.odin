package main

// Archives open like folders: "arc:/path/to/file.zip/inner/dir" lists what is inside
// (bsdtar -tv, cached per archive). Opening a file extracts just that one into a temporary
// folder; 取り出す extracts the selection next to the archive, through the same
// copy/move operation as a paste (so same names ask first).

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sys/posix"

ARC_PREFIX :: "arc:"

Arc_Member :: struct {
	path:   string, // inside the archive, without a leading "./" or trailing "/"
	size:   i64,
	is_dir: bool,
}

@(private = "file") arc_arena: virtual.Arena
@(private = "file") arc_cached: string // the archive whose listing is in arc_items
@(private = "file") arc_cached_mtime: i64
@(private = "file") arc_items: [dynamic]Arc_Member
@(private = "file") arc_dot: bool // members are stored as "./name" (matters for extracting)

is_arc_path :: proc(p: string) -> bool {return strings.has_prefix(p, ARC_PREFIX)}
in_archive :: proc() -> bool {return is_arc_path(app.cwd)}

// Archives that open as folders (tarballs, zip, 7z, iso…; not single .gz files).
arc_openable :: proc(name: string) -> bool {
	_, tool, ok := archive_kind(name)
	return ok && tool == ""
}

// "arc:/a/b.zip/dir/sub" → "/a/b.zip", "dir/sub". The archive is the first path that is a file.
arc_split :: proc(p: string) -> (archive, inner: string, ok: bool) {
	if !is_arc_path(p) do return
	rest := p[len(ARC_PREFIX):]
	for i := 1; i <= len(rest); i += 1 {
		if i < len(rest) && rest[i] != '/' do continue
		cand := rest[:i]
		fi, err := os.stat(cand, context.temp_allocator)
		if err != nil do return
		if fi.type != .Directory do return cand, strings.trim(rest[i:], "/"), true
	}
	return
}

// Parses `bsdtar -tv` output: mode links uid gid size month day time|year name.
parse_arc_listing :: proc(text: string, allocator := context.allocator) -> (items: [dynamic]Arc_Member, dot: bool) {
	items = make([dynamic]Arc_Member, allocator)
	t := text
	for line in strings.split_lines_iterator(&t) {
		rest := line
		fields: [8]string
		ok := true
		for f in 0 ..< 8 {
			rest = strings.trim_left(rest, " ")
			end := strings.index_byte(rest, ' ')
			if end < 0 {ok = false; break}
			fields[f], rest = rest[:end], rest[end:]
		}
		if !ok || len(fields[0]) < 1 do continue
		name := strings.trim_left(rest, " ")
		if fields[0][0] == 'l' {
			if i := strings.index(name, " -> "); i >= 0 do name = name[:i]
		} else if fields[0][0] == 'h' {
			if i := strings.index(name, " link to "); i >= 0 do name = name[:i]
		}
		if strings.has_prefix(name, "./") {
			dot = true
			name = name[2:]
		}
		is_dir := fields[0][0] == 'd' || strings.has_suffix(name, "/")
		name = strings.trim(name, "/")
		if name == "" || name == "." do continue
		size, _ := strconv.parse_i64(fields[4])
		append(&items, Arc_Member{strings.clone(name, allocator), size, is_dir})
	}
	return
}

// The archive's listing (read once per archive and modification time).
@(private = "file")
arc_list :: proc(archive: string) -> bool {
	fi, err := os.stat(archive, context.temp_allocator)
	if err != nil do return false
	mt := fi.modification_time._nsec
	if archive == arc_cached && mt == arc_cached_mtime do return true
	// shortcut: lists synchronously (a big .tar.xz takes a moment); move to a worker if it shows
	_, out, _, perr := os.process_exec({command = {"bsdtar", "-tvf", archive}}, context.temp_allocator)
	if perr != nil do return false
	virtual.arena_free_all(&arc_arena)
	a := virtual.arena_allocator(&arc_arena)
	arc_items, arc_dot = parse_arc_listing(string(out), a)
	arc_cached, arc_cached_mtime = strings.clone(archive, a), mt
	return true
}

// Fills app.entries with the children of inner (folders implied by deeper paths included).
arc_children :: proc(items: []Arc_Member, inner: string, mtime: i64, dst: ^[dynamic]Entry, a := context.allocator) {
	seen := make(map[string]int, context.temp_allocator) // child name -> index in dst
	pre := strings.concatenate({inner, "/"}, context.temp_allocator) if inner != "" else ""
	for it in items {
		if !strings.has_prefix(it.path, pre) || len(it.path) == len(pre) do continue
		rel := it.path[len(pre):]
		slash := strings.index_byte(rel, '/')
		name := rel if slash < 0 else rel[:slash]
		is_dir := slash >= 0 || it.is_dir
		if k, ok := seen[name]; ok {
			if is_dir do dst[k].is_dir = true
			continue
		}
		e := Entry{name = strings.clone(name, a), mtime = mtime, is_dir = is_dir}
		if slash < 0 && !it.is_dir do e.size = it.size
		e.hidden = strings.has_prefix(name, ".")
		e.kind = kind_of(name, {})
		seen[e.name] = len(dst)
		append(dst, e)
	}
}

load_arc_view :: proc(path: string) -> bool {
	archive, inner, ok := arc_split(path)
	if !ok || !arc_list(archive) {
		toastf(tr("「%s」を開けません（bsdtar が必要です）"), filepath.base(archive if archive != "" else path))
		return false
	}
	fi, _ := os.stat(archive, context.temp_allocator)
	clear(&app.entries)
	arc_children(arc_items[:], inner, fi.modification_time._nsec / 1_000_000_000, &app.entries, virtual.arena_allocator(&app.listing))
	app.base_count = len(app.entries)
	return true
}

// Up from the archive's top level leaves it, with the archive selected.
arc_up :: proc() -> bool {
	archive, inner, ok := arc_split(app.cwd)
	if !ok || inner != "" do return false
	go_to(filepath.dir(archive), .Push, filepath.base(archive))
	return true
}

// tar member patterns and --strip-components for entries of the current archive folder.
@(private = "file")
arc_members :: proc(inner: string, names: []string) -> (pats: [dynamic]string, strip: int) {
	pats = make([dynamic]string, context.temp_allocator)
	base := inner
	if arc_dot do base = strings.concatenate({".", "/" if inner != "" else "", inner}, context.temp_allocator)
	for n in names {
		p := n
		if base != "" do p = strings.concatenate({base, "/", n}, context.temp_allocator)
		append(&pats, p)
	}
	if base != "" do strip = strings.count(base, "/") + 1
	return
}

// Opens a file inside the archive: extracts only it into a temporary folder, then opens that.
arc_open_file :: proc(vi: int) {
	archive, inner, ok := arc_split(app.cwd)
	if !ok do return
	name := app.entries[vi].name
	dir := fmt.tprintf("%s/ame-filemanager-%d", os.get_env("XDG_RUNTIME_DIR", context.temp_allocator) if os.get_env("XDG_RUNTIME_DIR", context.temp_allocator) != "" else "/tmp", posix.getpid())
	_ = os.make_directory_all(dir)
	pats, strip := arc_members(inner, {name})
	out, _ := filepath.join({dir, name}, context.temp_allocator)
	os.remove(out)
	cmd := make([dynamic]string, context.temp_allocator)
	append(&cmd, "bsdtar", "-xf", archive, "-C", dir, fmt.tprintf("--strip-components=%d", strip))
	append(&cmd, ..pats[:])
	// shortcut: waits for this one file; a huge member of a .tar.xz blocks briefly
	state, _, _, err := os.process_exec({command = cmd[:]}, context.temp_allocator)
	if err != nil || !state.success || !os.exists(out) {
		toastf(tr("「%s」を取り出せません"), name)
		return
	}
	if spawn({"xdg-open", out}) == 0 do toastf(tr("「%s」を開けません"), name)
}

// 取り出す: the selection (or everything here) goes next to the archive.
arc_extract :: proc() {
	archive, inner, ok := arc_split(app.cwd)
	if !ok do return
	names := make([dynamic]string, context.temp_allocator)
	for vi in selection() do append(&names, app.entries[vi].name)
	if len(names) == 0 do for vi in app.view do append(&names, app.entries[vi].name)
	if len(names) == 0 do return
	dest := filepath.dir(archive)
	// into a hidden folder on the same disk first, then moved (renames) into place
	tmp, _ := filepath.join({dest, fmt.tprintf(".ame-extract-%d-%d", posix.getpid(), ticks_ms())}, context.temp_allocator)
	if os.make_directory(tmp) != nil {
		toastf(tr("「%s」に書き込めません"), filepath.base(dest))
		return
	}
	pats, strip := arc_members(inner, names[:])
	cmd := make([dynamic]string, context.temp_allocator)
	append(&cmd, "bsdtar", "-xf", archive, "-C", tmp, fmt.tprintf("--strip-components=%d", strip))
	append(&cmd, ..pats[:])
	pid := spawn(cmd[:])
	if pid == 0 {
		os.remove(tmp)
		toastf(tr("bsdtar を起動できません"))
		return
	}
	label := names[0] if len(names) == 1 else fmt.tprintf(tr("%d 個のアイテム"), len(names))
	append(&jobs, Job{pid = pid, kind = .Arc_Extract, label = strings.clone(label), dest = strings.clone(tmp), src = strings.clone(dest)})
	toastf(tr("「%s」を取り出しています…"), label)
}

// bsdtar finished: move what it wrote into the archive's folder (asking on same names).
arc_extract_done :: proc(j: Job, ok: bool) {
	infos, err := os.read_all_directory_by_path(j.dest, context.temp_allocator)
	if !ok || err != nil || len(infos) == 0 {
		os.remove_all(j.dest)
		toastf(tr("「%s」を取り出せませんでした"), j.label)
		return
	}
	srcs := make([dynamic]string, context.temp_allocator)
	for fi in infos do append(&srcs, fi.fullpath)
	start_op(srcs[:], j.src, true, j.dest)
}

// Pathbar segments for an archive path: real folders, then the archive and its folders.
arc_segment_path :: proc(real_acc, archive: string) -> string {
	if len(real_acc) >= len(archive) do return strings.concatenate({ARC_PREFIX, real_acc}, context.temp_allocator)
	return real_acc
}
