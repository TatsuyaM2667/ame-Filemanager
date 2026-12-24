package main

// What every window backend shares: events, keys, the frame buffer. Each build has exactly
// one backend, chosen by the target OS (and -define:X11=true for X11 instead of Wayland):
//   wl.odin (Wayland: Linux, BSDs) · x11.odin (X11: Linux, BSDs) · cocoa_darwin.odin (macOS)
//   · win32_windows.odin (Windows). Nothing of the others is compiled in or linked.

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:time"

X11 :: #config(X11, false)

// What opening the window needs, for the message when it can't.
PLAT_NEEDS :: "no window server" when ODIN_OS == .Darwin || ODIN_OS == .Windows else "DISPLAY not set or the X server refused" when X11 else "WAYLAND_DISPLAY not set or the compositor lacks xdg-shell"

when ODIN_OS != .Darwin {
	system_language :: proc() -> string {return ""} // the locale variables say it
}

// The top of the tree a path is in: "/" — or its drive, "C:\\", on Windows.
root_of :: proc(path: string) -> string {
	when ODIN_OS == .Windows do if len(path) >= 2 && path[1] == ':' do return strings.concatenate({path[:2], "\\"}, context.temp_allocator)
	return "/"
}

// libarchive's tar: Windows ships it as tar.exe.
TAR :: "tar" when ODIN_OS == .Windows else "bsdtar"

// Opens a file or folder in the app the system picks for it.
OPEN_TOOL :: "open" when ODIN_OS == .Darwin else "explorer.exe" when ODIN_OS == .Windows else "xdg-open"

// xkb keysyms used by the app
K_BACKSPACE :: 0xff08
K_TAB :: 0xff09
K_ISO_LEFT_TAB :: 0xfe20
K_PAGEUP :: 0xff55
K_PAGEDOWN :: 0xff56
K_T :: 't'
K_E :: 'e'
K_SPACE :: ' '
K_RETURN :: 0xff0d
K_ESCAPE :: 0xff1b
K_DELETE :: 0xffff
K_HOME :: 0xff50
K_LEFT :: 0xff51
K_UP :: 0xff52
K_RIGHT :: 0xff53
K_DOWN :: 0xff54
K_END :: 0xff57
K_MENU :: 0xff67
K_KP_ENTER :: 0xff8d
K_F2 :: 0xffbf
K_F3 :: 0xffc0
K_F5 :: 0xffc2
K_F10 :: 0xffc7
K_A :: 'a'
K_C :: 'c'
K_F :: 'f'
K_H :: 'h'
K_L :: 'l'
K_N :: 'n'
K_Q :: 'q'
K_R :: 'r'
K_V :: 'v'
K_S :: 's'
K_W :: 'w'
K_X :: 'x'
K_Z :: 'z'
K_D :: 'd'
K_I :: 'i'
K_1 :: '1'
K_2 :: '2'
K_3 :: '3'

Mod :: enum {
	Ctrl, Shift, Alt,
}
Mods :: bit_set[Mod]

Ev_Kind :: enum {
	None, Quit, Motion, Down, Up, Wheel, Key, Text, Preedit, Focus,
	Dnd_Motion, Dnd_Leave, Dnd_Drop, Drag_End, // drag-and-drop (Dnd_Drop: text = paths, button = 1 copy / 2 move)
}
Ev :: struct {
	kind:   Ev_Kind,
	x, y:   f32, // surface-local, logical px
	button: u8, // 1 left, 2 middle, 3 right
	clicks: u8,
	wheel:  f32,
	hwheel: f32, // horizontal scroll (touchpad), logical px; Wheel with both 0 = fingers lifted
	key:    u32, // keysym, letters lowercased
	mods:   Mods,
	text:   string, // heap, freed by consumer
}

Edge :: enum u32 {
	Top = 1, Bottom = 2, Left = 4, Top_Left = 5, Bottom_Left = 6, Right = 8, Top_Right = 9, Bottom_Right = 10,
}

Shm_Buf :: struct {
	handle: rawptr, // the backend's own buffer object
	busy:  bool,
	px:    [^]u32,
	seq:   int, // the frame (damage.odin's screen_seq) its pixels show; 0 = unknown
}

events: [dynamic]Ev

@(private = "file") start_tick: time.Tick

@(init, private = "file")
clock_init :: proc "contextless" () {start_tick = time.tick_now()}

ticks_ms :: proc() -> i64 {
	return i64(time.duration_milliseconds(time.tick_since(start_tick)))
}

file_uri :: proc(path: string, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, "file://")
	for i in 0 ..< len(path) {
		ch := path[i]
		switch ch {
		case 'A' ..= 'Z', 'a' ..= 'z', '0' ..= '9', '-', '.', '_', '~', '/':
			strings.write_byte(&b, ch)
		case:
			fmt.sbprintf(&b, "%%%02X", ch)
		}
	}
	return strings.to_string(b)
}

// The clipboard / drag formats file managers trade: gnome-copied-files, text/uri-list, plain text.
make_payload :: proc(paths: []string, cut: bool) -> [3]string {
	gnome := strings.builder_make()
	uris := strings.builder_make()
	text := strings.builder_make()
	strings.write_string(&gnome, "cut" if cut else "copy")
	for p, i in paths {
		u := file_uri(p)
		strings.write_byte(&gnome, '\n')
		strings.write_string(&gnome, u)
		fmt.sbprintf(&uris, "%s\r\n", u)
		if i > 0 do strings.write_byte(&text, '\n')
		strings.write_string(&text, p)
	}
	return {strings.to_string(gnome), strings.to_string(uris), strings.to_string(text)}
}

// Paths in a gnome-copied-files or text/uri-list payload ("cut" on its own line = a move).
parse_uri_list :: proc(data: string, allocator: runtime.Allocator) -> (paths: [dynamic]string, cut: bool) {
	paths = make([dynamic]string, allocator)
	for line in strings.split_lines(data, context.temp_allocator) {
		l := strings.trim_space(line)
		if l == "cut" do cut = true
		if !strings.has_prefix(l, "file://") do continue
		p := l[7:]
		if i := strings.index_byte(p, '/'); i > 0 do p = p[i:] // file://host/path
		append(&paths, url_decode(p, allocator))
	}
	return
}

url_decode :: proc(s: string, allocator: runtime.Allocator) -> string {
	b := strings.builder_make(allocator)
	hexv :: proc(c: u8) -> int {
		switch c {
		case '0' ..= '9': return int(c - '0')
		case 'a' ..= 'f': return int(c - 'a' + 10)
		case 'A' ..= 'F': return int(c - 'A' + 10)
		}
		return -1
	}
	for i := 0; i < len(s); i += 1 {
		if s[i] == '%' && i + 2 < len(s) && hexv(s[i + 1]) >= 0 && hexv(s[i + 2]) >= 0 {
			strings.write_byte(&b, u8(hexv(s[i + 1]) * 16 + hexv(s[i + 2])))
			i += 2
		} else do strings.write_byte(&b, s[i])
	}
	return strings.to_string(b)
}

// file:///a%20b → /a b; a plain path stays as it is; other URIs → "".
uri_path :: proc(uri: string) -> string {
	if strings.has_prefix(uri, "/") do return uri
	if !strings.has_prefix(uri, "file://") do return ""
	p := uri[7:]
	if i := strings.index_byte(p, '/'); i > 0 do p = p[i:] // file://host/path
	else if i < 0 do return ""
	return url_decode(p, context.temp_allocator)
}

// A temp-allocated copy of a literal list (one that outlives the expression).
slice_of :: proc(items: []string) -> []string {
	out := make([]string, len(items), context.temp_allocator)
	copy(out, items)
	return out
}
