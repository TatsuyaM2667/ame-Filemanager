package main

// Earlier versions of a file or folder from filesystem snapshots, read straight from the
// snapshot folders (no tools needed):
// - ZFS: <dataset>/.zfs/snapshot/<name>/<path inside the dataset> (also when snapdir=hidden)
// - snapper on btrfs: <subvolume>/.snapshots/<n>/snapshot/<path inside the subvolume>
// The list opens in the command palette; picking one restores it (the current one goes to
// the trash, so a restore can be undone from there).

import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import gf "../core"

Version :: struct {
	path, snap: string,
	mtime, size: i64,
}

versions: [dynamic]Version // what the palette lists (heap; replaced when opened again)
versions_of: string

// Snapshot roots above path and path's place inside them.
@(private = "file")
snapshot_roots :: proc(path: string, out: ^[dynamic][3]string) {
	d := filepath.dir(path)
	for {
		zfs, _ := filepath.join({d, ".zfs", "snapshot"}, context.temp_allocator)
		snapper, _ := filepath.join({d, ".snapshots"}, context.temp_allocator)
		rel := strings.trim_prefix(path[len(d):], "/")
		if os.is_dir(zfs) do append(out, [3]string{zfs, rel, ""})
		if os.is_dir(snapper) do append(out, [3]string{snapper, rel, "snapshot"})
		if len(out) > 0 || d == "/" || d == "" || d == "." do return // the nearest dataset / subvolume
		d = filepath.dir(d)
	}
}

has_snapshots :: proc(path: string) -> bool {
	roots := make([dynamic][3]string, context.temp_allocator)
	snapshot_roots(path, &roots)
	return len(roots) > 0
}

// The versions of path in its snapshots, newest first, without repeats of the same content
// (a file unchanged across snapshots shows once) or of the current one.
find_versions :: proc(path: string) -> [dynamic]Version {
	out := make([dynamic]Version, context.temp_allocator)
	roots := make([dynamic][3]string, context.temp_allocator)
	snapshot_roots(path, &roots)
	cur, cerr := os.stat(path, context.temp_allocator)
	for root in roots {
		snaps, err := os.read_all_directory_by_path(root[0], context.temp_allocator)
		if err != nil do continue
		for s in snaps {
			p, _ := filepath.join({s.fullpath, root[2], root[1]}, context.temp_allocator)
			fi, ferr := os.stat(p, context.temp_allocator)
			if ferr != nil do continue
			append(&out, Version{p, s.name, fi.modification_time._nsec / 1_000_000_000, fi.size})
		}
	}
	slice.sort_by(out[:], proc(a, b: Version) -> bool {return a.mtime > b.mtime})
	kept := 0
	for v in out {
		if cerr == nil && v.mtime == cur.modification_time._nsec / 1_000_000_000 && v.size == cur.size do continue
		if kept > 0 && out[kept - 1].mtime == v.mtime && out[kept - 1].size == v.size do continue
		out[kept] = v
		kept += 1
	}
	resize(&out, kept)
	return out
}

open_versions :: proc(path: string) {
	found := find_versions(path)
	if len(found) == 0 {
		toastf(tr("「%s」の以前の版はスナップショットにありません"), filepath.base(path))
		return
	}
	for v in versions {delete(v.path); delete(v.snap)}
	clear(&versions)
	for v in found do append(&versions, Version{strings.clone(v.path), strings.clone(v.snap), v.mtime, v.size})
	delete(versions_of)
	versions_of = strings.clone(path)
	open_palette(.Versions)
}

// Puts version i back: the current item goes to the trash, the old one is copied in.
restore_version :: proc(v: Version, path: string) {
	if os.exists(path) {
		if st := gf.trash_path(path); st != .Success {
			toastf(tr("今の版をゴミ箱に移せないため、戻せませんでした: %s"), status_text(st))
			return
		}
	}
	start_op({v.path}, filepath.dir(path), false)
	toastf(tr("「%s」を %s の版に戻しています（今の版はゴミ箱へ）"), filepath.base(path), v.snap)
}
