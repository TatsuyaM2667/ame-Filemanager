package main

// The mount table, read the way each system offers it (mounts_<os>.odin).

import "base:runtime"
import "core:path/filepath"
import "core:strings"

Mount :: struct {
	dev, dir, type: string,
}

@(private = "file") cached: [dynamic]Mount
@(private = "file") cached_at: i64 = -1_000_000
@(private = "file") cached_arena: runtime.Arena

// Mounted filesystems (read again at most once a second; valid until the next call).
mount_table :: proc() -> []Mount {
	if ticks_ms() - cached_at < 1000 do return cached[:]
	cached_at = ticks_ms()
	runtime.arena_free_all(&cached_arena)
	cached = make([dynamic]Mount, runtime.arena_allocator(&cached_arena))
	read_mounts(&cached, runtime.arena_allocator(&cached_arena))
	return cached[:]
}

// Removable media and the like: where a desktop mounts what is plugged in.
is_media_dir :: proc(dir: string) -> bool {
	when ODIN_OS == .Windows do return drive_is_removable(dir)
	for p in ([]string{"/run/media/", "/media/", "/mnt/", "/Volumes/"}) do if strings.has_prefix(dir, p) do return true
	return false
}

// A local disk worth showing on the storage page (not /boot, not macOS's system volumes).
is_disk :: proc(m: Mount) -> bool {
	when ODIN_OS == .Windows do return m.type == "fixed" || m.type == "removable"
	return strings.has_prefix(m.dev, "/dev/") && !strings.has_prefix(m.dir, "/boot") && !strings.has_prefix(m.dir, "/System/Volumes/")
}

// What to call it in the sidebar.
mount_label :: proc(m: Mount) -> string {
	when ODIN_OS == .Windows do return m.dev // "USB DRIVE (E:)"
	return filepath.base(m.dir)
}
