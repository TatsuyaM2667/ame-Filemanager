package main

// Installed programs on Windows: what Settings › Apps lists, read from the registry's
// Uninstall keys (machine-wide, 32-bit, and this user's). Removal runs the program's own
// uninstaller.

import "core:mem"
import "core:strings"
import win "core:sys/windows"

@(private = "file")
UNINSTALL :: "SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall"

scan_system :: proc(out: ^[dynamic]Package, a: mem.Allocator) {
	seen := make(map[string]bool, 256, context.temp_allocator)
	roots := [?]struct {key: win.HKEY, flags: u32} {
		{win.HKEY_LOCAL_MACHINE, 0},
		{win.HKEY_LOCAL_MACHINE, win.KEY_WOW64_32KEY},
		{win.HKEY_CURRENT_USER, 0},
	}
	for r in roots {
		root: win.HKEY
		if win.RegOpenKeyExW(r.key, win.utf8_to_wstring(UNINSTALL), 0, win.KEY_READ | r.flags, &root) != 0 do continue
		defer win.RegCloseKey(root)
		for i: u32 = 0; ; i += 1 {
			name: [256]u16
			n := u32(len(name))
			if win.RegEnumKeyExW(root, i, &name[0], &n, nil, nil, nil, nil) != 0 do break
			sub := win.wstring(&name[0])
			display := reg_string(root, sub, "DisplayName")
			cmd := reg_string(root, sub, "QuietUninstallString")
			if cmd == "" do cmd = reg_string(root, sub, "UninstallString")
			// updates, components and entries without a name or a way out aren't apps
			if display == "" || cmd == "" || reg_dword(root, sub, "SystemComponent") == 1 || reg_string(root, sub, "ParentKeyName") != "" do continue
			if display in seen do continue
			seen[display] = true
			kb := reg_dword(root, sub, "EstimatedSize")
			append(out, Package{
				name = strings.clone(display, a), version = strings.clone(reg_string(root, sub, "DisplayVersion"), a),
				desc = strings.clone(reg_string(root, sub, "Publisher"), a), size = i64(kb) * 1024 if kb > 0 else -1,
				manager = .Windows, explicit = true, system = r.key == win.HKEY_LOCAL_MACHINE,
				remove_cmd = strings.clone(cmd, a),
			})
		}
	}
}

@(private = "file")
reg_string :: proc(root: win.HKEY, sub: win.wstring, value: string) -> string {
	buf: [1024]u16
	n := u32(size_of(buf))
	if win.RegGetValueW(root, sub, win.utf8_to_wstring(value), win.RRF_RT_REG_SZ | 0x4, nil, &buf[0], &n) != 0 do return "" // | RRF_RT_REG_EXPAND_SZ
	s, _ := win.wstring_to_utf8(win.wstring(&buf[0]), -1, context.temp_allocator)
	return s
}

@(private = "file")
reg_dword :: proc(root: win.HKEY, sub: win.wstring, value: string) -> u32 {
	v: u32
	n := u32(size_of(v))
	if win.RegGetValueW(root, sub, win.utf8_to_wstring(value), 0x10, nil, &v, &n) != 0 do return 0 // RRF_RT_REG_DWORD
	return v
}
