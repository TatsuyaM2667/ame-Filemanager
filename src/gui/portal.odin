package main

// The file chooser for other apps: browsers' "upload" / "save as", any app that asks
// xdg-desktop-portal for a file. `ame-filemanager --portal` is a small D-Bus service
// (org.freedesktop.impl.portal.FileChooser, started by D-Bus on demand); each request runs
// the normal window in chooser mode (`--choose`, chooser.odin), reads the chosen paths from
// its output and answers. libdbus is opened at runtime only in this mode, so it is no
// build dependency.
//
// The same service also answers org.freedesktop.FileManager1 (ShowFolders / ShowItems),
// so "フォルダーで表示" in Firefox, VS Code, Chromium… opens ame with the file selected.

import "core:c"
import "core:dynlib"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sys/posix"

PORTAL_NAME :: "org.freedesktop.impl.portal.desktop.amefm"
PORTAL_IFACE :: "org.freedesktop.impl.portal.FileChooser"
FM1_NAME :: "org.freedesktop.FileManager1"

@(private = "file") DBusError :: struct {_: [8]u64} // name, message, flags, padding
@(private = "file") DBusIter :: struct {_: [16]u64} // opaque, 80 bytes on 64-bit; some room

@(private = "file")
DB :: struct {
	error_init:          proc "c" (e: ^DBusError),
	error_is_set:        proc "c" (e: ^DBusError) -> b32,
	bus_get:             proc "c" (kind: c.int, e: ^DBusError) -> rawptr,
	request_name:        proc "c" (conn: rawptr, name: cstring, flags: c.uint, e: ^DBusError) -> c.int,
	read_write:          proc "c" (conn: rawptr, timeout_ms: c.int) -> b32,
	pop_message:         proc "c" (conn: rawptr) -> rawptr,
	get_unix_fd:         proc "c" (conn: rawptr, fd: ^c.int) -> b32,
	msg_type:            proc "c" (msg: rawptr) -> c.int,
	msg_path:            proc "c" (msg: rawptr) -> cstring,
	msg_iface:           proc "c" (msg: rawptr) -> cstring,
	msg_member:          proc "c" (msg: rawptr) -> cstring,
	msg_ref:             proc "c" (msg: rawptr) -> rawptr,
	msg_unref:           proc "c" (msg: rawptr),
	new_return:          proc "c" (msg: rawptr) -> rawptr,
	new_error:           proc "c" (msg: rawptr, name, text: cstring) -> rawptr,
	iter_init:           proc "c" (msg: rawptr, it: ^DBusIter) -> b32,
	iter_type:           proc "c" (it: ^DBusIter) -> c.int,
	iter_basic:          proc "c" (it: ^DBusIter, value: rawptr),
	iter_next:           proc "c" (it: ^DBusIter) -> b32,
	iter_recurse:        proc "c" (it, sub: ^DBusIter),
	iter_init_append:    proc "c" (msg: rawptr, it: ^DBusIter),
	iter_append_basic:   proc "c" (it: ^DBusIter, type: c.int, value: rawptr) -> b32,
	iter_open:           proc "c" (it: ^DBusIter, type: c.int, sig: cstring, sub: ^DBusIter) -> b32,
	iter_close:          proc "c" (it, sub: ^DBusIter) -> b32,
	send:                proc "c" (conn: rawptr, msg: rawptr, serial: rawptr) -> b32,
	flush:               proc "c" (conn: rawptr),
}
@(private = "file") db: DB

@(private = "file")
load_dbus :: proc() -> bool {
	lib, ok := dynlib.load_library("libdbus-1.so.3")
	if !ok do return false
	sym :: proc(lib: dynlib.Library, name: string, dst: ^$T) -> bool {
		p, ok := dynlib.symbol_address(lib, name)
		if ok do dst^ = cast(T)p
		return ok
	}
	return sym(lib, "dbus_error_init", &db.error_init) && sym(lib, "dbus_error_is_set", &db.error_is_set) &&
		sym(lib, "dbus_bus_get", &db.bus_get) && sym(lib, "dbus_bus_request_name", &db.request_name) &&
		sym(lib, "dbus_connection_read_write", &db.read_write) && sym(lib, "dbus_connection_pop_message", &db.pop_message) &&
		sym(lib, "dbus_connection_get_unix_fd", &db.get_unix_fd) &&
		sym(lib, "dbus_message_get_type", &db.msg_type) && sym(lib, "dbus_message_get_path", &db.msg_path) &&
		sym(lib, "dbus_message_get_interface", &db.msg_iface) && sym(lib, "dbus_message_get_member", &db.msg_member) &&
		sym(lib, "dbus_message_ref", &db.msg_ref) && sym(lib, "dbus_message_unref", &db.msg_unref) &&
		sym(lib, "dbus_message_new_method_return", &db.new_return) && sym(lib, "dbus_message_new_error", &db.new_error) &&
		sym(lib, "dbus_message_iter_init", &db.iter_init) && sym(lib, "dbus_message_iter_get_arg_type", &db.iter_type) &&
		sym(lib, "dbus_message_iter_get_basic", &db.iter_basic) && sym(lib, "dbus_message_iter_next", &db.iter_next) &&
		sym(lib, "dbus_message_iter_recurse", &db.iter_recurse) && sym(lib, "dbus_message_iter_init_append", &db.iter_init_append) &&
		sym(lib, "dbus_message_iter_append_basic", &db.iter_append_basic) && sym(lib, "dbus_message_iter_open_container", &db.iter_open) &&
		sym(lib, "dbus_message_iter_close_container", &db.iter_close) && sym(lib, "dbus_connection_send", &db.send) &&
		sym(lib, "dbus_connection_flush", &db.flush)
}

T_STRING :: c.int('s')
T_OBJPATH :: c.int('o')
T_BOOL :: c.int('b')
T_UINT32 :: c.int('u')
T_BYTE :: c.int('y')
T_ARRAY :: c.int('a')
T_VARIANT :: c.int('v')
T_DICT :: c.int('e')
T_STRUCT :: c.int('r')

// ---------------------------------------------------------------------------
// Reading a request

Chooser_Request :: struct {
	save:          bool, // SaveFile (else OpenFile)
	title:         string,
	accept:        string, // accept_label
	multiple:      bool,
	directory:     bool,
	current_name:  string, // save: suggested file name
	current_folder: string,
	filters:       [dynamic]Chooser_Filter,
}

Chooser_Filter :: struct {
	name:     string,
	patterns: string, // "*.png *.jpg" (globs only; MIME filters become "*")
}

@(private = "file")
iter_string :: proc(it: ^DBusIter) -> string {
	s: cstring
	t := db.iter_type(it)
	if t != T_STRING && t != T_OBJPATH do return ""
	db.iter_basic(it, &s)
	return strings.clone(string(s), context.temp_allocator)
}

// A byte array holding a NUL-terminated path (current_folder / current_file).
@(private = "file")
iter_bytes :: proc(it: ^DBusIter) -> string {
	if db.iter_type(it) != T_ARRAY do return ""
	sub: DBusIter
	db.iter_recurse(it, &sub)
	b := make([dynamic]u8, context.temp_allocator)
	for db.iter_type(&sub) == T_BYTE {
		v: u8
		db.iter_basic(&sub, &v)
		if v != 0 do append(&b, v)
		db.iter_next(&sub)
	}
	return string(b[:])
}

// The file name globs of a MIME type ("image/png", or "image/*"), from shared-mime-info.
mime_globs :: proc(mime: string, out: ^[dynamic]string) {
	for d in app_dirs() {
		p := strings.concatenate({d, "/mime/globs2"}, context.temp_allocator)
		data, err := os.read_entire_file_from_path(p, context.temp_allocator)
		if err != nil do continue
		text := string(data)
		for line in strings.split_lines_iterator(&text) { // weight:type:glob
			parts := strings.split_n(line, ":", 3, context.temp_allocator)
			if len(parts) < 3 || strings.has_prefix(line, "#") do continue
			t, g := parts[1], parts[2]
			if i := strings.index_byte(g, ':'); i >= 0 do g = g[:i] // trailing flags
			hit := t == mime || (strings.has_suffix(mime, "/*") && strings.has_prefix(t, mime[:len(mime) - 1]))
			if hit && !strings.contains_rune(g, ' ') do append(out, g)
		}
		return // the first globs2 found is the merged database
	}
}

// filters: a(sa(us)) — name, then (kind, pattern) pairs: kind 0 = glob, 1 = MIME type.
@(private = "file")
read_filters :: proc(it: ^DBusIter, out: ^[dynamic]Chooser_Filter) {
	if db.iter_type(it) != T_ARRAY do return
	arr: DBusIter
	db.iter_recurse(it, &arr)
	for db.iter_type(&arr) == T_STRUCT {
		st: DBusIter
		db.iter_recurse(&arr, &st)
		name := iter_string(&st)
		db.iter_next(&st)
		pats := make([dynamic]string, context.temp_allocator)
		if db.iter_type(&st) == T_ARRAY {
			list: DBusIter
			db.iter_recurse(&st, &list)
			for db.iter_type(&list) == T_STRUCT {
				pair: DBusIter
				db.iter_recurse(&list, &pair)
				kind: u32
				db.iter_basic(&pair, &kind)
				db.iter_next(&pair)
				pat := iter_string(&pair)
				if kind == 0 do append(&pats, pat)
				else do mime_globs(pat, &pats)
				db.iter_next(&list)
			}
		}
		if len(pats) == 0 do append(&pats, "*") // a type we know no names for: don't hide everything
		append(out, Chooser_Filter{name, strings.join(pats[:], " ", context.temp_allocator)})
		db.iter_next(&arr)
	}
}

// (o handle, s app_id, s parent_window, s title, a{sv} options)
@(private = "file")
read_request :: proc(msg: rawptr, save: bool) -> (r: Chooser_Request, handle: string) {
	r.save = save
	r.filters = make([dynamic]Chooser_Filter, context.temp_allocator)
	it: DBusIter
	if !db.iter_init(msg, &it) do return
	handle = iter_string(&it); db.iter_next(&it)
	db.iter_next(&it) // app_id
	db.iter_next(&it) // parent_window
	r.title = iter_string(&it); db.iter_next(&it)
	if db.iter_type(&it) != T_ARRAY do return
	dict: DBusIter
	db.iter_recurse(&it, &dict)
	for db.iter_type(&dict) == T_DICT {
		e: DBusIter
		db.iter_recurse(&dict, &e)
		key := iter_string(&e)
		db.iter_next(&e)
		v: DBusIter
		db.iter_recurse(&e, &v)
		switch key {
		case "accept_label": r.accept = iter_string(&v)
		case "multiple":     {b: b32; if db.iter_type(&v) == T_BOOL do db.iter_basic(&v, &b); r.multiple = bool(b)}
		case "directory":    {b: b32; if db.iter_type(&v) == T_BOOL do db.iter_basic(&v, &b); r.directory = bool(b)}
		case "current_name": r.current_name = iter_string(&v)
		case "current_folder": r.current_folder = iter_bytes(&v)
		case "current_file":
			if f := iter_bytes(&v); f != "" {
				r.current_folder = f[:max(strings.last_index_byte(f, '/'), 0)]
				r.current_name = f[strings.last_index_byte(f, '/') + 1:]
			}
		case "filters":      read_filters(&v, &r.filters)
		}
		db.iter_next(&dict)
	}
	return
}

// The command line for the chooser window (the same program, `--choose`).
chooser_argv :: proc(r: Chooser_Request) -> [dynamic]string {
	exe, _ := os.get_executable_path(context.temp_allocator)
	if t := os.get_env("AME_CHOOSER_EXE", context.temp_allocator); t != "" do exe = t // tests: a script in place of the window
	argv := make([dynamic]string, context.temp_allocator)
	append(&argv, exe, "--choose", "save" if r.save else ("folder" if r.directory else "open"))
	if r.multiple do append(&argv, "--multiple")
	if r.title != "" do append(&argv, "--title", r.title)
	if r.accept != "" do append(&argv, "--accept", r.accept)
	if r.current_name != "" do append(&argv, "--name", r.current_name)
	if r.current_folder != "" do append(&argv, "--folder", r.current_folder)
	for f in r.filters do append(&argv, "--filter", strings.concatenate({f.name, "|", f.patterns}, context.temp_allocator))
	return argv
}

// The URIs of ShowFolders / ShowItems (as uris, s startup_id) as local paths.
@(private = "file")
read_uris :: proc(msg: rawptr) -> [dynamic]string {
	out := make([dynamic]string, context.temp_allocator)
	it: DBusIter
	if !db.iter_init(msg, &it) || db.iter_type(&it) != T_ARRAY do return out
	arr: DBusIter
	db.iter_recurse(&it, &arr)
	for db.iter_type(&arr) == T_STRING {
		if p := uri_path(iter_string(&arr)); p != "" do append(&out, p)
		db.iter_next(&arr)
	}
	return out
}

// "file:///a%20b" → "/a b" ("" for other schemes); plain absolute paths pass through.
uri_path :: proc(uri: string) -> string {
	if strings.has_prefix(uri, "/") do return uri
	if !strings.has_prefix(uri, "file://") do return ""
	p := uri[7:]
	if i := strings.index_byte(p, '/'); i > 0 do p = p[i:] // file://host/path
	else if i < 0 do return ""
	b := strings.builder_make(context.temp_allocator)
	for i := 0; i < len(p); i += 1 {
		if p[i] == '%' && i + 2 < len(p) {
			if v, ok := strconv.parse_uint(p[i + 1:i + 3], 16); ok {
				strings.write_byte(&b, u8(v))
				i += 2
				continue
			}
		}
		strings.write_byte(&b, p[i])
	}
	return strings.to_string(b)
}

// Groups the items by folder: one window per folder, with its items selected
// (ShowFolders: the folders themselves are opened).
fm1_windows :: proc(paths: []string, folders: bool) -> [dynamic][dynamic]string {
	out := make([dynamic][dynamic]string, context.temp_allocator)
	outer: for p in paths {
		if folders {
			w := make([dynamic]string, context.temp_allocator)
			append(&w, p)
			append(&out, w)
			continue
		}
		dir := filepath.dir(p)
		for &w in out do if filepath.dir(w[0]) == dir {
			append(&w, p)
			continue outer
		}
		w := make([dynamic]string, context.temp_allocator)
		append(&w, p)
		append(&out, w)
	}
	return out
}

// Starts a window (detached: a double fork, so no zombies are left to reap).
@(private = "file")
launch_window :: proc(args: []string) {
	exe, _ := os.get_executable_path(context.temp_allocator)
	cargs := make([dynamic]cstring, context.temp_allocator)
	append(&cargs, strings.clone_to_cstring(exe, context.temp_allocator))
	for a in args do append(&cargs, strings.clone_to_cstring(a, context.temp_allocator))
	append(&cargs, nil)
	pid := posix.fork()
	if pid == 0 {
		if posix.fork() == 0 {
			posix.setsid()
			posix.execv(cargs[0], raw_data(cargs))
		}
		posix._exit(0)
	}
	if pid > 0 do posix.waitpid(pid, nil, {})
}

// ---------------------------------------------------------------------------
// Replying

@(private = "file")
reply :: proc(conn, msg: rawptr, response: u32, paths: []string) {
	ret := db.new_return(msg)
	if ret == nil do return
	it, arr, de, va, list: DBusIter
	db.iter_init_append(ret, &it)
	resp := response
	db.iter_append_basic(&it, T_UINT32, &resp)
	db.iter_open(&it, T_ARRAY, "{sv}", &arr)
	if response == 0 {
		db.iter_open(&arr, T_DICT, nil, &de)
		key: cstring = "uris"
		db.iter_append_basic(&de, T_STRING, &key)
		db.iter_open(&de, T_VARIANT, "as", &va)
		db.iter_open(&va, T_ARRAY, "s", &list)
		for p in paths {
			uri := strings.clone_to_cstring(file_uri(p), context.temp_allocator)
			db.iter_append_basic(&list, T_STRING, &uri)
		}
		db.iter_close(&va, &list)
		db.iter_close(&de, &va)
		db.iter_close(&arr, &de)
	}
	db.iter_close(&it, &arr)
	db.send(conn, ret, nil)
	db.flush(conn)
	db.msg_unref(ret)
}

// A chooser window that is open for a request.
@(private = "file")
Pending :: struct {
	msg:    rawptr, // the method call, ref'd until answered
	handle: string, // its Request object path (Close cancels it)
	pid:    posix.pid_t,
	out:    posix.FD, // read end of the window's stdout
	buf:    [dynamic]u8,
}

// `ame-filemanager --portal`: serve file chooser requests until idle for 10 minutes.
portal_main :: proc() -> int {
	if !load_dbus() {
		fmt.eprintln("ame-filemanager --portal: libdbus-1 not found")
		return 1
	}
	err: DBusError
	db.error_init(&err)
	conn := db.bus_get(0, &err) // DBUS_BUS_SESSION
	if conn == nil || db.error_is_set(&err) do return 1
	// DO_NOT_QUEUE; 1 = primary owner. Either name is enough to be useful.
	got_portal := db.request_name(conn, PORTAL_NAME, 4, &err) == 1
	db.error_init(&err)
	got_fm1 := db.request_name(conn, FM1_NAME, 4, &err) == 1
	if !got_portal && !got_fm1 do return 1
	bus_fd: c.int = -1
	db.get_unix_fd(conn, &bus_fd)
	pending := make([dynamic]Pending)
	idle_since := ticks_ms()
	for {
		db.read_write(conn, 0) // what has arrived; sends what is queued
		for msg := db.pop_message(conn); msg != nil; msg = db.pop_message(conn) {
			defer db.msg_unref(msg)
			if db.msg_type(msg) != 1 do continue // method calls only
			iface, member := string(db.msg_iface(msg)), string(db.msg_member(msg))
			switch {
			case iface == PORTAL_IFACE && (member == "OpenFile" || member == "SaveFile"):
				req, handle := read_request(msg, member == "SaveFile")
				argv := chooser_argv(req)
				fds: [2]posix.FD
				if posix.pipe(&fds) != .OK {reply(conn, msg, 2, nil); continue}
				pid := posix.fork()
				if pid == 0 {
					posix.dup2(fds[1], 1)
					posix.close(fds[0])
					cargs := make([dynamic]cstring, context.temp_allocator)
					for a in argv do append(&cargs, strings.clone_to_cstring(a, context.temp_allocator))
					append(&cargs, nil)
					posix.execv(cargs[0], raw_data(cargs))
					posix._exit(127)
				}
				posix.close(fds[1])
				if pid < 0 {posix.close(fds[0]); reply(conn, msg, 2, nil); continue}
				posix.fcntl(fds[0], .SETFL, posix.fcntl(fds[0], .GETFL) | posix.O_NONBLOCK)
				append(&pending, Pending{db.msg_ref(msg), strings.clone(handle), pid, fds[0], make([dynamic]u8)})
			case iface == FM1_NAME && (member == "ShowFolders" || member == "ShowItems" || member == "ShowItemProperties"):
				for w in fm1_windows(read_uris(msg)[:], member == "ShowFolders") do launch_window(w[:])
				if r := db.new_return(msg); r != nil {db.send(conn, r, nil); db.msg_unref(r)}
				idle_since = ticks_ms()
			case iface == PORTAL_IFACE && member == "SaveFiles":
				reply(conn, msg, 2, nil) // several files into one folder: not offered
			case iface == "org.freedesktop.impl.portal.Request" && member == "Close":
				path := string(db.msg_path(msg))
				for p in pending do if p.handle == path do posix.kill(p.pid, .SIGTERM)
				if r := db.new_return(msg); r != nil {db.send(conn, r, nil); db.msg_unref(r)}
			case:
				if e := db.new_error(msg, "org.freedesktop.DBus.Error.UnknownMethod", "not supported"); e != nil {db.send(conn, e, nil); db.msg_unref(e)}
			}
		}
		// finished choosers: read what they printed, answer
		for i := len(pending) - 1; i >= 0; i -= 1 {
			p := &pending[i]
			chunk: [4096]u8
			for {
				n := posix.read(p.out, &chunk[0], len(chunk))
				if n <= 0 do break
				append(&p.buf, ..chunk[:n])
			}
			status: c.int
			if posix.waitpid(p.pid, &status, {.NOHANG}) != p.pid do continue
			for { // whatever is still in the pipe
				n := posix.read(p.out, &chunk[0], len(chunk))
				if n <= 0 do break
				append(&p.buf, ..chunk[:n])
			}
			ok := posix.WIFEXITED(status) && posix.WEXITSTATUS(status) == 0
			paths := make([dynamic]string, context.temp_allocator)
			text := string(p.buf[:])
			for line in strings.split_lines_iterator(&text) do if strings.has_prefix(line, "/") do append(&paths, line)
			reply(conn, p.msg, 0 if ok && len(paths) > 0 else 1, paths[:])
			db.msg_unref(p.msg)
			posix.close(p.out)
			delete(p.buf)
			delete(p.handle)
			unordered_remove(&pending, i)
			idle_since = ticks_ms()
		}
		free_all(context.temp_allocator)
		if len(pending) == 0 && ticks_ms() - idle_since > 10 * 60 * 1000 do return 0 // D-Bus starts us again
		db.flush(conn)
		// sleep until the bus or a chooser window has something (no polling while idle)
		pfds := make([dynamic]posix.pollfd, context.temp_allocator)
		append(&pfds, posix.pollfd{fd = posix.FD(bus_fd), events = {.IN}})
		for p in pending do append(&pfds, posix.pollfd{fd = p.out, events = {.IN}})
		// a chooser's own children may keep its pipe open after it exits: look again each second
		wait := 1000 if len(pending) > 0 else int(max(10 * 60 * 1000 - (ticks_ms() - idle_since), 0)) + 10
		posix.poll(raw_data(pfds), posix.nfds_t(len(pfds)), c.int(wait))
	}
}
