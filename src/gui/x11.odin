#+build linux, freebsd, openbsd, netbsd
package main

// Direct Xlib client for X11-only desktops (build with -define:X11=true): a 32-bit ARGB
// window (translucent under a compositing manager), frames sent through MIT-SHM (XPutImage
// over the socket when the server is remote), XIM for input methods, the CLIPBOARD
// selection and XDND for drag and drop. Links libX11 and libXext only.

import "core:c"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/posix"

when X11 {

	foreign import xlib "system:X11"
	foreign import xext "system:Xext"
	foreign import xlibc "system:c"

	XID :: c.ulong
	Atom :: c.ulong

	@(private = "file")
	XAny :: struct {
		type:       c.int,
		serial:     c.ulong,
		send_event: b32,
		display:    rawptr,
		window:     XID,
	}
	@(private = "file")
	XKey :: struct {
		using any:            XAny,
		root, subwindow:      XID,
		time:                 c.ulong,
		x, y, x_root, y_root: c.int,
		state, code:          c.uint, // keycode / button
		same_screen:          b32,
	}
	@(private = "file")
	XConfigure :: struct {
		using any:                          XAny, // window = the event window
		win:                                XID,
		x, y, width, height, border_width: c.int,
	}
	@(private = "file")
	XClient :: struct {
		using any:    XAny,
		message_type: Atom,
		format:       c.int,
		l:            [5]c.long,
	}
	@(private = "file")
	XSelReq :: struct {
		using any:                               XAny, // window = owner
		requestor, selection, target, property: XID,
		time:                                    c.ulong,
	}
	@(private = "file")
	XSel :: struct {
		using any:                  XAny, // window = requestor
		selection, target, property: XID,
		time:                        c.ulong,
	}
	@(private = "file")
	XShmCompletion :: struct {
		using any:                XAny, // window = drawable
		major_code, minor_code:   c.int,
		shmseg:                   XID,
		offset:                   c.ulong,
	}
	@(private = "file")
	XEvent :: struct #raw_union {
		type: c.int,
		any:  XAny,
		key:  XKey,
		cfg:  XConfigure,
		cm:   XClient,
		sreq: XSelReq,
		sel:  XSel,
		shm:  XShmCompletion,
		pad:  [24]c.long,
	}
	@(private = "file")
	XVisualInfo :: struct {
		visual:                           rawptr,
		visualid:                         c.ulong,
		screen, depth, class:             c.int,
		red_mask, green_mask, blue_mask:  c.ulong,
		colormap_size, bits_per_rgb:      c.int,
	}
	@(private = "file")
	XSetWindowAttributes :: struct {
		background_pixmap, background_pixel, border_pixmap, border_pixel: c.ulong,
		bit_gravity, win_gravity, backing_store:                          c.int,
		backing_planes, backing_pixel:                                    c.ulong,
		save_under:                                                       b32,
		event_mask, do_not_propagate_mask:                                c.long,
		override_redirect:                                                b32,
		colormap, cursor:                                                 XID,
	}
	@(private = "file")
	XImage_Head :: struct {
		width, height, xoffset, format: c.int,
		data:                           rawptr,
	}
	@(private = "file")
	XShmSegmentInfo :: struct {
		shmseg:   XID,
		shmid:    c.int,
		shmaddr:  rawptr,
		readOnly: b32,
	}
	@(private = "file")
	XPoint :: struct {
		x, y: i16,
	}

	@(default_calling_convention = "c")
	foreign xlib {
		XOpenDisplay :: proc(name: cstring) -> rawptr ---
		XConnectionNumber :: proc(d: rawptr) -> c.int ---
		XDefaultScreen :: proc(d: rawptr) -> c.int ---
		XRootWindow :: proc(d: rawptr, screen: c.int) -> XID ---
		XMatchVisualInfo :: proc(d: rawptr, screen, depth, class: c.int, out: ^XVisualInfo) -> c.int ---
		XCreateColormap :: proc(d: rawptr, w: XID, visual: rawptr, alloc: c.int) -> XID ---
		XCreateWindow :: proc(d: rawptr, parent: XID, x, y: c.int, w, h, border: c.uint, depth: c.int, class: c.uint, visual: rawptr, mask: c.ulong, attrs: ^XSetWindowAttributes) -> XID ---
		XMapWindow :: proc(d: rawptr, w: XID) -> c.int ---
		XUnmapWindow :: proc(d: rawptr, w: XID) -> c.int ---
		XMoveWindow :: proc(d: rawptr, w: XID, x, y: c.int) -> c.int ---
		XCreateGC :: proc(d: rawptr, drawable: XID, mask: c.ulong, values: rawptr) -> rawptr ---
		XInternAtom :: proc(d: rawptr, name: cstring, only_if_exists: b32) -> Atom ---
		XChangeProperty :: proc(d: rawptr, w: XID, property, type: Atom, format, mode: c.int, data: rawptr, n: c.int) -> c.int ---
		XGetWindowProperty :: proc(d: rawptr, w: XID, property: Atom, offset, length: c.long, delete: b32, req_type: Atom, actual_type: ^Atom, actual_format: ^c.int, nitems, bytes_after: ^c.ulong, data: ^rawptr) -> c.int ---
		XSetWMProtocols :: proc(d: rawptr, w: XID, protocols: [^]Atom, count: c.int) -> c.int ---
		XStoreName :: proc(d: rawptr, w: XID, name: cstring) -> c.int ---
		XPending :: proc(d: rawptr) -> c.int ---
		XNextEvent :: proc(d: rawptr, ev: ^XEvent) -> c.int ---
		XFilterEvent :: proc(ev: ^XEvent, w: XID) -> b32 ---
		XSendEvent :: proc(d: rawptr, w: XID, propagate: b32, mask: c.long, ev: ^XEvent) -> c.int ---
		XFlush :: proc(d: rawptr) -> c.int ---
		XSync :: proc(d: rawptr, discard: b32) -> c.int ---
		XFree :: proc(p: rawptr) -> c.int ---
		XCreateImage :: proc(d: rawptr, visual: rawptr, depth: c.uint, format, offset: c.int, data: rawptr, w, h: c.uint, pad, bytes_per_line: c.int) -> rawptr ---
		XDestroyImage :: proc(img: rawptr) -> c.int ---
		XPutImage :: proc(d: rawptr, drawable: XID, gc: rawptr, img: rawptr, sx, sy, dx, dy: c.int, w, h: c.uint) -> c.int ---
		XSetSelectionOwner :: proc(d: rawptr, selection: Atom, owner: XID, time: c.ulong) -> c.int ---
		XGetSelectionOwner :: proc(d: rawptr, selection: Atom) -> XID ---
		XConvertSelection :: proc(d: rawptr, selection, target, property: Atom, requestor: XID, time: c.ulong) -> c.int ---
		XTranslateCoordinates :: proc(d: rawptr, src, dst: XID, sx, sy: c.int, dx, dy: ^c.int, child: ^XID) -> b32 ---
		XQueryPointer :: proc(d: rawptr, w: XID, root, child: ^XID, rx, ry, wx, wy: ^c.int, mask: ^c.uint) -> b32 ---
		XUngrabPointer :: proc(d: rawptr, time: c.ulong) -> c.int ---
		XCreateFontCursor :: proc(d: rawptr, shape: c.uint) -> XID ---
		XDefineCursor :: proc(d: rawptr, w: XID, cursor: XID) -> c.int ---
		XResourceManagerString :: proc(d: rawptr) -> cstring ---
		XSetErrorHandler :: proc(handler: proc "c" (d: rawptr, ev: rawptr) -> c.int) -> rawptr ---
		XSetLocaleModifiers :: proc(mods: cstring) -> cstring ---
		XOpenIM :: proc(d: rawptr, db: rawptr, res_name, res_class: cstring) -> rawptr ---
		XGetIMValues :: proc(im: rawptr, #c_vararg args: ..any) -> cstring ---
		XCreateIC :: proc(im: rawptr, #c_vararg args: ..any) -> rawptr ---
		XSetICValues :: proc(ic: rawptr, #c_vararg args: ..any) -> cstring ---
		XSetICFocus :: proc(ic: rawptr) ---
		XUnsetICFocus :: proc(ic: rawptr) ---
		XVaCreateNestedList :: proc(unused: c.int, #c_vararg args: ..any) -> rawptr ---
		Xutf8LookupString :: proc(ic: rawptr, ev: ^XKey, buf: [^]u8, n: c.int, sym: ^c.ulong, status: ^c.int) -> c.int ---
		XLookupString :: proc(ev: ^XKey, buf: [^]u8, n: c.int, sym: ^c.ulong, compose: rawptr) -> c.int ---
	}

	@(default_calling_convention = "c")
	foreign xext {
		XShmQueryExtension :: proc(d: rawptr) -> b32 ---
		XShmGetEventBase :: proc(d: rawptr) -> c.int ---
		XShmCreateImage :: proc(d: rawptr, visual: rawptr, depth: c.uint, format: c.int, data: rawptr, info: ^XShmSegmentInfo, w, h: c.uint) -> rawptr ---
		XShmAttach :: proc(d: rawptr, info: ^XShmSegmentInfo) -> b32 ---
		XShmDetach :: proc(d: rawptr, info: ^XShmSegmentInfo) -> b32 ---
		XShmPutImage :: proc(d: rawptr, drawable: XID, gc: rawptr, img: rawptr, sx, sy, dx, dy: c.int, w, h: c.uint, send_event: b32) -> b32 ---
	}

	@(default_calling_convention = "c")
	foreign xlibc {
		@(link_name = "shmget") x_shmget :: proc(key: c.int, size: c.size_t, flags: c.int) -> c.int ---
		@(link_name = "shmat") x_shmat :: proc(id: c.int, addr: rawptr, flags: c.int) -> rawptr ---
		@(link_name = "shmdt") x_shmdt :: proc(addr: rawptr) -> c.int ---
		@(link_name = "shmctl") x_shmctl :: proc(id: c.int, cmd: c.int, buf: rawptr) -> c.int ---
		@(link_name = "setlocale") x_setlocale :: proc(category: c.int, locale: cstring) -> cstring ---
		@(link_name = "malloc") x_malloc :: proc(n: c.size_t) -> rawptr ---
		@(link_name = "free") x_free :: proc(p: rawptr) ---
	}

	@(private = "file") KEY_PRESS :: 2
	@(private = "file") BUTTON_PRESS :: 4
	@(private = "file") BUTTON_RELEASE :: 5
	@(private = "file") MOTION_NOTIFY :: 6
	@(private = "file") ENTER_NOTIFY :: 7
	@(private = "file") LEAVE_NOTIFY :: 8
	@(private = "file") FOCUS_IN :: 9
	@(private = "file") FOCUS_OUT :: 10
	@(private = "file") EXPOSE :: 12
	@(private = "file") VISIBILITY_NOTIFY :: 15
	@(private = "file") UNMAP_NOTIFY :: 18
	@(private = "file") MAP_NOTIFY :: 19
	@(private = "file") CONFIGURE_NOTIFY :: 22
	@(private = "file") SELECTION_CLEAR :: 29
	@(private = "file") SELECTION_REQUEST :: 30
	@(private = "file") SELECTION_NOTIFY :: 31
	@(private = "file") CLIENT_MESSAGE :: 33

	@(private = "file") XA_ATOM :: 4
	@(private = "file") XA_CARDINAL :: 6
	@(private = "file") XA_STRING :: 31
	@(private = "file") XA_WM_CLASS :: 67

	@(private = "file")
	Buf :: struct {
		img:  rawptr,
		seg:  XShmSegmentInfo,
		heap: rawptr, // without MIT-SHM
	}

	@(private = "file")
	X :: struct {
		d:                                       rawptr,
		screen:                                  c.int,
		root, win, icon_win:                     XID,
		visual:                                  rawptr,
		colormap:                                XID,
		gc, icon_gc:                             rawptr,
		shm:                                     bool,
		shm_event:                               c.int,
		im, ic:                                  rawptr,
		ic_spot:                                 bool, // over-the-spot: the IME's window follows our caret
		ic_on:                                   bool,
		ic_rect:                                 [4]i32,
		cursor_arrow, cursor_text:               XID,
		cursor_is_text:                          bool,
		scale:                                   f32,
		pw, ph:                                  i32, // window size in pixels
		closed, hidden, redraw:                  bool,
		time:                                    c.ulong, // of the last input event (selections need one)
		mods:                                    Mods,
		px, py:                                  f32, // pointer, logical px
		root_x, root_y:                          c.int,
		last_click_ms:                           i64,
		last_click_btn, clicks:                  u8,
		last_click_x, last_click_y:              f32,
		// frames
		bufs:                                    [2]Shm_Buf,
		xb:                                      [2]Buf,
		buf_w, buf_h:                            i32,
		last:                                    ^Shm_Buf,
		// clipboard
		clip_owned:                              bool,
		clip:                                    [3]string, // gnome, uri-list, text ("" = not offered)
		// drag and drop: as a target
		dnd_source:                              XID,
		dnd_version:                             c.long,
		dnd_uris:                                bool, // the source offers text/uri-list
		dnd_action:                              Atom,
		// as a source
		dragging:                                bool,
		drag:                                    [3]string,
		drag_paths:                              string,
		drag_target:                             XID, // XdndAware window under the pointer (or our own)
		drag_accepted, drag_dropped:             bool,
		drag_drop_ms:                            i64,
		icon:                                    []u32,
		icon_w, icon_h:                          i32,
		icon_shown:                              bool,
		// atoms
		WM_PROTOCOLS, WM_DELETE_WINDOW, NET_WM_PING, NET_WM_NAME, NET_WM_PID, NET_WM_MOVERESIZE, UTF8_STRING,
		MOTIF_WM_HINTS, CLIPBOARD, TARGETS, INCR, PROP, GNOME_FILES, URI_LIST, TEXT_PLAIN, IMAGE_PNG,
		XdndAware, XdndEnter, XdndPosition, XdndStatus, XdndLeave, XdndDrop, XdndFinished, XdndSelection,
		XdndTypeList, XdndActionCopy, XdndActionMove: Atom,
	}
	@(private = "file") x: X

	@(private = "file")
	ignore_errors :: proc "c" (d: rawptr, ev: rawptr) -> c.int {return 0} // a drop target that went away: not fatal

	@(private = "file")
	atom :: proc(name: cstring) -> Atom {return XInternAtom(x.d, name, false)}

	// Xft.dpi from the resource database (what desktops set for HiDPI): 96 = 1.
	@(private = "file")
	read_scale :: proc() -> f32 {
		if s := os.get_env("AME_SCALE", context.temp_allocator); s != "" {
			if v, ok := strconv.parse_f32(s); ok do return clamp(v, 1, 4)
		}
		rm := XResourceManagerString(x.d)
		if rm == nil do return 1
		text := string(rm)
		for line in strings.split_lines_iterator(&text) {
			if !strings.has_prefix(line, "Xft.dpi:") do continue
			if v, ok := strconv.parse_f32(strings.trim_space(line[8:])); ok && v > 0 do return clamp(v / 96, 1, 4)
		}
		return 1
	}

	plat_init :: proc(title, app_id: string, width, height: i32) -> bool {
		x_setlocale(0, "") // LC_CTYPE: the input method needs the locale
		XSetLocaleModifiers("")
		x.d = XOpenDisplay(nil)
		if x.d == nil do return false
		XSetErrorHandler(ignore_errors)
		x.screen = XDefaultScreen(x.d)
		x.root = XRootWindow(x.d, x.screen)
		x.scale = read_scale()
		names := [?]cstring{"WM_PROTOCOLS", "WM_DELETE_WINDOW", "_NET_WM_PING", "_NET_WM_NAME", "_NET_WM_PID", "_NET_WM_MOVERESIZE", "UTF8_STRING", "_MOTIF_WM_HINTS", "CLIPBOARD", "TARGETS", "INCR", "AME_SELECTION", "x-special/gnome-copied-files", "text/uri-list", "text/plain;charset=utf-8", "image/png", "XdndAware", "XdndEnter", "XdndPosition", "XdndStatus", "XdndLeave", "XdndDrop", "XdndFinished", "XdndSelection", "XdndTypeList", "XdndActionCopy", "XdndActionMove"}
		for a, i in ([]^Atom{&x.WM_PROTOCOLS, &x.WM_DELETE_WINDOW, &x.NET_WM_PING, &x.NET_WM_NAME, &x.NET_WM_PID, &x.NET_WM_MOVERESIZE, &x.UTF8_STRING, &x.MOTIF_WM_HINTS, &x.CLIPBOARD, &x.TARGETS, &x.INCR, &x.PROP, &x.GNOME_FILES, &x.URI_LIST, &x.TEXT_PLAIN, &x.IMAGE_PNG, &x.XdndAware, &x.XdndEnter, &x.XdndPosition, &x.XdndStatus, &x.XdndLeave, &x.XdndDrop, &x.XdndFinished, &x.XdndSelection, &x.XdndTypeList, &x.XdndActionCopy, &x.XdndActionMove}) {
			a^ = atom(names[i])
		}
		// 32-bit ARGB: our premultiplied pixels as they are, see-through under a compositor
		vi: XVisualInfo
		depth: c.int = 32
		if XMatchVisualInfo(x.d, x.screen, 32, 4, &vi) == 0 {
			fmt.eprintln("Ame-FileManager: no 32-bit TrueColor visual")
			return false
		}
		x.visual = vi.visual
		x.colormap = XCreateColormap(x.d, x.root, x.visual, 0)
		attrs := XSetWindowAttributes{colormap = x.colormap}
		attrs.event_mask = 1 << 0 | 1 << 1 | 1 << 2 | 1 << 3 | 1 << 4 | 1 << 5 | 1 << 6 | 1 << 15 | 1 << 16 | 1 << 17 | 1 << 21 | 1 << 22
		x.pw, x.ph = i32(f32(width) * x.scale + 0.5), i32(f32(height) * x.scale + 0.5)
		x.win = XCreateWindow(x.d, x.root, 0, 0, c.uint(x.pw), c.uint(x.ph), 0, depth, 1, x.visual, 1 << 3 | 1 << 11 | 1 << 13, &attrs) // border pixel, events, colormap
		if x.win == 0 do return false
		protocols := [2]Atom{x.WM_DELETE_WINDOW, x.NET_WM_PING}
		XSetWMProtocols(x.d, x.win, &protocols[0], 2)
		class := strings.concatenate({app_id, "\x00", title, "\x00"}, context.temp_allocator)
		XChangeProperty(x.d, x.win, XA_WM_CLASS, XA_STRING, 8, 0, raw_data(class), c.int(len(class)))
		pid := c.long(posix.getpid())
		XChangeProperty(x.d, x.win, x.NET_WM_PID, XA_CARDINAL, 32, 0, &pid, 1)
		hints := [5]c.long{2, 0, 0, 0, 0} // MWM_HINTS_DECORATIONS, none: we draw our own title bar
		XChangeProperty(x.d, x.win, x.MOTIF_WM_HINTS, x.MOTIF_WM_HINTS, 32, 0, &hints[0], 5)
		version := c.long(5)
		XChangeProperty(x.d, x.win, x.XdndAware, XA_ATOM, 32, 0, &version, 1)
		plat_set_title(title)
		x.gc = XCreateGC(x.d, x.win, 0, nil)
		x.shm = bool(XShmQueryExtension(x.d))
		if x.shm do x.shm_event = XShmGetEventBase(x.d)
		x.cursor_arrow = XCreateFontCursor(x.d, 68) // XC_left_ptr
		x.cursor_text = XCreateFontCursor(x.d, 152) // XC_xterm
		XDefineCursor(x.d, x.win, x.cursor_arrow)
		// input method: over-the-spot if it can, else the IME places its own window
		x.im = XOpenIM(x.d, nil, nil, nil)
		if x.im != nil {
			styles: rawptr
			XGetIMValues(x.im, cstring("queryInputStyle"), &styles, rawptr(nil))
			spot := false
			if styles != nil {
				S :: struct {count: u16, list: [^]c.ulong}
				s := (^S)(styles)
				for i in 0 ..< int(s.count) do if s.list[i] == 0x0004 | 0x0400 do spot = true
				XFree(styles)
			}
			style := c.ulong(0x0004 | 0x0400) if spot else c.ulong(0x0008 | 0x0400) // PreeditPosition / PreeditNothing, StatusNothing
			pt := XPoint{0, 0}
			if spot {
				list := XVaCreateNestedList(0, cstring("spotLocation"), &pt, rawptr(nil))
				x.ic = XCreateIC(x.im, cstring("inputStyle"), style, cstring("clientWindow"), x.win, cstring("focusWindow"), x.win, cstring("preeditAttributes"), list, rawptr(nil))
				XFree(list)
			} else {
				x.ic = XCreateIC(x.im, cstring("inputStyle"), style, cstring("clientWindow"), x.win, cstring("focusWindow"), x.win, rawptr(nil))
			}
			x.ic_spot = spot && x.ic != nil
			if x.ic != nil do XUnsetICFocus(x.ic)
		}
		XMapWindow(x.d, x.win)
		XFlush(x.d)
		return true
	}

	// ---------------------------------------------------------------------------
	// Events

	@(private = "file")
	mods_of :: proc(state: c.uint) -> Mods {
		m: Mods
		if state & 4 != 0 do m += {.Ctrl}
		if state & 1 != 0 do m += {.Shift}
		if state & 8 != 0 do m += {.Alt}
		return m
	}

	@(private = "file")
	handle :: proc(ev: ^XEvent) {
		if XFilterEvent(ev, 0) do return // the input method took it
		if x.shm && ev.type == x.shm_event { // ShmCompletion: the server is done reading a buffer
			for &b, i in x.bufs do if x.xb[i].seg.shmseg == ev.shm.shmseg do b.busy = false
			return
		}
		switch ev.type {
		case KEY_PRESS:
			k := &ev.key
			x.time, x.mods = k.time, mods_of(k.state)
			buf: [64]u8
			sym: c.ulong
			status: c.int
			n: c.int
			if x.ic != nil do n = Xutf8LookupString(x.ic, k, &buf[0], len(buf), &sym, &status)
			else {
				n = XLookupString(k, &buf[0], len(buf), &sym, nil)
				status = 4 if n > 0 else 3
			}
			if status == 2 { // XLookupChars: text from the input method, no key
				if n > 0 do append(&events, Ev{kind = .Text, text = strings.clone(string(buf[:n]))})
				return
			}
			if status != 3 && status != 4 do return
			s := u32(sym)
			if s >= 'A' && s <= 'Z' do s += 32
			e := Ev{kind = .Key, key = s, mods = x.mods}
			if x.mods & {.Ctrl, .Alt} == {} && status == 4 && n > 0 && buf[0] >= 0x20 && buf[0] != 0x7f do e.text = strings.clone(string(buf[:n]))
			append(&events, e)
		case BUTTON_PRESS, BUTTON_RELEASE:
			k := &ev.key
			x.time, x.mods = k.time, mods_of(k.state)
			x.px, x.py = f32(k.x) / x.scale, f32(k.y) / x.scale
			x.root_x, x.root_y = k.x_root, k.y_root
			down := ev.type == BUTTON_PRESS
			switch k.code {
			case 4, 5, 6, 7: // wheel (6, 7: sideways, two-finger swipes)
				if !down do return
				e := Ev{kind = .Wheel, x = x.px, y = x.py, mods = x.mods}
				switch k.code {
				case 4: e.wheel = 1
				case 5: e.wheel = -1
				case 6: e.hwheel = -15
				case 7: e.hwheel = 15
				}
				append(&events, e)
				return
			}
			btn: u8
			switch k.code {
			case 1: btn = 1
			case 2: btn = 2
			case 3: btn = 3
			case 8: btn = 8
			case 9: btn = 9
			case: return
			}
			if x.dragging {
				if !down && btn == 1 do drag_finish()
				return // like Wayland: the drag owns the pointer
			}
			if down {
				now := ticks_ms()
				if btn == x.last_click_btn && now - x.last_click_ms < 400 && abs(x.px - x.last_click_x) < 5 && abs(x.py - x.last_click_y) < 5 {
					x.clicks += 1
				} else do x.clicks = 1
				x.last_click_ms, x.last_click_btn, x.last_click_x, x.last_click_y = now, btn, x.px, x.py
				append(&events, Ev{kind = .Down, x = x.px, y = x.py, button = btn, clicks = x.clicks, mods = x.mods})
			} else do append(&events, Ev{kind = .Up, x = x.px, y = x.py, button = btn, mods = x.mods})
		case MOTION_NOTIFY:
			k := &ev.key
			x.time, x.mods = k.time, mods_of(k.state)
			x.px, x.py = f32(k.x) / x.scale, f32(k.y) / x.scale
			x.root_x, x.root_y = k.x_root, k.y_root
			if x.dragging do drag_motion()
			else do append(&events, Ev{kind = .Motion, x = x.px, y = x.py, mods = x.mods})
		case ENTER_NOTIFY:
			if !x.dragging do append(&events, Ev{kind = .Motion, x = f32(ev.key.x) / x.scale, y = f32(ev.key.y) / x.scale, mods = x.mods})
		case LEAVE_NOTIFY:
			if !x.dragging do append(&events, Ev{kind = .Motion, x = -1, y = -1, mods = x.mods})
		case FOCUS_IN:
			if x.ic != nil && x.ic_on do XSetICFocus(x.ic)
			append(&events, Ev{kind = .Focus})
		case FOCUS_OUT:
			if x.ic != nil do XUnsetICFocus(x.ic)
			append(&events, Ev{kind = .Focus, button = 1})
		case EXPOSE:
			if ev.any.window == x.icon_win do draw_icon_win()
			else do x.redraw = true
		case VISIBILITY_NOTIFY:
			state := (^c.int)(&ev.pad[5])^ // XVisibilityEvent.state, right after the window
			x.hidden = state == 2 // VisibilityFullyObscured
			if !x.hidden do x.redraw = true
		case MAP_NOTIFY:
			if ev.any.window == x.win {x.hidden = false; x.redraw = true}
		case UNMAP_NOTIFY:
			if ev.any.window == x.win do x.hidden = true
		case CONFIGURE_NOTIFY:
			if ev.any.window != x.win do return
			if ev.cfg.width != x.pw || ev.cfg.height != x.ph {
				x.pw, x.ph = ev.cfg.width, ev.cfg.height
				x.redraw = true
			}
		case CLIENT_MESSAGE:
			client_message(&ev.cm)
		case SELECTION_REQUEST:
			serve_selection(&ev.sreq)
		case SELECTION_CLEAR:
			if ev.sel.selection == x.CLIPBOARD do x.clip_owned = false // ev.sel shares the layout up to selection
		case SELECTION_NOTIFY:
			if ev.sel.selection == x.XdndSelection do dnd_received(&ev.sel)
		}
	}

	@(private = "file")
	client_message :: proc(cm: ^XClient) {
		switch cm.message_type {
		case x.WM_PROTOCOLS:
			if Atom(cm.l[0]) == x.WM_DELETE_WINDOW do x.closed = true
			else if Atom(cm.l[0]) == x.NET_WM_PING { // still alive: hand it back to the root window
				reply := XEvent{cm = cm^}
				reply.cm.window = x.root
				XSendEvent(x.d, x.root, false, 1 << 19 | 1 << 20, &reply)
			}
		// --- someone drags over us
		case x.XdndEnter:
			x.dnd_source = XID(cm.l[0])
			x.dnd_version = cm.l[1] >> 24
			x.dnd_uris = false
			if cm.l[1] & 1 != 0 { // more than three types: in XdndTypeList
				for t in window_atoms(x.dnd_source, x.XdndTypeList) do if t == x.URI_LIST do x.dnd_uris = true
			} else {
				for i in 2 ..= 4 do if Atom(cm.l[i]) == x.URI_LIST do x.dnd_uris = true
			}
		case x.XdndPosition:
			if XID(cm.l[0]) != x.dnd_source do return
			rx, ry := c.int(cm.l[2] >> 16), c.int(cm.l[2] & 0xffff)
			wx, wy: c.int
			child: XID
			XTranslateCoordinates(x.d, x.root, x.win, rx, ry, &wx, &wy, &child)
			x.time = c.ulong(cm.l[3])
			root, ch: XID
			a, b, cx, cy: c.int
			mask: c.uint
			XQueryPointer(x.d, x.win, &root, &ch, &a, &b, &cx, &cy, &mask)
			x.mods = mods_of(mask)
			x.dnd_action = Atom(cm.l[4])
			if x.dnd_uris do append(&events, Ev{kind = .Dnd_Motion, x = f32(wx) / x.scale, y = f32(wy) / x.scale, mods = x.mods})
			status := XEvent{}
			status.cm = XClient{message_type = x.XdndStatus, format = 32}
			status.cm.type = CLIENT_MESSAGE
			status.cm.window = x.dnd_source
			status.cm.l = {c.long(x.win), 3 if x.dnd_uris else 0, 0, 0, c.long(x.dnd_action) if x.dnd_uris else 0}
			XSendEvent(x.d, x.dnd_source, false, 0, &status)
		case x.XdndLeave:
			if XID(cm.l[0]) == x.dnd_source {
				x.dnd_source = 0
				append(&events, Ev{kind = .Dnd_Leave})
			}
		case x.XdndDrop:
			if XID(cm.l[0]) != x.dnd_source do return
			if !x.dnd_uris {
				dnd_finish(false)
				return
			}
			XConvertSelection(x.d, x.XdndSelection, x.URI_LIST, x.PROP, x.win, c.ulong(cm.l[2]))
		// --- our drag, answered by the window under the pointer
		case x.XdndStatus:
			if XID(cm.l[0]) == x.drag_target do x.drag_accepted = cm.l[1] & 1 != 0
		case x.XdndFinished:
			if XID(cm.l[0]) == x.drag_target do drag_end()
		}
	}

	@(private = "file")
	dnd_received :: proc(s: ^XSel) {
		if s.property != 0 {
			data := read_property(x.win, x.PROP)
			paths, _ := parse_uri_list(string(data), context.temp_allocator)
			move := x.dnd_action == x.XdndActionMove
			if len(paths) > 0 do append(&events, Ev{kind = .Dnd_Drop, text = strings.join(paths[:], "\n"), button = 2 if move else 1})
		}
		dnd_finish(s.property != 0)
	}

	@(private = "file")
	dnd_finish :: proc(ok: bool) {
		if x.dnd_source == 0 do return
		fin := XEvent{}
		fin.cm = XClient{message_type = x.XdndFinished, format = 32}
		fin.cm.type = CLIENT_MESSAGE
		fin.cm.window = x.dnd_source
		fin.cm.l = {c.long(x.win), 1 if ok else 0, c.long(x.dnd_action) if ok else 0, 0, 0}
		XSendEvent(x.d, x.dnd_source, false, 0, &fin)
		x.dnd_source = 0
	}

	// ---------------------------------------------------------------------------
	// Selections (clipboard and drags)

	@(private = "file")
	read_property :: proc(win: XID, prop: Atom) -> []u8 {
		type: Atom
		format: c.int
		n, after: c.ulong
		data: rawptr
		if XGetWindowProperty(x.d, win, prop, 0, 1 << 24, true, 0, &type, &format, &n, &after, &data) != 0 || data == nil do return nil
		defer XFree(data)
		if type == x.INCR do return nil // shortcut: incremental transfers (over ~256 KB from some apps) are not read
		size := int(n) * (int(format) / 8 if format != 32 else size_of(c.long))
		out := make([]u8, size, context.temp_allocator)
		copy(out, ([^]u8)(data)[:size])
		return out
	}

	@(private = "file")
	window_atoms :: proc(win: XID, prop: Atom) -> []Atom {
		type: Atom
		format: c.int
		n, after: c.ulong
		data: rawptr
		if XGetWindowProperty(x.d, win, prop, 0, 1024, false, XA_ATOM, &type, &format, &n, &after, &data) != 0 || data == nil do return nil
		defer XFree(data)
		out := make([]Atom, int(n), context.temp_allocator)
		copy(out, ([^]Atom)(data)[:n])
		return out
	}

	// Asks the selection's owner for `target` and waits (up to a second) for the answer;
	// other events meanwhile are handled as usual.
	@(private = "file")
	fetch_selection :: proc(selection, target: Atom) -> (data: []u8, ok: bool) {
		XConvertSelection(x.d, selection, target, x.PROP, x.win, x.time)
		XFlush(x.d)
		deadline := ticks_ms() + 1000
		for ticks_ms() < deadline {
			for XPending(x.d) > 0 {
				ev: XEvent
				XNextEvent(x.d, &ev)
				if ev.type == SELECTION_NOTIFY && ev.sel.selection == selection && ev.sel.target == target {
					if ev.sel.property == 0 do return nil, false
					d := read_property(x.win, x.PROP)
					return d, d != nil
				}
				handle(&ev)
			}
			pfd := posix.pollfd{fd = posix.FD(XConnectionNumber(x.d)), events = {.IN}}
			posix.poll(&pfd, 1, c.int(max(deadline - ticks_ms(), 0)))
		}
		return nil, false
	}

	@(private = "file")
	offers :: proc(selection, target: Atom) -> bool {
		data, ok := fetch_selection(selection, x.TARGETS)
		if !ok do return false
		for t in ([^]Atom)(raw_data(data))[:len(data) / size_of(Atom)] do if t == target do return true
		return false
	}

	@(private = "file")
	serve_selection :: proc(r: ^XSelReq) {
		pl: [3]string
		switch r.selection {
		case x.CLIPBOARD:     pl = x.clip
		case x.XdndSelection: pl = x.drag
		}
		prop := r.property if r.property != 0 else r.target
		answered := true
		switch {
		case r.target == x.TARGETS:
			list := make([dynamic]Atom, context.temp_allocator)
			append(&list, x.TARGETS)
			if pl[0] != "" do append(&list, x.GNOME_FILES, x.URI_LIST)
			if pl[2] != "" do append(&list, x.UTF8_STRING, x.TEXT_PLAIN, XA_STRING)
			XChangeProperty(x.d, r.requestor, prop, XA_ATOM, 32, 0, raw_data(list), c.int(len(list)))
		case r.target == x.GNOME_FILES && pl[0] != "":
			XChangeProperty(x.d, r.requestor, prop, r.target, 8, 0, raw_data(pl[0]), c.int(len(pl[0])))
		case r.target == x.URI_LIST && pl[1] != "":
			XChangeProperty(x.d, r.requestor, prop, r.target, 8, 0, raw_data(pl[1]), c.int(len(pl[1])))
		case (r.target == x.UTF8_STRING || r.target == x.TEXT_PLAIN || r.target == XA_STRING) && pl[2] != "":
			XChangeProperty(x.d, r.requestor, prop, r.target, 8, 0, raw_data(pl[2]), c.int(len(pl[2])))
		case:
			answered = false
		}
		reply := XEvent{}
		reply.sel = XSel{selection = r.selection, target = r.target, property = prop if answered else 0, time = r.time}
		reply.sel.type = SELECTION_NOTIFY
		reply.sel.window = r.requestor
		XSendEvent(x.d, r.requestor, false, 0, &reply)
	}

	@(private = "file")
	own_clipboard :: proc(pl: [3]string) {
		for s in x.clip do delete(s)
		x.clip = pl
		XSetSelectionOwner(x.d, x.CLIPBOARD, x.win, x.time)
		x.clip_owned = XGetSelectionOwner(x.d, x.CLIPBOARD) == x.win
	}

	plat_set_clipboard_files :: proc(paths: []string, cut: bool) {
		if x.d == nil do return
		own_clipboard(make_payload(paths, cut))
	}

	plat_set_clipboard_text :: proc(text: string) {
		if x.d == nil do return
		own_clipboard({"", "", strings.clone(text)})
	}

	plat_clipboard_is_ours :: proc() -> bool {return x.clip_owned}

	plat_get_clipboard_text :: proc(allocator := context.temp_allocator) -> string {
		if x.d == nil do return ""
		if x.clip_owned do return strings.clone(x.clip[2], allocator)
		data, ok := fetch_selection(x.CLIPBOARD, x.UTF8_STRING)
		if !ok do data, ok = fetch_selection(x.CLIPBOARD, XA_STRING)
		return strings.clone(string(data), allocator) if ok else ""
	}

	plat_get_clipboard_files :: proc(allocator := context.temp_allocator) -> (paths: [dynamic]string, cut, ok: bool) {
		if x.d == nil do return
		text: string
		if x.clip_owned {
			text = x.clip[0]
		} else {
			target := x.GNOME_FILES if offers(x.CLIPBOARD, x.GNOME_FILES) else x.URI_LIST
			data, got := fetch_selection(x.CLIPBOARD, target)
			if !got do return
			text = string(data)
		}
		paths, cut = parse_uri_list(text, allocator)
		return paths, cut, len(paths) > 0
	}

	plat_get_clipboard_image :: proc() -> []u8 {
		if x.d == nil || x.clip_owned || !offers(x.CLIPBOARD, x.IMAGE_PNG) do return nil
		data, ok := fetch_selection(x.CLIPBOARD, x.IMAGE_PNG)
		if !ok do return nil
		out := make([]u8, len(data))
		copy(out, data)
		return out
	}

	// ---------------------------------------------------------------------------
	// Our drag: the implicit pointer grab of the held button sends us every motion; the
	// window under the pointer is told over XDND (or, if it is ours, we tell ourselves).

	plat_start_drag :: proc(paths: []string, icon: []u32 = nil, iw: i32 = 0, ih: i32 = 0) {
		if x.d == nil || x.dragging || len(paths) == 0 do return
		for s in x.drag do delete(s)
		delete(x.drag_paths)
		x.drag = make_payload(paths, false)
		x.drag_paths = strings.join(paths, "\n")
		XSetSelectionOwner(x.d, x.XdndSelection, x.win, x.time)
		x.dragging, x.drag_target, x.drag_accepted, x.drag_dropped = true, x.win, false, false
		delete(x.icon)
		x.icon = nil
		if len(icon) == int(iw * ih) && iw > 0 {
			x.icon = make([]u32, len(icon))
			copy(x.icon, icon)
			x.icon_w, x.icon_h = iw, ih
		}
		append(&events, Ev{kind = .Dnd_Motion, x = x.px, y = x.py, mods = x.mods})
	}

	plat_dragging :: proc() -> bool {return x.dragging}

	// The XdndAware window at the pointer (descending from the root), 0 if none.
	@(private = "file")
	aware_window_at :: proc() -> XID {
		win := x.root
		for _ in 0 ..< 8 {
			dx, dy: c.int
			child: XID
			if !bool(XTranslateCoordinates(x.d, x.root, win, x.root_x, x.root_y, &dx, &dy, &child)) || child == 0 do return 0
			if len(window_atoms(child, x.XdndAware)) > 0 do return child
			win = child
		}
		return 0
	}

	@(private = "file")
	send_xdnd :: proc(to: XID, type: Atom, l1, l2, l3, l4: c.long) {
		ev := XEvent{}
		ev.cm = XClient{message_type = type, format = 32}
		ev.cm.type = CLIENT_MESSAGE
		ev.cm.window = to
		ev.cm.l = {c.long(x.win), l1, l2, l3, l4}
		XSendEvent(x.d, to, false, 0, &ev)
	}

	@(private = "file")
	drag_motion :: proc() {
		target := aware_window_at()
		if target != x.drag_target {
			if x.drag_target == x.win do append(&events, Ev{kind = .Dnd_Leave})
			else if x.drag_target != 0 do send_xdnd(x.drag_target, x.XdndLeave, 0, 0, 0, 0)
			x.drag_target, x.drag_accepted = target, false
			if target != 0 && target != x.win {
				send_xdnd(target, x.XdndEnter, 5 << 24, c.long(x.URI_LIST), c.long(x.GNOME_FILES), c.long(x.UTF8_STRING))
			}
		}
		if x.icon_win != 0 && x.icon_shown do XMoveWindow(x.d, x.icon_win, x.root_x - x.icon_w / 2, x.root_y - x.icon_h / 2)
		if target == x.win {
			append(&events, Ev{kind = .Dnd_Motion, x = x.px, y = x.py, mods = x.mods})
		} else if target != 0 {
			action := x.XdndActionMove if .Shift in x.mods else x.XdndActionCopy
			send_xdnd(target, x.XdndPosition, 0, c.long(x.root_x) << 16 | c.long(x.root_y), c.long(x.time), c.long(action))
		}
	}

	@(private = "file")
	drag_finish :: proc() {
		switch {
		case x.drag_target == x.win:
			append(&events, Ev{kind = .Dnd_Drop, text = strings.clone(x.drag_paths), button = 1 if .Ctrl in x.mods else 2})
			drag_end()
		case x.drag_target != 0 && x.drag_accepted:
			send_xdnd(x.drag_target, x.XdndDrop, 0, c.long(x.time), 0, 0)
			x.drag_dropped, x.drag_drop_ms = true, ticks_ms() // XdndFinished ends it (or a timeout)
			plat_drag_icon_show(false)
		case:
			if x.drag_target != 0 do send_xdnd(x.drag_target, x.XdndLeave, 0, 0, 0, 0)
			drag_end()
		}
	}

	@(private = "file")
	drag_end :: proc() {
		if !x.dragging do return
		x.dragging, x.drag_target, x.drag_dropped = false, 0, false
		plat_drag_icon_show(false)
		append(&events, Ev{kind = .Drag_End})
	}

	// The ghost under the pointer while our drag is outside the window (an override-redirect
	// ARGB window: X has no compositor-drawn drag icons).
	plat_drag_icon_show :: proc(on: bool) {
		if x.d == nil || x.icon_shown == on do return
		if on && (len(x.icon) == 0 || !x.dragging) do return
		x.icon_shown = on
		if !on {
			if x.icon_win != 0 do XUnmapWindow(x.d, x.icon_win)
			return
		}
		if x.icon_win == 0 {
			attrs := XSetWindowAttributes{colormap = x.colormap, override_redirect = true}
			attrs.event_mask = 1 << 15 // exposure
			x.icon_win = XCreateWindow(x.d, x.root, 0, 0, c.uint(x.icon_w), c.uint(x.icon_h), 0, 32, 1, x.visual, 1 << 3 | 1 << 9 | 1 << 11 | 1 << 13, &attrs)
			x.icon_gc = XCreateGC(x.d, x.icon_win, 0, nil)
		}
		XMoveWindow(x.d, x.icon_win, x.root_x - x.icon_w / 2, x.root_y - x.icon_h / 2)
		XMapWindow(x.d, x.icon_win)
	}

	@(private = "file")
	draw_icon_win :: proc() {
		if len(x.icon) == 0 do return
		img := XCreateImage(x.d, x.visual, 32, 2, 0, raw_data(x.icon), c.uint(x.icon_w), c.uint(x.icon_h), 32, 0)
		if img == nil do return
		XPutImage(x.d, x.icon_win, x.icon_gc, img, 0, 0, 0, 0, c.uint(x.icon_w), c.uint(x.icon_h))
		(^XImage_Head)(img).data = nil // ours, not Xlib's to free
		XDestroyImage(img)
	}

	// ---------------------------------------------------------------------------
	// Frames

	@(private = "file")
	free_bufs :: proc() {
		for &b, i in x.xb {
			if b.img != nil {
				if x.shm do XShmDetach(x.d, &b.seg)
				(^XImage_Head)(b.img).data = nil
				XDestroyImage(b.img)
			}
			if b.seg.shmaddr != nil do x_shmdt(b.seg.shmaddr)
			if b.heap != nil do x_free(b.heap)
			b = {}
			x.bufs[i] = {}
		}
		x.last = nil
	}

	@(private = "file")
	make_bufs :: proc(bw, bh: i32) -> bool {
		if x.shm do XSync(x.d, false) // no put may still read the old segments
		free_bufs()
		size := c.size_t(bw) * c.size_t(bh) * 4
		for &b, i in x.xb {
			if x.shm {
				id := x_shmget(0, size, 0o1000 | 0o600) // IPC_PRIVATE, IPC_CREAT
				if id < 0 {x.shm = false} else {
					b.seg.shmid = id
					b.seg.shmaddr = x_shmat(id, nil, 0)
					b.img = XShmCreateImage(x.d, x.visual, 32, 2, b.seg.shmaddr, &b.seg, c.uint(bw), c.uint(bh))
					ok := b.img != nil && bool(XShmAttach(x.d, &b.seg))
					XSync(x.d, false)
					x_shmctl(id, 0, nil) // IPC_RMID: gone once both sides detach
					if ok {
						(^XImage_Head)(b.img).data = b.seg.shmaddr
						x.bufs[i].px = ([^]u32)(b.seg.shmaddr)
						continue
					}
					x.shm = false // e.g. a remote server: fall back to plain XPutImage
					free_bufs()
					return make_bufs(bw, bh)
				}
			}
			b.heap = x_malloc(size)
			if b.heap == nil do return false
			b.img = XCreateImage(x.d, x.visual, 32, 2, 0, b.heap, c.uint(bw), c.uint(bh), 32, 0)
			if b.img == nil do return false
			x.bufs[i].px = ([^]u32)(b.heap)
		}
		x.buf_w, x.buf_h = bw, bh
		return true
	}

	plat_begin :: proc() -> (buf: ^Shm_Buf, bw, bh: i32) {
		bw, bh = x.pw, x.ph
		if bw != x.buf_w || bh != x.buf_h {
			if !make_bufs(bw, bh) do return nil, 0, 0
		}
		for &b in x.bufs do if !b.busy && &b != x.last do return &b, bw, bh
		for &b in x.bufs do if !b.busy do return &b, bw, bh
		return nil, bw, bh
	}

	plat_last :: proc() -> ^Shm_Buf {return x.last}

	plat_present :: proc(b: ^Shm_Buf, d: ^Damage = nil) {
		i := 0 if b == &x.bufs[0] else 1
		img := x.xb[i].img
		rects := d.r[:d.n] if d != nil else [][4]i32{{0, 0, x.buf_w, x.buf_h}}
		for r, k in rects {
			rw, rh := c.uint(r[2] - r[0]), c.uint(r[3] - r[1])
			if x.shm do XShmPutImage(x.d, x.win, x.gc, img, r[0], r[1], r[0], r[1], rw, rh, k == len(rects) - 1)
			else do XPutImage(x.d, x.win, x.gc, img, r[0], r[1], r[0], r[1], rw, rh)
		}
		if x.shm do b.busy = true // until ShmCompletion
		x.last = b
		XFlush(x.d)
	}

	plat_can_draw :: proc() -> bool {return !x.hidden}
	plat_visible :: proc() -> bool {return !x.hidden}
	plat_closed :: proc() -> bool {return x.closed}
	plat_scale :: proc() -> f32 {return x.scale}

	plat_set_title :: proc(title: string) {
		if x.d == nil do return
		XStoreName(x.d, x.win, strings.clone_to_cstring(title, context.temp_allocator))
		XChangeProperty(x.d, x.win, x.NET_WM_NAME, x.UTF8_STRING, 8, 0, raw_data(title), c.int(len(title)))
	}

	// _NET_WM_MOVERESIZE: the window manager takes over the drag.
	@(private = "file")
	move_resize :: proc(direction: c.long) {
		if x.d == nil do return
		XUngrabPointer(x.d, 0)
		ev := XEvent{}
		ev.cm = XClient{message_type = x.NET_WM_MOVERESIZE, format = 32}
		ev.cm.type = CLIENT_MESSAGE
		ev.cm.window = x.win
		ev.cm.l = {c.long(x.root_x), c.long(x.root_y), direction, 1, 1}
		XSendEvent(x.d, x.root, false, 1 << 19 | 1 << 20, &ev) // substructure redirect | notify
		XFlush(x.d)
	}

	plat_move :: proc() {move_resize(8)}

	plat_resize :: proc(e: Edge) {
		dir: c.long
		switch e {
		case .Top_Left:     dir = 0
		case .Top:          dir = 1
		case .Top_Right:    dir = 2
		case .Right:        dir = 3
		case .Bottom_Right: dir = 4
		case .Bottom:       dir = 5
		case .Bottom_Left:  dir = 6
		case .Left:         dir = 7
		}
		move_resize(dir)
	}

	plat_text_input :: proc(on: bool, rect: [4]i32) {
		if x.ic == nil do return
		if on != x.ic_on {
			x.ic_on = on
			if on do XSetICFocus(x.ic)
			else do XUnsetICFocus(x.ic)
		}
		if on && x.ic_spot && rect != x.ic_rect {
			x.ic_rect = rect
			pt := XPoint{i16(f32(rect[0]) * x.scale), i16(f32(rect[1] + rect[3]) * x.scale)}
			list := XVaCreateNestedList(0, cstring("spotLocation"), &pt, rawptr(nil))
			XSetICValues(x.ic, cstring("preeditAttributes"), list, rawptr(nil))
			XFree(list)
		}
	}

	plat_cursor_text :: proc(on: bool) {
		if x.d == nil || on == x.cursor_is_text do return
		x.cursor_is_text = on
		XDefineCursor(x.d, x.win, x.cursor_text if on else x.cursor_arrow)
	}

	plat_wait :: proc(timeout_ms: int, extra: []posix.FD = nil) -> (alive, redraw, timed_out: bool) {
		pump :: proc() {
			for XPending(x.d) > 0 {
				ev: XEvent
				XNextEvent(x.d, &ev)
				handle(&ev)
			}
		}
		pump()
		if x.dragging && x.drag_dropped && ticks_ms() - x.drag_drop_ms > 2000 do drag_end() // the target never answered
		if len(events) > 0 || x.redraw {
			redraw, x.redraw = x.redraw, false
			return true, redraw, false
		}
		pfds: [64]posix.pollfd
		pfds[0] = {fd = posix.FD(XConnectionNumber(x.d)), events = {.IN}}
		n := 1
		for fd in extra {
			if n == len(pfds) do break
			pfds[n] = {fd = fd, events = {.IN}}
			n += 1
		}
		r := posix.poll(&pfds[0], posix.nfds_t(n), c.int(timeout_ms))
		if r > 0 && .HUP in pfds[0].revents do return false, false, false
		timed_out = r <= 0
		pump()
		redraw, x.redraw = x.redraw, false
		return true, redraw, timed_out
	}

	plat_error :: proc() -> string {return "lost the connection to the X server"}

} // when X11
