package main

// Directory change notifications on Windows: ReadDirectoryChangesW on every watched folder,
// all completing on one I/O completion port that a small thread waits on (no 64-handle
// limit). The thread and worker threads wake the UI through one event handle.

import "base:runtime"
import "core:strings"
import "core:sync"
import "core:thread"
import win "core:sys/windows"

foreign import kernel32 "system:Kernel32.lib"

@(default_calling_convention = "system", private = "file")
foreign kernel32 {
	CreateIoCompletionPort :: proc(file, port: win.HANDLE, key: uintptr, threads: u32) -> win.HANDLE ---
	GetQueuedCompletionStatus :: proc(port: win.HANDLE, bytes: ^u32, key: ^uintptr, ov: ^^win.OVERLAPPED, ms: u32) -> win.BOOL ---
}

@(private = "file")
Dir_Watch :: struct {
	ov:      win.OVERLAPPED, // first: the completion hands back its address
	dir:     win.HANDLE,
	path:    string,
	removed: bool,
	armed:   bool, // a read is pending (its completion will come)
	buf:     [4096]u8 `fmt:"-"`,
}

@(private = "file") port: win.HANDLE
@(private = "file") wake_ev: win.HANDLE
@(private = "file") mu: sync.Mutex
@(private = "file") pending: [dynamic]string // changed folders (own copies), filled by the thread
@(private = "file") watched: map[string]^Dir_Watch

@(private = "file") FILTER :: 0x1 | 0x2 | 0x4 | 0x8 | 0x10 // file name, dir name, attributes, size, last write

watch_init :: proc() {
	wake_ev = win.CreateEventW(nil, false, false, nil)
	port = CreateIoCompletionPort(win.INVALID_HANDLE_VALUE, nil, 0, 1)
	if port != nil do thread.create_and_start(watcher)
}

watch_fds :: proc() -> []Wfd {
	@(static) buf: [1]Wfd
	if wake_ev == nil do return nil
	buf[0] = Wfd(uintptr(wake_ev))
	return buf[:]
}

wake :: proc "contextless" () {
	win.SetEvent(wake_ev)
}

@(private = "file")
arm :: proc(w: ^Dir_Watch) -> bool {
	w.ov = {}
	w.armed = bool(win.ReadDirectoryChangesW(w.dir, &w.buf[0], len(w.buf), false, FILTER, nil, &w.ov, nil))
	return w.armed
}

@(private = "file")
watcher :: proc() {
	for {
		n: u32
		key: uintptr
		ov: ^win.OVERLAPPED
		got := GetQueuedCompletionStatus(port, &n, &key, &ov, win.INFINITE)
		if ov == nil do continue
		w := (^Dir_Watch)(ov)
		sync.mutex_lock(&mu)
		w.armed = false
		if w.removed { // cancelled by watch_set: the last we hear of it
			delete(w.path)
			free(w)
		} else {
			append(&pending, strings.clone(w.path))
			if got do arm(w) // else the folder went away; watch_set drops it
		}
		sync.mutex_unlock(&mu)
		wake()
	}
}

watch_set :: proc(paths: []string) {
	if port == nil do return
	want := make(map[string]bool, context.temp_allocator)
	for p in paths do if p != "" do want[p] = true
	sync.mutex_lock(&mu)
	defer sync.mutex_unlock(&mu)
	drop := make([dynamic]string, context.temp_allocator)
	for p in watched do if p not_in want do append(&drop, p)
	for p in drop {
		w := watched[p]
		delete_key(&watched, p)
		win.CloseHandle(w.dir) // cancels the pending read: its completion comes back aborted
		if w.armed {
			w.removed = true // the thread frees it then
		} else {
			delete(w.path)
			free(w)
		}
	}
	for p in want {
		if p in watched do continue
		h := win.CreateFileW(win.utf8_to_wstring(p, context.temp_allocator), win.FILE_LIST_DIRECTORY,
			win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE, nil, win.OPEN_EXISTING,
			win.FILE_FLAG_BACKUP_SEMANTICS | win.FILE_FLAG_OVERLAPPED, nil)
		if h == win.INVALID_HANDLE_VALUE do continue
		w := new(Dir_Watch, runtime.heap_allocator())
		w.dir, w.path = h, strings.clone(p, runtime.heap_allocator())
		if CreateIoCompletionPort(h, port, 0, 0) == nil || !arm(w) {
			win.CloseHandle(h)
			delete(w.path)
			free(w)
			continue
		}
		watched[w.path] = w
	}
}

watch_poll :: proc() -> [dynamic]string {
	changed := make([dynamic]string, context.temp_allocator)
	sync.mutex_lock(&mu)
	defer sync.mutex_unlock(&mu)
	for p in pending {
		dup := p not_in watched // dropped meanwhile
		for c in changed do if c == p {dup = true; break}
		if !dup do append(&changed, strings.clone(p, context.temp_allocator))
		delete(p)
	}
	clear(&pending)
	return changed
}
