package main

// Windows window: a layered popup window whose pixels (premultiplied BGRA, exactly what we
// draw) go to the compositor with UpdateLayeredWindowIndirect, only the changed rectangle
// each frame. IME through imm32, files through CF_HDROP. Links only system DLLs.

import "base:runtime"
import "core:strings"
import win "core:sys/windows"
import "core:unicode/utf16"

foreign import user32 "system:User32.lib"
foreign import gdi32 "system:Gdi32.lib"
foreign import imm32 "system:Imm32.lib"
foreign import shell32_w "system:Shell32.lib"
foreign import kernel32_w "system:Kernel32.lib"
foreign import ole32_w "system:Ole32.lib"

@(private = "file")
POINT :: struct {x, y: i32}
@(private = "file")
SIZE :: struct {cx, cy: i32}
@(private = "file")
MSG :: struct {
	hwnd:    win.HWND,
	message: u32,
	wparam:  uintptr,
	lparam:  int,
	time:    u32,
	pt:      POINT,
	private: u32,
}
@(private = "file")
WNDCLASSEXW :: struct {
	size, style:          u32,
	wndproc:              rawptr,
	cls_extra, wnd_extra: i32,
	instance, icon, cursor, background: rawptr,
	menu_name, class_name: win.LPCWSTR,
	icon_sm:              rawptr,
}
@(private = "file")
BLENDFUNCTION :: struct {op, flags, alpha, format: u8}
@(private = "file")
ULW_INFO :: struct {
	size:                  u32,
	dst:                   win.HDC,
	pt_dst:                ^POINT,
	psize:                 ^SIZE,
	src:                   win.HDC,
	pt_src:                ^POINT,
	key:                   u32,
	blend:                 ^BLENDFUNCTION,
	flags:                 u32,
	dirty:                 ^win.RECT,
}
@(private = "file")
BITMAPINFOHEADER :: struct {
	size:                    u32,
	width, height:           i32,
	planes, bit_count:       u16,
	compression, size_image: u32,
	xppm, yppm:              i32,
	clr_used, clr_important: u32,
}
@(private = "file")
COMPOSITIONFORM :: struct {style: u32, pos: POINT, area: win.RECT}
@(private = "file")
CANDIDATEFORM :: struct {index, style: u32, pos: POINT, area: win.RECT}
@(private = "file")
TRACKMOUSEEVENT :: struct {size, flags: u32, hwnd: win.HWND, hover: u32}
@(private = "file")
DROPFILES :: struct {files: u32, pt: POINT, nc, wide: i32}

@(default_calling_convention = "system", private = "file")
foreign user32 {
	RegisterClassExW :: proc(c: ^WNDCLASSEXW) -> u16 ---
	CreateWindowExW :: proc(ex: u32, cls, name: win.LPCWSTR, style: u32, x, y, w, h: i32, parent: win.HWND, menu, inst, param: rawptr) -> win.HWND ---
	DefWindowProcW :: proc(h: win.HWND, m: u32, w: uintptr, l: int) -> int ---
	PeekMessageW :: proc(msg: ^MSG, h: win.HWND, lo, hi, remove: u32) -> win.BOOL ---
	TranslateMessage :: proc(msg: ^MSG) -> win.BOOL ---
	DispatchMessageW :: proc(msg: ^MSG) -> int ---
	MsgWaitForMultipleObjectsEx :: proc(n: u32, handles: [^]win.HANDLE, ms, mask, flags: u32) -> u32 ---
	ShowWindow :: proc(h: win.HWND, cmd: i32) -> win.BOOL ---
	SetWindowTextW :: proc(h: win.HWND, s: win.LPCWSTR) -> win.BOOL ---
	GetClientRect :: proc(h: win.HWND, r: ^win.RECT) -> win.BOOL ---
	GetWindowRect :: proc(h: win.HWND, r: ^win.RECT) -> win.BOOL ---
	SetWindowPos :: proc(h, after: win.HWND, x, y, w, ht: i32, flags: u32) -> win.BOOL ---
	ScreenToClient :: proc(h: win.HWND, p: ^POINT) -> win.BOOL ---
	ClientToScreen :: proc(h: win.HWND, p: ^POINT) -> win.BOOL ---
	SetCapture :: proc(h: win.HWND) -> win.HWND ---
	ReleaseCapture :: proc() -> win.BOOL ---
	TrackMouseEvent :: proc(t: ^TRACKMOUSEEVENT) -> win.BOOL ---
	SendMessageW :: proc(h: win.HWND, m: u32, w: uintptr, l: int) -> int ---
	SetCursor :: proc(c: rawptr) -> rawptr ---
	GetKeyState :: proc(vk: i32) -> i16 ---
	GetDoubleClickTime :: proc() -> u32 ---
	GetDpiForWindow :: proc(h: win.HWND) -> u32 ---
	UpdateLayeredWindowIndirect :: proc(h: win.HWND, info: ^ULW_INFO) -> win.BOOL ---
	IsIconic :: proc(h: win.HWND) -> win.BOOL ---
	OpenClipboard :: proc(h: win.HWND) -> win.BOOL ---
	CloseClipboard :: proc() -> win.BOOL ---
	EmptyClipboard :: proc() -> win.BOOL ---
	SetClipboardData :: proc(format: u32, mem: win.HANDLE) -> win.HANDLE ---
	GetClipboardData :: proc(format: u32) -> win.HANDLE ---
	RegisterClipboardFormatW :: proc(name: win.LPCWSTR) -> u32 ---
	GetClipboardSequenceNumber :: proc() -> u32 ---
	IsClipboardFormatAvailable :: proc(format: u32) -> win.BOOL ---
}
@(default_calling_convention = "system", private = "file")
foreign gdi32 {
	CreateDIBSection :: proc(dc: win.HDC, bi: ^BITMAPINFOHEADER, usage: u32, bits: ^rawptr, section: win.HANDLE, off: u32) -> win.HANDLE ---
	CreateCompatibleDC :: proc(dc: win.HDC) -> win.HDC ---
	SelectObject :: proc(dc: win.HDC, obj: win.HANDLE) -> win.HANDLE ---
	DeleteObject :: proc(obj: win.HANDLE) -> win.BOOL ---
	DeleteDC :: proc(dc: win.HDC) -> win.BOOL ---
}
@(default_calling_convention = "system", private = "file")
foreign imm32 {
	ImmGetContext :: proc(h: win.HWND) -> rawptr ---
	ImmReleaseContext :: proc(h: win.HWND, ctx: rawptr) -> win.BOOL ---
	ImmGetCompositionStringW :: proc(ctx: rawptr, index: u32, buf: rawptr, n: u32) -> i32 ---
	ImmSetCompositionWindow :: proc(ctx: rawptr, f: ^COMPOSITIONFORM) -> win.BOOL ---
	ImmSetCandidateWindow :: proc(ctx: rawptr, f: ^CANDIDATEFORM) -> win.BOOL ---
	ImmAssociateContextEx :: proc(h: win.HWND, ctx: rawptr, flags: u32) -> win.BOOL ---
}
@(default_calling_convention = "system", private = "file")
foreign shell32_w {
	DragAcceptFiles :: proc(h: win.HWND, accept: win.BOOL) ---
	DragQueryFileW :: proc(drop: win.HANDLE, i: u32, buf: [^]u16, n: u32) -> u32 ---
	DragQueryPoint :: proc(drop: win.HANDLE, pt: ^POINT) -> win.BOOL ---
	DragFinish :: proc(drop: win.HANDLE) ---
}
@(default_calling_convention = "system", private = "file")
foreign ole32_w {
	OleInitialize :: proc(reserved: rawptr) -> i32 ---
	DoDragDrop :: proc(data: rawptr, source: ^Drop_Source, allowed: u32, effect: ^u32) -> i32 ---
}
@(default_calling_convention = "system", private = "file")
foreign shell32_w {
	SHParseDisplayName :: proc(name: win.LPCWSTR, ctx: rawptr, pidl: ^rawptr, sfgao_in: u32, sfgao_out: ^u32) -> i32 ---
	SHCreateDataObject :: proc(folder: rawptr, n: u32, pidls: [^]rawptr, inner: rawptr, riid: ^win.GUID, out: ^rawptr) -> i32 ---
}
@(default_calling_convention = "system", private = "file")
foreign kernel32_w {
	GlobalAlloc :: proc(flags: u32, n: uint) -> win.HANDLE ---
	GlobalLock :: proc(h: win.HANDLE) -> rawptr ---
	GlobalUnlock :: proc(h: win.HANDLE) -> win.BOOL ---
	GlobalSize :: proc(h: win.HANDLE) -> uint ---
	GlobalFree :: proc(h: win.HANDLE) -> win.HANDLE ---
	GetModuleHandleW :: proc(name: win.LPCWSTR) -> rawptr ---
}

@(private = "file")
Buf :: struct {
	dc:  win.HDC,
	bmp: win.HANDLE,
}

@(private = "file")
W :: struct {
	hwnd:                    win.HWND,
	scale:                   f32,
	closed, hidden, redraw:  bool,
	mods:                    Mods,
	bufs:                    [2]Shm_Buf,
	gdi:                     [2]Buf,
	buf_w, buf_h:            i32,
	last:                    ^Shm_Buf,
	arrow, ibeam:            rawptr,
	tracking:                bool,
	px, py:                  f32,
	clicks, last_btn:        u8,
	last_click_ms:           i64,
	last_cx, last_cy:        f32,
	printable_down:          bool, // a typing key went down: its WM_CHAR becomes the Key event
	surrogate:               u16,
	ti_on:                   bool,
	ti_rect:                 [4]i32,
	// clipboard
	cf_effect, cf_png:       u32,
	clip_seq:                u32,
	// our own drag: drawn by us inside the window, handed to OLE when it leaves
	dragging:                bool,
	drag_paths:              string,
	drag_inside:             bool,
	drag_icon:               []u32,
	drag_iw, drag_ih:        i32,
	ole_pending:             bool, // left the window: DoDragDrop starts once that frame is drawn
}
@(private = "file") w: W

// ---------------------------------------------------------------------------
// Keys

@(private = "file")
keysym_of :: proc(vk: uintptr) -> (sym: u32, printable: bool) {
	switch vk {
	case 0x08: return K_BACKSPACE, false
	case 0x09: return K_ISO_LEFT_TAB if .Shift in w.mods else K_TAB, false
	case 0x0D: return K_RETURN, false
	case 0x1B: return K_ESCAPE, false
	case 0x21: return K_PAGEUP, false
	case 0x22: return K_PAGEDOWN, false
	case 0x23: return K_END, false
	case 0x24: return K_HOME, false
	case 0x25: return K_LEFT, false
	case 0x26: return K_UP, false
	case 0x27: return K_RIGHT, false
	case 0x28: return K_DOWN, false
	case 0x2D: return 0xff63, false // Insert
	case 0x2E: return K_DELETE, false
	case 0x5D: return K_MENU, false
	case 0x70 ..= 0x7B: return 0xffbe + u32(vk - 0x70), false // F1..F12
	case 0x20: return K_SPACE, true
	case 0x30 ..= 0x39: return u32(vk), true
	case 0x41 ..= 0x5A: return u32(vk) + 32, true // letters, lower-cased
	case 0x60 ..= 0x69: return '0' + u32(vk - 0x60), true // keypad digits
	case 0xBA ..= 0xC0, 0xDB ..= 0xDF, 0xE2, 0x6A ..= 0x6F: return 0, true // punctuation: WM_CHAR says which
	}
	return 0, false
}

@(private = "file")
mods_now :: proc() -> Mods {
	m: Mods
	if GetKeyState(0x10) < 0 do m += {.Shift}
	if GetKeyState(0x11) < 0 do m += {.Ctrl}
	if GetKeyState(0x12) < 0 do m += {.Alt}
	return m
}

@(private = "file")
key_down :: proc(vk: uintptr) {
	w.mods = mods_now()
	if vk == 0xE5 do return // VK_PROCESSKEY: the input method has it
	sym, printable := keysym_of(vk)
	altgr := w.mods >= {.Ctrl, .Alt} // AltGr types characters on many layouts
	if printable && (w.mods & {.Ctrl, .Alt} == {} || altgr) {
		w.printable_down = true // WM_CHAR follows with the character
		return
	}
	if sym != 0 do append(&events, Ev{kind = .Key, key = sym, mods = w.mods})
}

@(private = "file")
char_in :: proc(unit: u16) {
	if unit >= 0xD800 && unit < 0xDC00 {
		w.surrogate = unit
		return
	}
	r := rune(unit)
	if unit >= 0xDC00 && unit < 0xE000 && w.surrogate != 0 do r = utf16.decode_surrogate_pair(rune(w.surrogate), rune(unit))
	w.surrogate = 0
	if r < 0x20 || r == 0x7f do return // Enter, Tab, Ctrl+letters: already sent as keys
	buf, n := runtime.encode_rune(r)
	text := strings.clone(string(buf[:n]))
	if w.printable_down { // typed on the keyboard: a key with its text, as on the other systems
		key := u32(r)
		if r >= 'A' && r <= 'Z' do key += 32
		mods := w.mods - {.Shift}
		if mods >= {.Ctrl, .Alt} do mods -= {.Ctrl, .Alt} // AltGr
		append(&events, Ev{kind = .Key, key = key, mods = mods, text = text})
	} else do append(&events, Ev{kind = .Text, text = text})
	w.printable_down = false
}

// ---------------------------------------------------------------------------
// Mouse

@(private = "file")
pos_of :: proc(l: int) -> (f32, f32) {
	x, y := i16(l & 0xffff), i16((l >> 16) & 0xffff)
	return f32(x) / w.scale, f32(y) / w.scale
}

@(private = "file")
button :: proc(down: bool, btn: u8, l: int) {
	w.px, w.py = pos_of(l)
	w.mods = mods_now()
	if w.dragging && btn == 1 && !down {
		drag_finish()
		return
	}
	if down {
		SetCapture(w.hwnd)
		now := ticks_ms()
		if btn == w.last_btn && now - w.last_click_ms < i64(GetDoubleClickTime()) && abs(w.px - w.last_cx) < 5 && abs(w.py - w.last_cy) < 5 {
			w.clicks += 1
		} else do w.clicks = 1
		w.last_click_ms, w.last_btn, w.last_cx, w.last_cy = now, btn, w.px, w.py
		append(&events, Ev{kind = .Down, x = w.px, y = w.py, button = btn, clicks = w.clicks, mods = w.mods})
	} else {
		ReleaseCapture()
		append(&events, Ev{kind = .Up, x = w.px, y = w.py, button = btn, mods = w.mods})
	}
}

@(private = "file")
drag_finish :: proc() {
	ReleaseCapture()
	if w.drag_inside {
		append(&events, Ev{kind = .Dnd_Drop, text = strings.clone(w.drag_paths), button = 1 if .Ctrl in w.mods else 2})
	}
	drag_end()
}

@(private = "file")
drag_end :: proc() {
	w.dragging, w.ole_pending = false, false
	delete(w.drag_paths)
	delete(w.drag_icon)
	w.drag_paths, w.drag_icon = "", nil
	append(&events, Ev{kind = .Drag_End})
}

// ---------------------------------------------------------------------------
// The window procedure

@(private = "file")
wndproc :: proc "system" (h: win.HWND, msg: u32, wp: uintptr, lp: int) -> int {
	context = runtime.default_context()
	switch msg {
	case 0x0010: // WM_CLOSE
		w.closed = true
		return 0
	case 0x0005: // WM_SIZE
		w.hidden = wp == 1 // SIZE_MINIMIZED
		w.redraw = true
	case 0x02E0: // WM_DPICHANGED: take the suggested size and place
		w.scale = f32(wp & 0xffff) / 96
		r := (^win.RECT)(uintptr(lp))
		SetWindowPos(h, nil, r.left, r.top, r.right - r.left, r.bottom - r.top, 0x0004 | 0x0010) // NOZORDER | NOACTIVATE
		w.redraw = true
		return 0
	case 0x0007: // WM_SETFOCUS
		append(&events, Ev{kind = .Focus})
	case 0x0008: // WM_KILLFOCUS
		append(&events, Ev{kind = .Focus, button = 1})
	case 0x0100, 0x0104: // WM_KEYDOWN, WM_SYSKEYDOWN
		key_down(wp)
		if msg == 0x0104 && wp != 0x73 do return 0 // Alt+key: ours (Alt+F4 still closes)
	case 0x0102: // WM_CHAR
		char_in(u16(wp))
		return 0
	case 0x0106: // WM_SYSCHAR: no menu beep
		return 0
	case 0x0200: // WM_MOUSEMOVE
		w.px, w.py = pos_of(lp)
		w.mods = mods_now()
		if !w.tracking {
			t := TRACKMOUSEEVENT{size = size_of(TRACKMOUSEEVENT), flags = 0x2, hwnd = h} // TME_LEAVE
			w.tracking = bool(TrackMouseEvent(&t))
		}
		if w.dragging {
			r: win.RECT
			GetClientRect(h, &r)
			inside := w.px >= 0 && w.py >= 0 && w.px * w.scale < f32(r.right) && w.py * w.scale < f32(r.bottom)
			if inside do append(&events, Ev{kind = .Dnd_Motion, x = w.px, y = w.py, mods = w.mods})
			else if w.drag_inside {
				append(&events, Ev{kind = .Dnd_Leave})
				w.ole_pending = true // to Explorer, the desktop, a mail…: the system's drag from here
			}
			w.drag_inside = inside
		}
		append(&events, Ev{kind = .Motion, x = w.px, y = w.py, mods = w.mods})
	case 0x02A3: // WM_MOUSELEAVE
		w.tracking = false
		if !w.dragging do append(&events, Ev{kind = .Motion, x = -1, y = -1, mods = w.mods})
	case 0x0201: button(true, 1, lp)  // WM_LBUTTONDOWN
	case 0x0202: button(false, 1, lp)
	case 0x0204: button(true, 3, lp)  // WM_RBUTTONDOWN
	case 0x0205: button(false, 3, lp)
	case 0x0207: button(true, 2, lp)  // WM_MBUTTONDOWN
	case 0x0208: button(false, 2, lp)
	case 0x020B, 0x020C: // WM_XBUTTONDOWN / UP: back, forward
		button(msg == 0x020B, 8 if (wp >> 16) & 0xffff == 1 else 9, lp)
		return 1
	case 0x020A, 0x020E: // WM_MOUSEWHEEL, WM_MOUSEHWHEEL (screen coordinates)
		p := POINT{i32(i16(lp & 0xffff)), i32(i16((lp >> 16) & 0xffff))}
		ScreenToClient(h, &p)
		delta := f32(i16((wp >> 16) & 0xffff)) / 120
		e := Ev{kind = .Wheel, x = f32(p.x) / w.scale, y = f32(p.y) / w.scale, mods = mods_now()}
		if msg == 0x020A do e.wheel = delta
		else do e.hwheel = delta * 15
		append(&events, e)
		return 0
	case 0x0020: // WM_SETCURSOR: ours inside the window
		if lp & 0xffff == 1 do return 1 // HTCLIENT: plat_cursor_text set it
	case 0x0233: // WM_DROPFILES (from Explorer and other apps)
		drop := win.HANDLE(wp)
		pt: POINT
		DragQueryPoint(drop, &pt)
		n := DragQueryFileW(drop, 0xFFFFFFFF, nil, 0)
		b := strings.builder_make(context.temp_allocator)
		for i in 0 ..< n {
			buf: [1024]u16
			l := DragQueryFileW(drop, i, &buf[0], len(buf))
			s, _ := win.wstring_to_utf8(win.wstring(&buf[0]), int(l), context.temp_allocator)
			if i > 0 do strings.write_byte(&b, '\n')
			strings.write_string(&b, s)
		}
		DragFinish(drop)
		x, y := f32(pt.x) / w.scale, f32(pt.y) / w.scale
		append(&events, Ev{kind = .Dnd_Motion, x = x, y = y, mods = mods_now()}) // where it landed
		append(&events, Ev{kind = .Dnd_Drop, text = strings.clone(strings.to_string(b)), button = 2 if .Shift in mods_now() else 1})
		return 0
	// --- input methods: we draw the text being composed ourselves
	case 0x0281: // WM_IME_SETCONTEXT
		return DefWindowProcW(h, msg, wp, lp & ~int(0x80000000)) // no ISC_SHOWUICOMPOSITIONWINDOW
	case 0x010D: // WM_IME_STARTCOMPOSITION
		place_ime()
		return 0
	case 0x010F: // WM_IME_COMPOSITION
		ctx := ImmGetContext(h)
		defer ImmReleaseContext(h, ctx)
		if lp & 0x800 != 0 { // GCS_RESULTSTR
			if s := ime_string(ctx, 0x800); s != "" do append(&events, Ev{kind = .Text, text = strings.clone(s)})
			append(&events, Ev{kind = .Preedit})
		}
		if lp & 0x8 != 0 do append(&events, Ev{kind = .Preedit, text = strings.clone(ime_string(ctx, 0x8))}) // GCS_COMPSTR
		place_ime()
		return 0
	case 0x010E: // WM_IME_ENDCOMPOSITION
		append(&events, Ev{kind = .Preedit})
		return 0
	}
	return DefWindowProcW(h, msg, wp, lp)
}

@(private = "file")
ime_string :: proc(ctx: rawptr, which: u32) -> string {
	n := ImmGetCompositionStringW(ctx, which, nil, 0)
	if n <= 0 do return ""
	buf := make([]u16, n / 2 + 1, context.temp_allocator)
	ImmGetCompositionStringW(ctx, which, raw_data(buf), u32(n))
	s, _ := win.wstring_to_utf8(win.wstring(raw_data(buf)), int(n / 2), context.temp_allocator)
	return s
}

// The candidate list opens under the caret.
@(private = "file")
place_ime :: proc() {
	ctx := ImmGetContext(w.hwnd)
	if ctx == nil do return
	defer ImmReleaseContext(w.hwnd, ctx)
	x, y := i32(f32(w.ti_rect[0]) * w.scale), i32(f32(w.ti_rect[1]) * w.scale)
	hgt := i32(f32(w.ti_rect[3]) * w.scale)
	cf := COMPOSITIONFORM{style = 0x2, pos = {x, y}} // CFS_POINT
	ImmSetCompositionWindow(ctx, &cf)
	cand := CANDIDATEFORM{style = 0x80, pos = {x, y}, area = {x, y, x + 1, y + hgt}} // CFS_EXCLUDE
	ImmSetCandidateWindow(ctx, &cand)
}

// ---------------------------------------------------------------------------
// Setup and waiting

plat_init :: proc(title, app_id: string, width, height: i32) -> bool {
	win.SetProcessDpiAwarenessContext(win.DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2) // sharp text at 125 %, 150 %…
	inst := GetModuleHandleW(nil)
	w.arrow = rawptr(win.LoadCursorW(nil, transmute(win.LPCWSTR)uintptr(32512))) // IDC_ARROW
	w.ibeam = rawptr(win.LoadCursorW(nil, transmute(win.LPCWSTR)uintptr(32513))) // IDC_IBEAM
	cls := WNDCLASSEXW {
		size       = size_of(WNDCLASSEXW), // no CS_DBLCLKS: every click comes as a down, we count them
		wndproc    = rawptr(wndproc),
		instance   = inst,
		cursor     = w.arrow,
		class_name = win.L("AmeFileManager"),
	}
	if RegisterClassExW(&cls) == 0 do return false
	// popup + taskbar button; no system frame (we draw our own title bar and edges)
	style := u32(0x80000000 | 0x00080000 | 0x00020000 | 0x00010000) // WS_POPUP | WS_SYSMENU | WS_MINIMIZEBOX | WS_MAXIMIZEBOX
	ex := u32(0x00080000 | 0x00040000) // WS_EX_LAYERED | WS_EX_APPWINDOW
	w.hwnd = CreateWindowExW(ex, win.L("AmeFileManager"), win.utf8_to_wstring(title), style, min(i32), min(i32), width, height, nil, nil, inst, nil) // CW_USEDEFAULT
	if w.hwnd == nil do return false
	w.scale = f32(GetDpiForWindow(w.hwnd)) / 96
	if w.scale <= 0 do w.scale = 1
	if w.scale != 1 { // CreateWindow took logical px: grow to the monitor's scale
		r: win.RECT
		GetWindowRect(w.hwnd, &r)
		SetWindowPos(w.hwnd, nil, r.left, r.top, i32(f32(width) * w.scale), i32(f32(height) * w.scale), 0x0004 | 0x0010)
	}
	OleInitialize(nil) // dragging out (DoDragDrop) needs OLE on this thread
	DragAcceptFiles(w.hwnd, true) // drops from other apps (and our own OLE drag coming back)
	ImmAssociateContextEx(w.hwnd, nil, 0) // no input method until a text field asks (plat_text_input)
	w.cf_effect = RegisterClipboardFormatW(win.L("Preferred DropEffect"))
	w.cf_png = RegisterClipboardFormatW(win.L("PNG"))
	w.redraw = true
	return true
}

@(private = "file") shown: bool

plat_wait :: proc(timeout_ms: int, extra: []Wfd = nil) -> (alive, redraw, timed_out: bool) {
	if w.ole_pending do ole_drag() // the frame without the ghost is on screen now
	if len(events) == 0 && !w.redraw {
		handles: [63]win.HANDLE
		n := 0
		for e in extra do if e >= 0 && n < len(handles) { // shortcut: at most 63 at once (MAXIMUM_WAIT_OBJECTS - 1)
			handles[n] = win.HANDLE(uintptr(e))
			n += 1
		}
		ms := u32(timeout_ms) if timeout_ms >= 0 else win.INFINITE
		r := MsgWaitForMultipleObjectsEx(u32(n), &handles[0], ms, 0x04FF, 0x0004) // QS_ALLINPUT, MWMO_INPUTAVAILABLE
		timed_out = r == 0x102 // WAIT_TIMEOUT
	}
	msg: MSG
	for PeekMessageW(&msg, nil, 0, 0, 1) { // PM_REMOVE
		if msg.message == 0x0012 { // WM_QUIT
			w.closed = true
			break
		}
		TranslateMessage(&msg)
		DispatchMessageW(&msg)
	}
	redraw, w.redraw = w.redraw, false
	return true, redraw, timed_out
}

plat_error :: proc() -> string {return "the window went away"}
plat_closed :: proc() -> bool {return w.closed}
plat_can_draw :: proc() -> bool {return !w.hidden}
plat_visible :: proc() -> bool {return !w.hidden}
plat_scale :: proc() -> f32 {return w.scale}

plat_set_title :: proc(title: string) {
	if w.hwnd != nil do SetWindowTextW(w.hwnd, win.utf8_to_wstring(title, context.temp_allocator))
}

// ---------------------------------------------------------------------------
// Frames

plat_begin :: proc() -> (buf: ^Shm_Buf, bw, bh: i32) {
	r: win.RECT
	GetClientRect(w.hwnd, &r)
	bw, bh = r.right - r.left, r.bottom - r.top
	if bw <= 0 || bh <= 0 do return nil, 0, 0
	if bw != w.buf_w || bh != w.buf_h {
		for &g, i in w.gdi {
			if g.dc != nil {DeleteDC(g.dc); DeleteObject(g.bmp)}
			bi := BITMAPINFOHEADER{size = size_of(BITMAPINFOHEADER), width = bw, height = -bh, planes = 1, bit_count = 32} // top-down BGRA
			bits: rawptr
			g.bmp = CreateDIBSection(nil, &bi, 0, &bits, nil, 0)
			g.dc = CreateCompatibleDC(nil)
			SelectObject(g.dc, g.bmp)
			w.bufs[i] = Shm_Buf{px = ([^]u32)(bits)}
		}
		w.buf_w, w.buf_h, w.last = bw, bh, nil
	}
	for &b in w.bufs do if &b != w.last do return &b, bw, bh
	return &w.bufs[0], bw, bh
}

plat_last :: proc() -> ^Shm_Buf {return w.last}

plat_present :: proc(b: ^Shm_Buf, d: ^Damage = nil) {
	i := 0 if b == &w.bufs[0] else 1
	size := SIZE{w.buf_w, w.buf_h}
	src := POINT{}
	blend := BLENDFUNCTION{0, 0, 255, 1} // AC_SRC_OVER, AC_SRC_ALPHA: premultiplied, like ours
	info := ULW_INFO{size = size_of(ULW_INFO), psize = &size, src = w.gdi[i].dc, pt_src = &src, blend = &blend, flags = 0x2} // ULW_ALPHA
	dirty: win.RECT
	if d != nil && d.n > 0 && w.last != nil { // only what changed (one rectangle around it all)
		dirty = {d.r[0][0], d.r[0][1], d.r[0][2], d.r[0][3]}
		for k in 1 ..< d.n {
			dirty.left, dirty.top = min(dirty.left, d.r[k][0]), min(dirty.top, d.r[k][1])
			dirty.right, dirty.bottom = max(dirty.right, d.r[k][2]), max(dirty.bottom, d.r[k][3])
		}
		info.dirty = &dirty
	}
	UpdateLayeredWindowIndirect(w.hwnd, &info)
	w.last = b
	if !shown {
		shown = true
		ShowWindow(w.hwnd, 5) // SW_SHOW: after the first frame, so it never flashes empty
	}
}

// Window moves and edge resizes: the system's own loops, started as if on the frame.
plat_move :: proc() {
	ReleaseCapture()
	SendMessageW(w.hwnd, 0x00A1, 2, 0) // WM_NCLBUTTONDOWN, HTCAPTION
}

plat_resize :: proc(e: Edge) {
	ht: uintptr
	switch e {
	case .Left:         ht = 10
	case .Right:        ht = 11
	case .Top:          ht = 12
	case .Top_Left:     ht = 13
	case .Top_Right:    ht = 14
	case .Bottom:       ht = 15
	case .Bottom_Left:  ht = 16
	case .Bottom_Right: ht = 17
	}
	ReleaseCapture()
	SendMessageW(w.hwnd, 0x00A1, ht, 0)
}

plat_text_input :: proc(on: bool, rect: [4]i32) {
	moved := rect != w.ti_rect
	w.ti_rect = rect
	if on != w.ti_on {
		w.ti_on = on
		ImmAssociateContextEx(w.hwnd, nil, 0x10 if on else 0) // IACE_DEFAULT: the input method; 0: none
	}
	if on && moved do place_ime()
}

plat_cursor_text :: proc(on: bool) {
	SetCursor(w.ibeam if on else w.arrow)
}

// ---------------------------------------------------------------------------
// Clipboard: CF_HDROP for files (with Explorer's "Preferred DropEffect" saying cut or copy)

@(private = "file")
global_of :: proc(data: []u8) -> win.HANDLE {
	g := GlobalAlloc(0x0002, uint(len(data))) // GMEM_MOVEABLE
	if g == nil do return nil
	copy(([^]u8)(GlobalLock(g))[:len(data)], data)
	GlobalUnlock(g)
	return g
}

@(private = "file")
utf16z :: proc(s: string) -> []u16 {
	out := make([]u16, len(s) + 1, context.temp_allocator)
	n := utf16.encode_string(out, s)
	return out[:n + 1]
}

@(private = "file")
put_text :: proc(text: string) {
	u := utf16z(text)
	if g := global_of(([^]u8)(raw_data(u))[:len(u) * 2]); g != nil do SetClipboardData(13, g) // CF_UNICODETEXT
}

plat_set_clipboard_files :: proc(paths: []string, cut: bool) {
	if !OpenClipboard(w.hwnd) do return
	defer CloseClipboard()
	EmptyClipboard()
	list := make([dynamic]u16, context.temp_allocator)
	for p in paths {
		wp, _ := strings.replace_all(p, "/", "\\", context.temp_allocator)
		append(&list, ..utf16z(wp))
	}
	append(&list, 0)
	data := make([]u8, size_of(DROPFILES) + len(list) * 2, context.temp_allocator)
	(^DROPFILES)(raw_data(data))^ = {files = size_of(DROPFILES), wide = 1}
	copy(data[size_of(DROPFILES):], ([^]u8)(raw_data(list))[:len(list) * 2])
	if g := global_of(data); g != nil do SetClipboardData(15, g) // CF_HDROP
	effect := u32(2 if cut else 5) // DROPEFFECT_MOVE / COPY | LINK
	if g := global_of(([^]u8)(&effect)[:4]); g != nil do SetClipboardData(w.cf_effect, g)
	put_text(strings.join(paths, "\r\n", context.temp_allocator))
	w.clip_seq = GetClipboardSequenceNumber()
}

plat_set_clipboard_text :: proc(text: string) {
	if !OpenClipboard(w.hwnd) do return
	defer CloseClipboard()
	EmptyClipboard()
	put_text(text)
	w.clip_seq = GetClipboardSequenceNumber()
}

plat_clipboard_is_ours :: proc() -> bool {return w.clip_seq != 0 && GetClipboardSequenceNumber() == w.clip_seq}

plat_get_clipboard_text :: proc(allocator := context.temp_allocator) -> string {
	if !IsClipboardFormatAvailable(13) || !OpenClipboard(w.hwnd) do return ""
	defer CloseClipboard()
	g := GetClipboardData(13)
	if g == nil do return ""
	p := GlobalLock(g)
	defer GlobalUnlock(g)
	s, _ := win.wstring_to_utf8(win.wstring(p), int(GlobalSize(g) / 2), allocator)
	return strings.trim_right_null(s)
}

plat_get_clipboard_files :: proc(allocator := context.temp_allocator) -> (paths: [dynamic]string, cut, ok: bool) {
	paths = make([dynamic]string, allocator)
	if !IsClipboardFormatAvailable(15) || !OpenClipboard(w.hwnd) do return
	defer CloseClipboard()
	if g := GetClipboardData(15); g != nil {
		n := DragQueryFileW(g, 0xFFFFFFFF, nil, 0)
		for i in 0 ..< n {
			buf: [1024]u16
			l := DragQueryFileW(g, i, &buf[0], len(buf))
			s, _ := win.wstring_to_utf8(win.wstring(&buf[0]), int(l), allocator)
			append(&paths, s)
		}
	}
	if g := GetClipboardData(w.cf_effect); g != nil && GlobalSize(g) >= 4 {
		effect := (^u32)(GlobalLock(g))^
		GlobalUnlock(g)
		cut = effect & 2 != 0 && effect & 1 == 0 // move, not copy
	}
	return paths, cut, len(paths) > 0
}

// shortcut: only PNG (what browsers and most screenshot tools also offer); a bare CF_DIB isn't converted.
plat_get_clipboard_image :: proc() -> []u8 {
	if plat_clipboard_is_ours() || !IsClipboardFormatAvailable(w.cf_png) || !OpenClipboard(w.hwnd) do return nil
	defer CloseClipboard()
	g := GetClipboardData(w.cf_png)
	if g == nil do return nil
	n := GlobalSize(g)
	out := make([]u8, int(n))
	copy(out, ([^]u8)(GlobalLock(g))[:n])
	GlobalUnlock(g)
	return out
}

// ---------------------------------------------------------------------------
// Our drag: inside the window we draw it ourselves (folders, tabs, the sidebar); once it
// leaves, the system carries it on with DoDragDrop. The data object is the shell's own
// (SHCreateDataObject over the files), so Explorer, the desktop and other apps get exactly
// what a drag from Explorer gives them, and Explorer itself does the move or copy.

@(private = "file")
Drop_Source :: struct {
	vtbl: ^Drop_Source_Vtbl,
}
@(private = "file")
Drop_Source_Vtbl :: struct {
	query_interface:     proc "system" (this: ^Drop_Source, riid: ^win.GUID, out: ^rawptr) -> i32,
	add_ref, release:    proc "system" (this: ^Drop_Source) -> u32,
	query_continue_drag: proc "system" (this: ^Drop_Source, esc: win.BOOL, keys: u32) -> i32,
	give_feedback:       proc "system" (this: ^Drop_Source, effect: u32) -> i32,
}
@(private = "file")
source_vtbl := Drop_Source_Vtbl {
	query_interface = proc "system" (this: ^Drop_Source, riid: ^win.GUID, out: ^rawptr) -> i32 {
		IID_IUNKNOWN :: win.GUID{0x00000000, 0x0000, 0x0000, {0xC0, 0, 0, 0, 0, 0, 0, 0x46}}
		IID_IDROPSOURCE :: win.GUID{0x00000121, 0x0000, 0x0000, {0xC0, 0, 0, 0, 0, 0, 0, 0x46}}
		if riid^ == IID_IUNKNOWN || riid^ == IID_IDROPSOURCE {
			out^ = this
			return 0
		}
		out^ = nil
		return i32(-2147467262) // E_NOINTERFACE
	},
	add_ref = proc "system" (this: ^Drop_Source) -> u32 {return 1}, // lives as long as the drag (static)
	release = proc "system" (this: ^Drop_Source) -> u32 {return 1},
	query_continue_drag = proc "system" (this: ^Drop_Source, esc: win.BOOL, keys: u32) -> i32 {
		if esc do return 0x00040101 // DRAGDROP_S_CANCEL
		if keys & 0x1 == 0 do return 0x00040100 // left button up: DRAGDROP_S_DROP
		return 0
	},
	give_feedback = proc "system" (this: ^Drop_Source, effect: u32) -> i32 {
		return 0x00040102 // DRAGDROP_S_USEDEFAULTCURSORS
	},
}
@(private = "file") source := Drop_Source{&source_vtbl}

// IDragSourceHelper: the ghost follows the pointer over other windows too.
@(private = "file")
Drag_Helper :: struct {
	vtbl: ^struct {
		query_interface:        rawptr,
		add_ref:                rawptr,
		release:                proc "system" (this: ^Drag_Helper) -> u32,
		initialize_from_bitmap: proc "system" (this: ^Drag_Helper, img: ^SHDRAGIMAGE, data: rawptr) -> i32,
		initialize_from_window: rawptr,
	},
}
@(private = "file")
SHDRAGIMAGE :: struct {
	size:   SIZE,
	offset: POINT,
	bitmap: win.HANDLE,
	key:    u32,
}

@(private = "file")
data_object :: proc(paths: []string) -> rawptr {
	pidls := make([dynamic]rawptr, context.temp_allocator)
	defer for p in pidls do win.CoTaskMemFree(p)
	for p in paths {
		wp, _ := strings.replace_all(p, "/", "\\", context.temp_allocator)
		pidl: rawptr
		if SHParseDisplayName(win.utf8_to_wstring(wp, context.temp_allocator), nil, &pidl, 0, nil) >= 0 && pidl != nil do append(&pidls, pidl)
	}
	if len(pidls) == 0 do return nil
	IID_IDATAOBJECT := win.GUID{0x0000010e, 0x0000, 0x0000, {0xC0, 0, 0, 0, 0, 0, 0, 0x46}}
	obj: rawptr
	if SHCreateDataObject(nil, u32(len(pidls)), raw_data(pidls), nil, &IID_IDATAOBJECT, &obj) < 0 do return nil
	return obj // absolute pidls with no parent folder: the shell resolves each from the desktop
}

@(private = "file")
set_drag_image :: proc(data: rawptr) {
	if len(w.drag_icon) == 0 do return
	CLSID_DRAGDROPHELPER := win.GUID{0x4657278A, 0x411B, 0x11D2, {0x83, 0x9A, 0x00, 0xC0, 0x4F, 0xD9, 0x18, 0xD0}}
	IID_IDRAGSOURCEHELPER := win.GUID{0xDE5BF786, 0x477A, 0x11D2, {0x83, 0x9D, 0x00, 0xC0, 0x4F, 0xD9, 0x18, 0xD0}}
	helper: ^Drag_Helper
	if win.CoCreateInstance(&CLSID_DRAGDROPHELPER, nil, 0x1, &IID_IDRAGSOURCEHELPER, (^rawptr)(&helper)) < 0 || helper == nil do return // CLSCTX_INPROC_SERVER
	defer helper.vtbl.release(helper)
	bi := BITMAPINFOHEADER{size = size_of(BITMAPINFOHEADER), width = w.drag_iw, height = -w.drag_ih, planes = 1, bit_count = 32}
	bits: rawptr
	bmp := CreateDIBSection(nil, &bi, 0, &bits, nil, 0)
	if bmp == nil do return
	copy(([^]u32)(bits)[:len(w.drag_icon)], w.drag_icon) // premultiplied BGRA, as the helper wants
	img := SHDRAGIMAGE{size = {w.drag_iw, w.drag_ih}, offset = {w.drag_iw / 2, w.drag_ih / 2}, bitmap = bmp, key = 0xFFFFFFFF} // CLR_NONE
	if helper.vtbl.initialize_from_bitmap(helper, &img, data) < 0 do DeleteObject(bmp) // on success the helper owns it
}

@(private = "file")
ole_drag :: proc() {
	w.ole_pending = false
	if GetKeyState(0x01) >= 0 { // the button went up meanwhile: nothing to carry
		drag_end()
		return
	}
	data := data_object(strings.split(w.drag_paths, "\n", context.temp_allocator))
	if data == nil {
		drag_end()
		return
	}
	defer (^win.IUnknown)(data)->Release()
	set_drag_image(data)
	ReleaseCapture()
	effect: u32
	DoDragDrop(data, &source, 0x1 | 0x2 | 0x4, &effect) // copy, move, link: the target chooses
	// dropped back on our own window: that WM_DROPFILES is waiting in the queue; take it while
	// the drag is still ours, so it counts as our own drop (move within a drive), not a stranger's
	msg: MSG
	if PeekMessageW(&msg, w.hwnd, 0x0233, 0x0233, 1) do DispatchMessageW(&msg) // PM_REMOVE
	drag_end()
}

plat_start_drag :: proc(paths: []string, icon: []u32 = nil, iw: i32 = 0, ih: i32 = 0) {
	if w.dragging || len(paths) == 0 do return
	w.dragging, w.drag_inside = true, true
	w.drag_paths = strings.join(paths, "\n")
	if len(icon) == int(iw * ih) && iw > 0 {
		w.drag_icon = make([]u32, len(icon))
		copy(w.drag_icon, icon)
		w.drag_iw, w.drag_ih = iw, ih
	}
	SetCapture(w.hwnd)
}

plat_dragging :: proc() -> bool {return w.dragging}
plat_drag_icon_show :: proc(on: bool) {} // outside the window the drag helper shows it
