package main

// Windows drives as the mount table: one entry per drive letter.

import "core:fmt"
import "core:mem"
import "core:strings"
import win "core:sys/windows"

foreign import kernel32_mnt "system:Kernel32.lib"

@(default_calling_convention = "system", private = "file")
foreign kernel32_mnt {
	GetLogicalDriveStringsW :: proc(n: u32, buf: [^]u16) -> u32 ---
	GetDriveTypeW :: proc(root: win.LPCWSTR) -> u32 ---
	GetVolumeInformationW :: proc(root: win.LPCWSTR, name: [^]u16, name_n: u32, serial, max_len, flags: ^u32, fs: [^]u16, fs_n: u32) -> win.BOOL ---
}

@(private = "file")
TYPES := [7]string{"unknown", "none", "removable", "fixed", "remote", "cdrom", "ramdisk"}

read_mounts :: proc(out: ^[dynamic]Mount, a: mem.Allocator) {
	buf: [512]u16
	n := GetLogicalDriveStringsW(len(buf), &buf[0])
	if n == 0 || n > len(buf) do return
	for i := 0; i < int(n); {
		root := win.wstring(&buf[i]) // "C:\"
		j := i
		for buf[j] != 0 do j += 1
		dir, _ := win.wstring_to_utf8(root, -1, a)
		t := GetDriveTypeW(root)
		label: [261]u16
		fsname: [64]u16
		name := "" // stays empty for a card reader without a card
		if GetVolumeInformationW(root, &label[0], len(label), nil, nil, nil, &fsname[0], len(fsname)) {
			name, _ = win.wstring_to_utf8(win.wstring(&label[0]), -1, context.temp_allocator)
		}
		letter := dir[:2]
		shown := fmt.aprintf("%s (%s)", name, letter, allocator = a) if name != "" else strings.clone(letter, a)
		append(out, Mount{shown, dir, TYPES[t] if t < len(TYPES) else "unknown"})
		i = j + 1
	}
}

drive_is_removable :: proc(dir: string) -> bool {
	if len(dir) < 2 || dir[1] != ':' do return false
	t := GetDriveTypeW(win.utf8_to_wstring(fmt.tprintf("%s\\", dir[:2]), context.temp_allocator))
	return t == 2 || t == 5 // removable, cd-rom
}
