package main

// macOS window: AppKit through the Objective-C runtime (one NSView subclass registered at
// start), frames handed to its Core Animation layer as CGImages, NSTextInputClient for the
// input methods, NSPasteboard and NSDragging for files. Links only system frameworks.

import "base:intrinsics"
import "base:runtime"
import "core:c"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:thread"
import objc "core:sys/darwin/ObjectiveC"

foreign import appkit "system:AppKit.framework"
foreign import quartz "system:QuartzCore.framework"
foreign import cg "system:CoreGraphics.framework"

@(objc_class = "NSObject")
Obj :: struct {using _: intrinsics.objc_object}

@(private = "file") send :: intrinsics.objc_send
@(private = "file") NIL: ^Obj

NSPoint :: struct {x, y: f64}
NSSize :: struct {w, h: f64}
NSRect :: struct {origin: NSPoint, size: NSSize}
NSRange :: struct {location, length: uint}

@(default_calling_convention = "c")
foreign cg {
	CGColorSpaceCreateDeviceRGB :: proc() -> rawptr ---
	CGBitmapContextCreate :: proc(data: rawptr, w, h, bits, bytes_per_row: c.size_t, space: rawptr, info: u32) -> rawptr ---
	CGBitmapContextCreateImage :: proc(ctx: rawptr) -> rawptr ---
	CGImageRelease :: proc(img: rawptr) ---
	CGContextRelease :: proc(ctx: rawptr) ---
}
@(private = "file") BGRA_PREMUL :: 2 | 2 << 12 // kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little: our pixels as they are

@(private = "file") _keep_linked := [2]rawptr{rawptr(appkit_anchor), rawptr(quartz_anchor)}
@(default_calling_convention = "c")
foreign appkit {@(link_name = "NSApplicationMain") appkit_anchor :: proc(argc: c.int, argv: rawptr) -> c.int ---}
@(default_calling_convention = "c")
foreign quartz {@(link_name = "CACurrentMediaTime") quartz_anchor :: proc() -> f64 ---}

@(private = "file")
cls :: proc(name: cstring) -> ^Obj {return (^Obj)(objc.objc_lookUpClass(name))}

@(private = "file")
nsstr :: proc(s: string) -> ^Obj {
	return send(^Obj, cls("NSString"), "stringWithUTF8String:", strings.clone_to_cstring(s, context.temp_allocator))
}

@(private = "file")
odin_str :: proc(s: ^Obj, allocator := context.temp_allocator) -> string {
	if s == nil do return ""
	str := s
	if send(bool, s, "isKindOfClass:", cls("NSAttributedString")) do str = send(^Obj, s, "string")
	cs := send(cstring, str, "UTF8String")
	return strings.clone_from_cstring(cs, allocator) if cs != nil else ""
}

@(private = "file")
Buf :: struct {
	ctx: rawptr, // CGBitmapContext over Shm_Buf.px
	mem: []u32,
}

@(private = "file")
M :: struct {
	app, win, view, layer:  ^Obj,
	space:                  rawptr,
	scale:                  f32,
	closed, hidden, redraw: bool,
	mods:                   Mods,
	last_down:              ^Obj, // retained: performWindowDrag / dragging sessions need the event
	bufs:                   [2]Shm_Buf,
	cb:                     [2]Buf,
	buf_w, buf_h:           i32,
	last:                   ^Shm_Buf,
	// text input
	ti_on:                  bool,
	ti_rect:                [4]i32,
	marked:                 string,
	key_sym:                u32, // the key being interpreted (doCommandBySelector: sends it on)
	// clipboard: macOS has no "cut" for files, so remember whether our own copy was one
	clip_count:             int,
	clip_cut:               bool,
	// drag and drop
	dragging:               bool,
	drop_paths:             [dynamic]string,
	// waking the event loop for file descriptors (watchers, children, terminals)
	wake_mu:                sync.Mutex,
	wake_fds:               [dynamic]posix.FD,
	ctrl:                   [2]posix.FD,
	waker:                  ^thread.Thread,
}
@(private = "file") m: M

// ---------------------------------------------------------------------------
// The view class

@(private = "file")
add :: proc(class: objc.Class, sel: cstring, p: rawptr, types: cstring) {
	objc.class_addMethod(class, objc.sel_registerName(sel), transmute(objc.IMP)p, types)
}

@(private = "file")
point_of :: proc(self: ^Obj, ev: ^Obj) -> NSPoint {
	p := send(NSPoint, ev, "locationInWindow")
	return send(NSPoint, self, "convertPoint:fromView:", p, NIL) // flipped view: top-left origin, points = logical px
}

@(private = "file")
mods_of :: proc(flags: uint) -> Mods {
	r: Mods
	if flags & (1 << 17) != 0 do r += {.Shift}
	if flags & (1 << 18 | 1 << 20) != 0 do r += {.Ctrl} // Control or Command: Cmd+C copies, as on a Mac
	if flags & (1 << 19) != 0 do r += {.Alt} // Option
	return r
}

// keyCode → the X keysyms the app uses everywhere.
@(private = "file")
keysym_of :: proc(ev: ^Obj) -> u32 {
	code := send(u16, ev, "keyCode")
	switch code {
	case 36:  return K_RETURN
	case 76:  return K_KP_ENTER
	case 48:  return K_ISO_LEFT_TAB if .Shift in m.mods else K_TAB
	case 51:  return K_BACKSPACE
	case 117: return K_DELETE
	case 53:  return K_ESCAPE
	case 115: return K_HOME
	case 119: return K_END
	case 116: return K_PAGEUP
	case 121: return K_PAGEDOWN
	case 123: return K_LEFT
	case 124: return K_RIGHT
	case 125: return K_DOWN
	case 126: return K_UP
	case 110: return K_MENU
	case 114: return 0xff63 // Help / Insert
	case 122: return 0xffbe // F1
	case 120: return 0xffbf
	case 99:  return 0xffc0
	case 118: return 0xffc1
	case 96:  return 0xffc2
	case 97:  return 0xffc3
	case 98:  return 0xffc4
	case 100: return 0xffc5
	case 101: return 0xffc6
	case 109: return 0xffc7
	case 103: return 0xffc8
	case 111: return 0xffc9 // F12
	}
	chars := odin_str(send(^Obj, ev, "charactersIgnoringModifiers"))
	for r in chars {
		if r >= 'A' && r <= 'Z' do return u32(r + 32)
		return u32(r)
	}
	return 0
}

@(private = "file")
key_down :: proc "c" (self: ^Obj, cmd: objc.SEL, ev: ^Obj) {
	context = runtime.default_context()
	m.mods = mods_of(send(uint, ev, "modifierFlags"))
	m.key_sym = keysym_of(ev)
	if m.ti_on && .Ctrl not_in m.mods { // typing into a field: dead keys and input methods first
		arr := send(^Obj, cls("NSArray"), "arrayWithObject:", ev)
		send(nil, self, "interpretKeyEvents:", arr)
		return
	}
	e := Ev{kind = .Key, key = m.key_sym, mods = m.mods}
	if m.mods & {.Ctrl, .Alt} == {} {
		t := odin_str(send(^Obj, ev, "characters"))
		if len(t) > 0 && t[0] >= 0x20 && t[0] != 0x7f && m.key_sym < 0xf000 do e.text = strings.clone(t)
	}
	append(&events, e)
	free_all(context.temp_allocator)
}

@(private = "file")
flags_changed :: proc "c" (self: ^Obj, cmd: objc.SEL, ev: ^Obj) {
	context = runtime.default_context()
	m.mods = mods_of(send(uint, ev, "modifierFlags"))
}

@(private = "file")
mouse :: proc(self: ^Obj, ev: ^Obj, kind: Ev_Kind, button: u8) {
	p := point_of(self, ev)
	m.mods = mods_of(send(uint, ev, "modifierFlags"))
	e := Ev{kind = kind, x = f32(p.x), y = f32(p.y), button = button, mods = m.mods}
	if kind == .Down {
		e.clicks = u8(clamp(send(int, ev, "clickCount"), 1, 255))
		if m.last_down != nil do send(nil, m.last_down, "release")
		m.last_down = send(^Obj, ev, "retain")
	}
	append(&events, e)
}

@(private = "file")
button_of :: proc(ev: ^Obj) -> u8 {
	switch send(int, ev, "buttonNumber") {
	case 2: return 2
	case 3: return 8 // back
	case 4: return 9 // forward
	}
	return 0
}

@(private = "file") m_down :: proc "c" (self: ^Obj, cmd: objc.SEL, ev: ^Obj) {context = runtime.default_context(); mouse(self, ev, .Down, 1)}
@(private = "file") m_up :: proc "c" (self: ^Obj, cmd: objc.SEL, ev: ^Obj) {context = runtime.default_context(); mouse(self, ev, .Up, 1)}
@(private = "file") r_down :: proc "c" (self: ^Obj, cmd: objc.SEL, ev: ^Obj) {context = runtime.default_context(); mouse(self, ev, .Down, 3)}
@(private = "file") r_up :: proc "c" (self: ^Obj, cmd: objc.SEL, ev: ^Obj) {context = runtime.default_context(); mouse(self, ev, .Up, 3)}
@(private = "file") o_down :: proc "c" (self: ^Obj, cmd: objc.SEL, ev: ^Obj) {
	context = runtime.default_context()
	if b := button_of(ev); b != 0 do mouse(self, ev, .Down, b)
}
@(private = "file") o_up :: proc "c" (self: ^Obj, cmd: objc.SEL, ev: ^Obj) {
	context = runtime.default_context()
	if b := button_of(ev); b != 0 do mouse(self, ev, .Up, b)
}
@(private = "file") m_move :: proc "c" (self: ^Obj, cmd: objc.SEL, ev: ^Obj) {context = runtime.default_context(); mouse(self, ev, .Motion, 0)}
@(private = "file") m_exit :: proc "c" (self: ^Obj, cmd: objc.SEL, ev: ^Obj) {
	context = runtime.default_context()
	append(&events, Ev{kind = .Motion, x = -1, y = -1, mods = m.mods})
}

@(private = "file")
scroll :: proc "c" (self: ^Obj, cmd: objc.SEL, ev: ^Obj) {
	context = runtime.default_context()
	p := point_of(self, ev)
	dy, dx := send(f64, ev, "scrollingDeltaY"), send(f64, ev, "scrollingDeltaX")
	e := Ev{kind = .Wheel, x = f32(p.x), y = f32(p.y), mods = mods_of(send(uint, ev, "modifierFlags"))}
	if send(bool, ev, "hasPreciseScrollingDeltas") { // trackpad: pixels
		e.wheel, e.hwheel = f32(dy / 10), f32(-dx)
	} else { // wheel: lines
		e.wheel, e.hwheel = f32(dy), f32(-dx * 10)
	}
	phase := send(uint, ev, "phase")
	if phase & (8 | 16) != 0 do e.wheel, e.hwheel = 0, 0 // ended / cancelled: fingers lifted
	if e.wheel != 0 || e.hwheel != 0 || phase & (8 | 16) != 0 do append(&events, e)
}

@(private = "file") yes :: proc "c" (self: ^Obj, cmd: objc.SEL) -> bool {return true}
@(private = "file") yes1 :: proc "c" (self: ^Obj, cmd: objc.SEL, a: ^Obj) -> bool {return true}

// --- NSTextInputClient

@(private = "file")
has_marked :: proc "c" (self: ^Obj, cmd: objc.SEL) -> bool {return len(m.marked) > 0}
@(private = "file")
marked_range :: proc "c" (self: ^Obj, cmd: objc.SEL) -> NSRange {
	return {0, uint(len(m.marked))} if len(m.marked) > 0 else {max(uint), 0} // NSNotFound
}
@(private = "file")
selected_range :: proc "c" (self: ^Obj, cmd: objc.SEL) -> NSRange {return {0, 0}}
@(private = "file")
set_marked :: proc "c" (self: ^Obj, cmd: objc.SEL, str: ^Obj, sel, rep: NSRange) {
	context = runtime.default_context()
	delete(m.marked)
	m.marked = odin_str(str, context.allocator)
	append(&events, Ev{kind = .Preedit, text = strings.clone(m.marked)})
}
@(private = "file")
unmark :: proc "c" (self: ^Obj, cmd: objc.SEL) {
	context = runtime.default_context()
	delete(m.marked)
	m.marked = ""
	append(&events, Ev{kind = .Preedit})
}
@(private = "file")
valid_attrs :: proc "c" (self: ^Obj, cmd: objc.SEL) -> ^Obj {context = runtime.default_context(); return send(^Obj, cls("NSArray"), "array")}
@(private = "file")
attributed_sub :: proc "c" (self: ^Obj, cmd: objc.SEL, r: NSRange, actual: ^NSRange) -> ^Obj {return nil}
@(private = "file")
insert_text :: proc "c" (self: ^Obj, cmd: objc.SEL, str: ^Obj, rep: NSRange) {
	context = runtime.default_context()
	if len(m.marked) > 0 {
		delete(m.marked)
		m.marked = ""
		append(&events, Ev{kind = .Preedit})
	}
	t := odin_str(str)
	if len(t) > 0 && t[0] >= 0x20 && t[0] != 0x7f do append(&events, Ev{kind = .Text, text = strings.clone(t)})
}
@(private = "file")
char_index :: proc "c" (self: ^Obj, cmd: objc.SEL, p: NSPoint) -> uint {return max(uint)}
// The caret, in screen coordinates: where the input method opens its candidate window.
@(private = "file")
first_rect :: proc "c" (self: ^Obj, cmd: objc.SEL, r: NSRange, actual: ^NSRange) -> NSRect {
	rr := NSRect{{f64(m.ti_rect[0]), f64(m.ti_rect[1])}, {f64(m.ti_rect[2]), f64(m.ti_rect[3])}}
	in_win := send(NSRect, self, "convertRect:toView:", rr, NIL)
	return send(NSRect, m.win, "convertRectToScreen:", in_win)
}
// Return, arrows, Backspace… while typing: the key the app knows.
@(private = "file")
do_command :: proc "c" (self: ^Obj, cmd: objc.SEL, sel: objc.SEL) {
	context = runtime.default_context()
	if m.key_sym != 0 do append(&events, Ev{kind = .Key, key = m.key_sym, mods = m.mods})
}

// --- dragging (destination and source)

@(private = "file")
drop_op :: proc(info: ^Obj) -> uint {
	own := send(^Obj, info, "draggingSource") == m.view
	m.mods = mods_of(send(uint, cls("NSEvent"), "modifierFlags"))
	move := own != (.Alt in m.mods || .Ctrl in m.mods) // ours: move unless Option; others': copy unless Option / Cmd
	return 16 if move else 1 // NSDragOperationMove / Copy
}

@(private = "file")
drag_over :: proc "c" (self: ^Obj, cmd: objc.SEL, info: ^Obj) -> uint {
	context = runtime.default_context()
	p := send(NSPoint, self, "convertPoint:fromView:", send(NSPoint, info, "draggingLocation"), NIL)
	append(&events, Ev{kind = .Dnd_Motion, x = f32(p.x), y = f32(p.y), mods = m.mods})
	return drop_op(info)
}
@(private = "file")
drag_exit :: proc "c" (self: ^Obj, cmd: objc.SEL, info: ^Obj) {
	context = runtime.default_context()
	append(&events, Ev{kind = .Dnd_Leave})
}
@(private = "file")
file_urls :: proc(pb: ^Obj) -> [dynamic]string {
	out := make([dynamic]string, context.temp_allocator)
	classes := send(^Obj, cls("NSArray"), "arrayWithObject:", cls("NSURL"))
	yes := send(^Obj, cls("NSNumber"), "numberWithBool:", bool(true))
	opts := send(^Obj, cls("NSDictionary"), "dictionaryWithObject:forKey:", yes, nsstr("NSPasteboardURLReadingFileURLsOnlyKey"))
	urls := send(^Obj, pb, "readObjectsForClasses:options:", classes, opts)
	if urls == nil do return out
	for i in 0 ..< send(uint, urls, "count") {
		u := send(^Obj, urls, "objectAtIndex:", i)
		append(&out, odin_str(send(^Obj, u, "path")))
	}
	return out
}
@(private = "file")
perform_drop :: proc "c" (self: ^Obj, cmd: objc.SEL, info: ^Obj) -> bool {
	context = runtime.default_context()
	paths := file_urls(send(^Obj, info, "draggingPasteboard"))
	if len(paths) == 0 do return false
	append(&events, Ev{kind = .Dnd_Drop, text = strings.join(paths[:], "\n"), button = 2 if drop_op(info) == 16 else 1})
	return true
}
@(private = "file")
source_mask :: proc "c" (self: ^Obj, cmd: objc.SEL, session: ^Obj, ctx: int) -> uint {return 1 | 16}
@(private = "file")
drag_ended :: proc "c" (self: ^Obj, cmd: objc.SEL, session: ^Obj, p: NSPoint, op: uint) {
	context = runtime.default_context()
	m.dragging = false
	append(&events, Ev{kind = .Drag_End})
}

// --- window delegate (the view is its own window's delegate)

@(private = "file")
should_close :: proc "c" (self: ^Obj, cmd: objc.SEL, sender: ^Obj) -> bool {
	m.closed = true
	return false // the app's loop ends and tears down
}
@(private = "file")
resized :: proc "c" (self: ^Obj, cmd: objc.SEL, n: ^Obj) {
	m.scale = f32(send(f64, m.win, "backingScaleFactor"))
	m.redraw = true
}
@(private = "file")
occlusion :: proc "c" (self: ^Obj, cmd: objc.SEL, n: ^Obj) {
	m.hidden = send(uint, m.win, "occlusionState") & 2 == 0 // NSWindowOcclusionStateVisible
	if !m.hidden do m.redraw = true
}
@(private = "file")
became_key :: proc "c" (self: ^Obj, cmd: objc.SEL, n: ^Obj) {
	context = runtime.default_context()
	append(&events, Ev{kind = .Focus})
}
@(private = "file")
resigned_key :: proc "c" (self: ^Obj, cmd: objc.SEL, n: ^Obj) {
	context = runtime.default_context()
	append(&events, Ev{kind = .Focus, button = 1})
}

@(private = "file")
make_view_class :: proc() -> objc.Class {
	class := objc.objc_allocateClassPair(objc.objc_lookUpClass("NSView"), "AmeView", 0)
	add(class, "isFlipped", rawptr(yes), "c@:")
	add(class, "acceptsFirstResponder", rawptr(yes), "c@:")
	add(class, "acceptsFirstMouse:", rawptr(yes1), "c@:@")
	add(class, "keyDown:", rawptr(key_down), "v@:@")
	add(class, "flagsChanged:", rawptr(flags_changed), "v@:@")
	add(class, "mouseDown:", rawptr(m_down), "v@:@")
	add(class, "mouseUp:", rawptr(m_up), "v@:@")
	add(class, "rightMouseDown:", rawptr(r_down), "v@:@")
	add(class, "rightMouseUp:", rawptr(r_up), "v@:@")
	add(class, "otherMouseDown:", rawptr(o_down), "v@:@")
	add(class, "otherMouseUp:", rawptr(o_up), "v@:@")
	for s in ([]cstring{"mouseMoved:", "mouseDragged:", "rightMouseDragged:", "otherMouseDragged:"}) do add(class, s, rawptr(m_move), "v@:@")
	add(class, "mouseExited:", rawptr(m_exit), "v@:@")
	add(class, "scrollWheel:", rawptr(scroll), "v@:@")
	// NSTextInputClient
	add(class, "hasMarkedText", rawptr(has_marked), "c@:")
	add(class, "markedRange", rawptr(marked_range), "{_NSRange=QQ}@:")
	add(class, "selectedRange", rawptr(selected_range), "{_NSRange=QQ}@:")
	add(class, "setMarkedText:selectedRange:replacementRange:", rawptr(set_marked), "v@:@{_NSRange=QQ}{_NSRange=QQ}")
	add(class, "unmarkText", rawptr(unmark), "v@:")
	add(class, "validAttributesForMarkedText", rawptr(valid_attrs), "@@:")
	add(class, "attributedSubstringForProposedRange:actualRange:", rawptr(attributed_sub), "@@:{_NSRange=QQ}^{_NSRange=QQ}")
	add(class, "insertText:replacementRange:", rawptr(insert_text), "v@:@{_NSRange=QQ}")
	add(class, "characterIndexForPoint:", rawptr(char_index), "Q@:{CGPoint=dd}")
	add(class, "firstRectForCharacterRange:actualRange:", rawptr(first_rect), "{CGRect={CGPoint=dd}{CGSize=dd}}@:{_NSRange=QQ}^{_NSRange=QQ}")
	add(class, "doCommandBySelector:", rawptr(do_command), "v@::")
	// dragging
	add(class, "draggingEntered:", rawptr(drag_over), "Q@:@")
	add(class, "draggingUpdated:", rawptr(drag_over), "Q@:@")
	add(class, "draggingExited:", rawptr(drag_exit), "v@:@")
	add(class, "prepareForDragOperation:", rawptr(yes1), "c@:@")
	add(class, "performDragOperation:", rawptr(perform_drop), "c@:@")
	add(class, "draggingSession:sourceOperationMaskForDraggingContext:", rawptr(source_mask), "Q@:@q")
	add(class, "draggingSession:endedAtPoint:operation:", rawptr(drag_ended), "v@:@{CGPoint=dd}Q")
	// window delegate
	add(class, "windowShouldClose:", rawptr(should_close), "c@:@")
	add(class, "windowDidResize:", rawptr(resized), "v@:@")
	add(class, "windowDidChangeBackingProperties:", rawptr(resized), "v@:@")
	add(class, "windowDidChangeOcclusionState:", rawptr(occlusion), "v@:@")
	add(class, "windowDidBecomeKey:", rawptr(became_key), "v@:@")
	add(class, "windowDidResignKey:", rawptr(resigned_key), "v@:@")
	for p in ([]cstring{"NSTextInputClient", "NSDraggingSource", "NSDraggingDestination", "NSWindowDelegate"}) {
		if proto := objc.objc_getProtocol(p); proto != nil do objc.class_addProtocol(class, proto)
	}
	objc.objc_registerClassPair(class)
	return class
}

// "ja-JP", "en-US"…: apps started from the Finder get no LANG.
system_language :: proc() -> string {
	pool := send(^Obj, cls("NSAutoreleasePool"), "new")
	defer send(nil, pool, "drain")
	langs := send(^Obj, cls("NSLocale"), "preferredLanguages")
	if langs == nil || send(uint, langs, "count") == 0 do return ""
	return odin_str(send(^Obj, langs, "objectAtIndex:", uint(0)))
}

// ---------------------------------------------------------------------------
// Setup and the event loop

plat_init :: proc(title, app_id: string, width, height: i32) -> bool {
	pool := send(^Obj, cls("NSAutoreleasePool"), "new")
	defer send(nil, pool, "drain")
	m.app = send(^Obj, cls("NSApplication"), "sharedApplication")
	if m.app == nil do return false
	send(nil, m.app, "setActivationPolicy:", int(0)) // regular app: Dock icon, menu bar
	view_class := (^Obj)(make_view_class())
	// full-size content without a visible title bar: we draw our own, the system keeps the
	// shadow, rounded corners and edge resizing
	style := uint(1 | 2 | 4 | 8 | 1 << 15) // titled, closable, miniaturizable, resizable, full-size content
	rect := NSRect{{200, 200}, {f64(width), f64(height)}}
	m.win = send(^Obj, send(^Obj, cls("NSWindow"), "alloc"), "initWithContentRect:styleMask:backing:defer:", rect, style, uint(2), bool(false))
	if m.win == nil do return false
	send(nil, m.win, "setTitlebarAppearsTransparent:", bool(true))
	send(nil, m.win, "setTitleVisibility:", int(1)) // hidden
	for b in 0 ..< 3 do send(nil, send(^Obj, m.win, "standardWindowButton:", uint(b)), "setHidden:", bool(true))
	send(nil, m.win, "setOpaque:", bool(false))
	send(nil, m.win, "setBackgroundColor:", send(^Obj, cls("NSColor"), "clearColor"))
	send(nil, m.win, "setAcceptsMouseMovedEvents:", bool(true))
	m.view = send(^Obj, send(^Obj, view_class, "alloc"), "initWithFrame:", NSRect{{0, 0}, {f64(width), f64(height)}})
	send(nil, m.view, "setWantsLayer:", bool(true))
	m.layer = send(^Obj, m.view, "layer")
	send(nil, m.layer, "setOpaque:", bool(false))
	send(nil, m.win, "setContentView:", m.view)
	send(nil, m.win, "setDelegate:", m.view)
	send(nil, m.win, "makeFirstResponder:", m.view)
	tracking := send(^Obj, send(^Obj, cls("NSTrackingArea"), "alloc"), "initWithRect:options:owner:userInfo:", NSRect{}, uint(0x01 | 0x02 | 0x80 | 0x200), m.view, NIL) // entered/exited, moved, always, visible rect
	send(nil, m.view, "addTrackingArea:", tracking)
	types := send(^Obj, cls("NSArray"), "arrayWithObject:", nsstr("public.file-url"))
	send(nil, m.view, "registerForDraggedTypes:", types)
	plat_set_title(title)
	m.space = CGColorSpaceCreateDeviceRGB()
	m.scale = f32(send(f64, m.win, "backingScaleFactor"))
	send(nil, m.app, "finishLaunching")
	send(nil, m.win, "makeKeyAndOrderFront:", NIL)
	send(nil, m.app, "activateIgnoringOtherApps:", bool(true))
	m.redraw = true
	// the waker: select() on the app's file descriptors (poll() can't watch ttys on macOS)
	if posix.pipe(&m.ctrl) != .OK do return false
	m.waker = thread.create_and_start(waker)
	return true
}

@(private = "file")
waker :: proc() {
	for {
		sync.mutex_lock(&m.wake_mu)
		fds := make([]posix.FD, len(m.wake_fds), context.temp_allocator)
		copy(fds, m.wake_fds[:])
		sync.mutex_unlock(&m.wake_mu)
		set: posix.fd_set
		posix.FD_ZERO(&set)
		posix.FD_SET(m.ctrl[0], &set)
		hi := m.ctrl[0]
		for fd in fds do if fd >= 0 && fd < posix.FD_SETSIZE {posix.FD_SET(fd, &set); hi = max(hi, fd)}
		if posix.select(c.int(hi) + 1, &set, nil, nil, nil) <= 0 do continue
		byte: [64]u8
		if posix.FD_ISSET(m.ctrl[0], &set) {
			posix.read(m.ctrl[0], &byte[0], len(byte)) // a new list: watch that instead
			free_all(context.temp_allocator)
			continue
		}
		// something is readable: wake the main loop, then wait until it has looked (it re-arms us)
		pool := send(^Obj, cls("NSAutoreleasePool"), "new")
		ev := send(^Obj, cls("NSEvent"), "otherEventWithType:location:modifierFlags:timestamp:windowNumber:context:subtype:data1:data2:", uint(15), NSPoint{}, uint(0), f64(0), int(0), NIL, i16(0x414d), int(0), int(0))
		send(nil, m.app, "postEvent:atStart:", ev, bool(false))
		send(nil, pool, "drain")
		posix.read(m.ctrl[0], &byte[0], len(byte))
		free_all(context.temp_allocator)
	}
}

plat_wait :: proc(timeout_ms: int, extra: []posix.FD = nil) -> (alive, redraw, timed_out: bool) {
	sync.mutex_lock(&m.wake_mu)
	clear(&m.wake_fds)
	append(&m.wake_fds, ..extra)
	sync.mutex_unlock(&m.wake_mu)
	one := u8(1)
	posix.write(m.ctrl[1], &one, 1) // re-arm the waker with the current list
	pool := send(^Obj, cls("NSAutoreleasePool"), "new")
	defer send(nil, pool, "drain")
	mode := nsstr("kCFRunLoopDefaultMode")
	if len(events) == 0 && !m.redraw {
		until := send(^Obj, cls("NSDate"), "distantFuture") if timeout_ms < 0 else send(^Obj, cls("NSDate"), "dateWithTimeIntervalSinceNow:", f64(timeout_ms) / 1000)
		ev := send(^Obj, m.app, "nextEventMatchingMask:untilDate:inMode:dequeue:", max(u64), until, mode, bool(true))
		timed_out = ev == nil
		if ev != nil do dispatch(ev)
	}
	past := send(^Obj, cls("NSDate"), "distantPast")
	for {
		ev := send(^Obj, m.app, "nextEventMatchingMask:untilDate:inMode:dequeue:", max(u64), past, mode, bool(true))
		if ev == nil do break
		dispatch(ev)
	}
	redraw, m.redraw = m.redraw, false
	return true, redraw, timed_out
}

@(private = "file")
dispatch :: proc(ev: ^Obj) {
	if send(uint, ev, "type") == 15 && send(i16, ev, "subtype") == 0x414d do return // the waker's
	send(nil, m.app, "sendEvent:", ev)
}

plat_error :: proc() -> string {return "the window system went away"}
plat_closed :: proc() -> bool {return m.closed}
plat_can_draw :: proc() -> bool {return !m.hidden}
plat_visible :: proc() -> bool {return !m.hidden}
plat_scale :: proc() -> f32 {return m.scale}

plat_set_title :: proc(title: string) {
	if m.win != nil do send(nil, m.win, "setTitle:", nsstr(title))
}

// ---------------------------------------------------------------------------
// Frames

plat_begin :: proc() -> (buf: ^Shm_Buf, bw, bh: i32) {
	b := send(NSRect, m.view, "bounds")
	bw, bh = i32(b.size.w * f64(m.scale) + 0.5), i32(b.size.h * f64(m.scale) + 0.5)
	if bw <= 0 || bh <= 0 do return nil, 0, 0
	if bw != m.buf_w || bh != m.buf_h {
		for &cb, i in m.cb {
			if cb.ctx != nil do CGContextRelease(cb.ctx)
			delete(cb.mem)
			cb.mem = make([]u32, int(bw) * int(bh))
			cb.ctx = CGBitmapContextCreate(raw_data(cb.mem), c.size_t(bw), c.size_t(bh), 8, c.size_t(bw) * 4, m.space, BGRA_PREMUL)
			m.bufs[i] = Shm_Buf{px = raw_data(cb.mem)}
		}
		m.buf_w, m.buf_h, m.last = bw, bh, nil
	}
	for &b in m.bufs do if &b != m.last do return &b, bw, bh
	return &m.bufs[0], bw, bh
}

plat_last :: proc() -> ^Shm_Buf {return m.last}

// The layer shows a CGImage of the buffer (copy-on-write: drawing the next frame into it
// leaves the one on screen alone).
plat_present :: proc(b: ^Shm_Buf, d: ^Damage = nil) {
	i := 0 if b == &m.bufs[0] else 1
	img := CGBitmapContextCreateImage(m.cb[i].ctx)
	if img == nil do return
	tx := cls("CATransaction")
	send(nil, tx, "begin")
	send(nil, tx, "setDisableActions:", bool(true)) // no cross-fade between frames
	send(nil, m.layer, "setContents:", (^Obj)(img))
	send(nil, m.layer, "setContentsScale:", f64(m.scale))
	send(nil, tx, "commit")
	CGImageRelease(img)
	m.last = b
}

plat_move :: proc() {
	if m.last_down != nil do send(nil, m.win, "performWindowDragWithEvent:", m.last_down)
}

plat_resize :: proc(e: Edge) {} // the window's own edges resize it

plat_text_input :: proc(on: bool, rect: [4]i32) {
	m.ti_rect = rect
	if on == m.ti_on do return
	m.ti_on = on
	if !on && len(m.marked) > 0 {
		send(nil, send(^Obj, m.view, "inputContext"), "discardMarkedText")
		delete(m.marked)
		m.marked = ""
	}
}

plat_cursor_text :: proc(on: bool) {
	@(static) was: bool
	if on == was do return
	was = on
	cur := send(^Obj, cls("NSCursor"), "IBeamCursor") if on else send(^Obj, cls("NSCursor"), "arrowCursor")
	send(nil, cur, "set")
}

// ---------------------------------------------------------------------------
// Clipboard

@(private = "file")
pasteboard :: proc() -> ^Obj {return send(^Obj, cls("NSPasteboard"), "generalPasteboard")}

@(private = "file")
url_array :: proc(paths: []string) -> ^Obj {
	arr := send(^Obj, cls("NSMutableArray"), "array")
	for p in paths do send(nil, arr, "addObject:", send(^Obj, cls("NSURL"), "fileURLWithPath:", nsstr(p)))
	return arr
}

plat_set_clipboard_files :: proc(paths: []string, cut: bool) {
	pool := send(^Obj, cls("NSAutoreleasePool"), "new")
	defer send(nil, pool, "drain")
	pb := pasteboard()
	send(int, pb, "clearContents")
	send(bool, pb, "writeObjects:", url_array(paths))
	m.clip_count, m.clip_cut = send(int, pb, "changeCount"), cut
}

plat_set_clipboard_text :: proc(text: string) {
	pool := send(^Obj, cls("NSAutoreleasePool"), "new")
	defer send(nil, pool, "drain")
	pb := pasteboard()
	send(int, pb, "clearContents")
	send(bool, pb, "setString:forType:", nsstr(text), nsstr("public.utf8-plain-text"))
	m.clip_count, m.clip_cut = send(int, pb, "changeCount"), false
}

plat_clipboard_is_ours :: proc() -> bool {return m.app != nil && send(int, pasteboard(), "changeCount") == m.clip_count}

plat_get_clipboard_text :: proc(allocator := context.temp_allocator) -> string {
	if m.app == nil do return ""
	return odin_str(send(^Obj, pasteboard(), "stringForType:", nsstr("public.utf8-plain-text")), allocator)
}

plat_get_clipboard_files :: proc(allocator := context.temp_allocator) -> (paths: [dynamic]string, cut, ok: bool) {
	if m.app == nil do return
	paths = make([dynamic]string, allocator)
	for p in file_urls(pasteboard()) do append(&paths, strings.clone(p, allocator))
	cut = m.clip_cut && plat_clipboard_is_ours()
	return paths, cut, len(paths) > 0
}

plat_get_clipboard_image :: proc() -> []u8 {
	if m.app == nil || plat_clipboard_is_ours() do return nil
	data := send(^Obj, pasteboard(), "dataForType:", nsstr("public.png"))
	if data == nil do return nil
	n := send(uint, data, "length")
	out := make([]u8, int(n))
	copy(out, ([^]u8)(send(rawptr, data, "bytes"))[:n])
	return out
}

// ---------------------------------------------------------------------------
// Our drag: an NSDraggingSession with the ghost as its image (the system draws it
// everywhere, so showing / hiding it over our window is not needed).

plat_start_drag :: proc(paths: []string, icon: []u32 = nil, iw: i32 = 0, ih: i32 = 0) {
	if m.view == nil || m.dragging || m.last_down == nil || len(paths) == 0 do return
	pool := send(^Obj, cls("NSAutoreleasePool"), "new")
	defer send(nil, pool, "drain")
	image: ^Obj
	if len(icon) == int(iw * ih) && iw > 0 {
		ctx := CGBitmapContextCreate(raw_data(icon), c.size_t(iw), c.size_t(ih), 8, c.size_t(iw) * 4, m.space, BGRA_PREMUL)
		cgi := CGBitmapContextCreateImage(ctx)
		CGContextRelease(ctx)
		size := NSSize{f64(iw) / f64(m.scale), f64(ih) / f64(m.scale)}
		image = send(^Obj, send(^Obj, cls("NSImage"), "alloc"), "initWithCGImage:size:", (^Obj)(cgi), size)
		send(nil, image, "autorelease")
		CGImageRelease(cgi)
	}
	p := point_of(m.view, m.last_down)
	items := send(^Obj, cls("NSMutableArray"), "array")
	for path, i in paths {
		url := send(^Obj, cls("NSURL"), "fileURLWithPath:", nsstr(path))
		item := send(^Obj, send(^Obj, cls("NSDraggingItem"), "alloc"), "initWithPasteboardWriter:", url)
		send(nil, item, "autorelease")
		frame := NSRect{{p.x - f64(iw) / f64(m.scale) / 2, p.y - f64(ih) / f64(m.scale) / 2}, {max(f64(iw) / f64(m.scale), 1), max(f64(ih) / f64(m.scale), 1)}}
		send(nil, item, "setDraggingFrame:contents:", frame, image if i == 0 else NIL)
		send(nil, items, "addObject:", item)
	}
	send(^Obj, m.view, "beginDraggingSessionWithItems:event:source:", items, m.last_down, m.view)
	m.dragging = true
}

plat_dragging :: proc() -> bool {return m.dragging}
plat_drag_icon_show :: proc(on: bool) {}
