package gfcore

// The Windows Recycle Bin. Items go in through the shell (SHFileOperation), so Explorer
// can put them back as usual; undo here finds the item again in this user's
// <drive>\$Recycle.Bin\<SID> by the original path its $I record holds.

import "core:os"
import "core:path/filepath"
import "core:strings"
import win "core:sys/windows"

foreign import shell32 "system:Shell32.lib"

@(default_calling_convention = "system", private = "file")
foreign shell32 {
	SHEmptyRecycleBinW :: proc(hwnd: win.HWND, root: win.LPCWSTR, flags: u32) -> i32 ---
}

// Not a folder: the GUI hands it to Explorer.
RECYCLE_BIN :: "shell:RecycleBinFolder"

trash_dir :: proc(allocator := context.allocator) -> string {return strings.clone(RECYCLE_BIN, allocator)}
trash_files_dir :: trash_dir

trash_path :: proc(path: string) -> OperationStatus {
	st, _ := trash_path_named(path)
	return st
}

// The "name" for undo is the original full path (temp-allocated).
trash_path_named :: proc(path: string) -> (OperationStatus, string) {
	abs, err := os.get_absolute_path(path, context.temp_allocator)
	if err != nil || !path_exists(abs) do return .ErrorNotFound, ""
	from := make([]u16, len(abs) * 2 + 2, context.temp_allocator) // double-NUL terminated list
	n := win.utf8_to_utf16(from, abs)
	if len(n) == 0 do return .ErrorInvalidPath, ""
	op := win.SHFILEOPSTRUCTW {
		wFunc  = 3, // FO_DELETE
		pFrom  = win.wstring(raw_data(from)),
		fFlags = 0x40 | 0x10 | 0x4 | 0x400, // ALLOWUNDO | NOCONFIRMATION | SILENT | NOERRORUI
	}
	if win.SHFileOperationW(&op) != 0 || op.fAnyOperationsAborted do return .ErrorIO, ""
	return .Success, abs
}

@(private = "file")
user_bin :: proc(drive: string) -> string {
	token: win.HANDLE
	if !win.OpenProcessToken(win.GetCurrentProcess(), win.TOKEN_QUERY, &token) do return ""
	defer win.CloseHandle(token)
	buf: [256]u8
	n: u32
	if !win.GetTokenInformation(token, .TokenUser, &buf[0], len(buf), &n) do return ""
	sid: win.LPCWSTR
	if !win.ConvertSidToStringSidW((^win.SID)((^win.TOKEN_USER)(&buf[0]).User.Sid), &sid) do return ""
	defer win.LocalFree(rawptr(sid))
	s, _ := win.wstring_to_utf8(win.wstring(sid), -1, context.temp_allocator)
	return strings.concatenate({drive, "\\$Recycle.Bin\\", s}, context.temp_allocator)
}

// The original path recorded in a $I file (Windows 10+: v2 with a length; Vista–8: fixed 260).
@(private = "file")
info_path :: proc(data: []u8) -> string {
	if len(data) < 28 do return ""
	version := (^u64le)(&data[0])^
	off, chars := 24, 260
	if version == 2 {
		chars = int((^u32le)(&data[24])^)
		off = 28
	}
	if off + chars * 2 > len(data) do chars = (len(data) - off) / 2
	w := ([^]u16)(&data[off])[:chars]
	s, _ := win.wstring_to_utf8(win.wstring(raw_data(w)), chars, context.temp_allocator)
	return strings.trim_right_null(s)
}

restore_from_trash :: proc(orig: string) -> OperationStatus {
	if len(orig) < 2 || orig[1] != ':' do return .ErrorInvalidPath
	bin := user_bin(orig[:2])
	if bin == "" do return .ErrorNotFound
	infos, err := os.read_all_directory_by_path(bin, context.temp_allocator)
	if err != nil do return .ErrorNotFound
	best := ""
	best_at: i64 = -1
	for fi in infos {
		if !strings.has_prefix(fi.name, "$I") do continue
		data, rerr := os.read_entire_file_from_path(fi.fullpath, context.temp_allocator)
		if rerr != nil || len(data) < 24 || !strings.equal_fold(info_path(data), orig) do continue
		if at := i64((^u64le)(&data[16])^); at > best_at do best, best_at = fi.fullpath, at // the newest one
	}
	if best == "" do return .ErrorNotFound
	if path_exists(orig) do return .ErrorExists
	r := strings.concatenate({filepath.dir(best), "\\$R", filepath.base(best)[2:]}, context.temp_allocator)
	os.make_directory_all(filepath.dir(orig))
	if os.rename(r, orig) != nil do return .ErrorIO
	os.remove(best)
	return .Success
}

// Items are deleted from Explorer's Recycle Bin view, not here.
delete_from_trash :: proc(name: string) -> OperationStatus {return .ErrorIO}

empty_trash :: proc() -> OperationStatus {
	r := SHEmptyRecycleBinW(nil, nil, 0x1 | 0x2 | 0x4) // no confirmation, progress or sound
	return .Success if r >= 0 else .ErrorPermission
}
