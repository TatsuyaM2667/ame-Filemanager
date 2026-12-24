package gfcore

// The Finder's trash. Items go in through NSFileManager (writing into ~/.Trash directly
// needs Full Disk Access); where each came from is kept in an extended attribute on it,
// since the Finder's own "Put Back" record is private.

import "core:c"
import "core:os"
import "core:path/filepath"
import "core:strings"
import NS "core:sys/darwin/Foundation"

foreign import libsys "system:System.framework"

@(default_calling_convention = "c", private = "file")
foreign libsys {
	setxattr :: proc(path, name: cstring, value: rawptr, size: c.size_t, position: u32, options: c.int) -> c.int ---
	getxattr :: proc(path, name: cstring, value: rawptr, size: c.size_t, position: u32, options: c.int) -> c.ssize_t ---
	removexattr :: proc(path, name: cstring, options: c.int) -> c.int ---
}

@(private = "file") ORIGIN :: "org.ame-filemanager.origin"

trash_dir :: proc(allocator := context.allocator) -> string {
	home := os.get_env("HOME", context.temp_allocator)
	if home == "" do return ""
	dir, _ := filepath.join({home, ".Trash"}, allocator)
	return dir
}

trash_files_dir :: trash_dir

trash_path :: proc(path: string) -> OperationStatus {
	st, _ := trash_path_named(path)
	return st
}

// Like trash_path, also returning the name inside the trash (temp-allocated) for undo.
trash_path_named :: proc(path: string) -> (OperationStatus, string) {
	context.allocator = context.temp_allocator
	abs, abs_err := os.get_absolute_path(path, context.allocator)
	if abs_err != nil || !path_exists(abs) {
		return .ErrorNotFound, ""
	}
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	url := NS.URL.alloc()->initFileURLWithPath(NS.String.alloc()->initWithOdinString(abs))
	defer url->release()
	result: ^NS.URL
	if !NS.FileManager.defaultManager()->trashItemAtURL_error(url, &result, nil) || result == nil {
		return .ErrorIO, ""
	}
	dst := strings.clone_from_cstring(result->fileSystemRepresentation())
	setxattr(strings.clone_to_cstring(dst), ORIGIN, raw_data(abs), c.size_t(len(abs)), 0, 0)
	return .Success, filepath.base(dst)
}

// Puts a trashed item back where it came from (only ones trashed here know that).
restore_from_trash :: proc(name: string) -> OperationStatus {
	context.allocator = context.temp_allocator
	src, _ := filepath.join({trash_dir(), name})
	csrc := strings.clone_to_cstring(src)
	buf: [4096]u8
	n := getxattr(csrc, ORIGIN, &buf[0], len(buf), 0, 0)
	if n <= 0 {
		return .ErrorInvalidPath
	}
	orig := string(buf[:n])
	if path_exists(orig) {
		return .ErrorExists
	}
	os.make_directory_all(filepath.dir(orig))
	if os.rename(src, orig) != nil {
		return .ErrorIO
	}
	removexattr(strings.clone_to_cstring(orig), ORIGIN, 0)
	return .Success
}

delete_from_trash :: proc(name: string) -> OperationStatus {
	src, _ := filepath.join({trash_dir(context.temp_allocator), name}, context.temp_allocator)
	return delete_path(src)
}

empty_trash :: proc() -> OperationStatus {
	context.allocator = context.temp_allocator
	td := trash_dir()
	infos, err := os.read_all_directory_by_path(td, context.allocator)
	if err != nil {
		return .ErrorPermission // listing ~/.Trash needs Full Disk Access
	}
	result := OperationStatus.Success
	for fi in infos {
		if delete_path(fi.fullpath) != .Success {
			result = .ErrorPermission
		}
	}
	return result
}
