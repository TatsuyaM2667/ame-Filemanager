package main

// Processes and waiting on Windows (sys_unix.odin has the Unix one). A started process's
// handle stays open until it is reaped, so its id can't be reused meanwhile.

import "core:hash"
import "core:os"
import "core:strings"
import win "core:sys/windows"

foreign import ntdll "system:ntdll.lib"

foreign import kernel32 "system:Kernel32.lib"

@(default_calling_convention = "system", private = "file")
foreign kernel32 {
	CreateJobObjectW :: proc(sa: rawptr, name: win.LPCWSTR) -> win.HANDLE ---
	SetInformationJobObject :: proc(job: win.HANDLE, class: i32, info: rawptr, size: u32) -> win.BOOL ---
	AssignProcessToJobObject :: proc(job, process: win.HANDLE) -> win.BOOL ---
	FindFirstFileExW :: proc(name: win.LPCWSTR, level: i32, data: ^win.WIN32_FIND_DATAW, op: i32, filter: rawptr, flags: u32) -> win.HANDLE ---
	GetVolumePathNameW :: proc(path: win.LPCWSTR, out: [^]u16, n: u32) -> win.BOOL ---
	PeekNamedPipe :: proc(pipe: win.HANDLE, buf: rawptr, size: u32, read, avail, left: ^u32) -> win.BOOL ---
}

@(default_calling_convention = "system", private = "file")
foreign ntdll {
	NtSuspendProcess :: proc(h: win.HANDLE) -> i32 ---
	NtResumeProcess :: proc(h: win.HANDLE) -> i32 ---
}

Pid :: i32
Wfd :: int // a HANDLE plat_wait can wait on; -1 = none

@(private = "file")
open_proc :: proc(pid: Pid, access: u32) -> win.HANDLE {
	if pid <= 0 do return nil
	return win.OpenProcess(access, false, u32(pid))
}

proc_pause :: proc(pid: Pid, paused: bool) {
	h := open_proc(pid, 0x0800) // PROCESS_SUSPEND_RESUME
	if h == nil do return
	if paused do NtSuspendProcess(h)
	else do NtResumeProcess(h)
	win.CloseHandle(h)
}

// No polite "please end" for a windowless child: it ends now.
proc_end :: proc(pid: Pid) {proc_kill(pid)}

proc_kill :: proc(pid: Pid) {
	h := open_proc(pid, 0x0001 | 0x100000) // PROCESS_TERMINATE | SYNCHRONIZE
	if h == nil do return
	win.TerminateProcess(h, 1)
	win.WaitForSingleObject(h, win.INFINITE)
	win.CloseHandle(h)
}

Reaped :: enum {Running, Ok, Failed, Gone}

proc_reap :: proc(pid: Pid) -> Reaped {
	h := open_proc(pid, 0x1000 | 0x100000) // PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE
	if h == nil do return .Gone
	defer win.CloseHandle(h)
	if win.WaitForSingleObject(h, 0) != win.WAIT_OBJECT_0 do return .Running
	code: u32
	win.GetExitCodeProcess(h, &code)
	return .Ok if code == 0 else .Failed
}

self_pid :: proc() -> int {return int(win.GetCurrentProcessId())}

// The process handle: signalled when it exits.
exit_waitable :: proc(p: os.Process) -> Wfd {
	return Wfd(p.handle) if p.handle != 0 else -1
}

close_waitable :: proc(w: Wfd) {
	if w >= 0 do win.CloseHandle(win.HANDLE(uintptr(w)))
}

// %TEMP% is per user on Windows.
private_dir :: proc() -> string {
	d, err := os.temp_directory(context.temp_allocator)
	return d if err == nil && d != "" else app_config_dir()
}

pipe_read :: proc(f: ^os.File, buf: []u8, timeout_ms: int) -> int {
	h := win.HANDLE(os.fd(f))
	waited := 0
	for {
		avail: u32
		if !PeekNamedPipe(h, nil, 0, nil, &avail, nil) do return -1 // the writer is gone
		if avail > 0 do break
		if waited >= timeout_ms do return 0
		win.Sleep(10) // shortcut: anonymous pipes can't be waited on; 10 ms polling, worker threads only
		waited += 10
	}
	n: u32
	if !win.ReadFile(h, raw_data(buf), u32(len(buf)), &n, nil) || n == 0 do return -1
	return int(n)
}

// For the document helper: a job object caps its memory and CPU time.
limit_self :: proc(mem_bytes: u64, cpu_seconds: u64) {
	Limits :: struct {
		per_process_time, per_job_time: i64,
		flags:                          u32,
		min_ws, max_ws:                 uintptr,
		active:                         u32,
		affinity:                       uintptr,
		priority, scheduling:           u32,
		io:                             [6]u64,
		process_mem, job_mem:           uintptr,
		peak_process, peak_job:         uintptr,
	}
	job := CreateJobObjectW(nil, nil)
	if job == nil do return
	l := Limits{per_process_time = i64(cpu_seconds) * 10_000_000, flags = 0x2 | 0x100, process_mem = uintptr(mem_bytes)} // PROCESS_TIME | PROCESS_MEMORY
	SetInformationJobObject(job, 9, &l, size_of(l)) // JobObjectExtendedLimitInformation
	AssignProcessToJobObject(job, win.GetCurrentProcess())
}

// ---------------------------------------------------------------------------
// Reading folders fast: FindFirstFileEx gives each entry's kind and size in one go.

Ent_Kind :: enum u8 {Other, Dir, File, Link}

Dir_Ent :: struct {
	name: string, // valid until the next dir_next
	kind: Ent_Kind,
	size: i64,
}

Dir_Iter :: struct {
	h:     win.HANDLE,
	data:  win.WIN32_FIND_DATAW,
	first: bool,
}

@(private = "file")
ent_of :: proc(d: ^win.WIN32_FIND_DATAW) -> Dir_Ent {
	e := Dir_Ent{size = i64(d.nFileSizeHigh) << 32 | i64(d.nFileSizeLow)}
	e.name, _ = win.wstring_to_utf8(win.wstring(&d.cFileName[0]), -1, context.temp_allocator)
	switch {
	case d.dwFileAttributes & 0x400 != 0: e.kind = .Link // a reparse point: not followed
	case d.dwFileAttributes & 0x10 != 0:  e.kind = .Dir
	case:                                 e.kind = .File
	}
	return e
}

dir_open :: proc(path: string) -> (it: Dir_Iter, ok: bool) {
	pattern := win.utf8_to_wstring(strings.concatenate({path, "\\*"}, context.temp_allocator), context.temp_allocator)
	it.h = FindFirstFileExW(pattern, 1, &it.data, 0, nil, 2) // FindExInfoBasic, FIND_FIRST_EX_LARGE_FETCH
	it.first = true
	return it, it.h != win.INVALID_HANDLE_VALUE
}

dir_close :: proc(it: ^Dir_Iter) {
	if it.h != win.INVALID_HANDLE_VALUE && it.h != nil do win.FindClose(it.h)
	it.h = nil
}

dir_next :: proc(it: ^Dir_Iter) -> (e: Dir_Ent, ok: bool) {
	for {
		if !it.first && !win.FindNextFileW(it.h, &it.data) do return
		it.first = false
		e = ent_of(&it.data)
		if e.name != "." && e.name != ".." do return e, true
	}
}

path_kind :: proc(path: string) -> (kind: Ent_Kind, size: i64, ok: bool) {
	data: win.WIN32_FIND_DATAW
	h := FindFirstFileExW(win.utf8_to_wstring(path, context.temp_allocator), 1, &data, 0, nil, 0)
	if h == win.INVALID_HANDLE_VALUE do return .Other, -1, false
	win.FindClose(h)
	e := ent_of(&data)
	return e.kind, e.size, true
}

entry_size :: proc(dir: string, e: Dir_Ent) -> i64 {return max(e.size, 0)}

// The volume a path is on, as a number (its mount point's name, hashed).
device_of :: proc(path: string) -> (dev: u64, ok: bool) {
	buf: [261]u16
	if !GetVolumePathNameW(win.utf8_to_wstring(path, context.temp_allocator), &buf[0], len(buf)) do return 0, false
	n := 0
	for n < len(buf) && buf[n] != 0 do n += 1
	return hash.fnv64a(([^]u8)(&buf[0])[:n * 2]), true
}

disk_space :: proc(path: string) -> (free, total: u64, ok: bool) {
	avail, all, all_free: win.ULARGE_INTEGER
	if !win.GetDiskFreeSpaceExW(win.utf8_to_wstring(path, context.temp_allocator), &avail, &all, &all_free) || all == 0 do return
	return u64(avail), u64(all), true
}
