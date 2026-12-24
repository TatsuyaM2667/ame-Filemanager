#+build linux, freebsd, openbsd, netbsd, darwin
package main

// Processes and waiting, the Unix way (sys_windows.odin has the Windows one).

import "core:c"
import "core:os"
import "core:strings"
import "core:sys/posix"

Pid :: posix.pid_t
Wfd :: posix.FD // what plat_wait can sleep on

// Pauses / resumes a process (music, video, audio preview).
proc_pause :: proc(pid: Pid, paused: bool) {
	if pid > 0 do posix.kill(pid, .SIGSTOP if paused else .SIGCONT)
}

// Asks it to end and waits for it (a stopped process must be continued to get the signal).
proc_end :: proc(pid: Pid) {
	if pid <= 0 do return
	posix.kill(pid, .SIGCONT)
	posix.kill(pid, .SIGTERM)
	status: c.int
	posix.waitpid(pid, &status, {})
}

// Ends it at once and waits for it.
proc_kill :: proc(pid: Pid) {
	if pid <= 0 do return
	posix.kill(pid, .SIGKILL)
	status: c.int
	posix.waitpid(pid, &status, {})
}

Reaped :: enum {Running, Ok, Failed, Gone}

// Without blocking: has it exited, and how.
proc_reap :: proc(pid: Pid) -> Reaped {
	status: c.int
	r := posix.waitpid(pid, &status, {.NOHANG})
	if r == 0 do return .Running
	if r < 0 do return .Gone // already reaped by whoever waited for it (viewer audio, video)
	return .Ok if posix.WIFEXITED(status) && posix.WEXITSTATUS(status) == 0 else .Failed
}

self_pid :: proc() -> int {return int(posix.getpid())}

// What becomes ready when a started process exits: its pidfd on Linux, nothing elsewhere.
exit_waitable :: proc(p: os.Process) -> Wfd {
	when ODIN_OS == .Linux {
		if p.handle != 0 && p.handle != ~uintptr(0) {
			fd := Wfd(p.handle)
			posix.fcntl(fd, .SETFD, posix.FD_CLOEXEC)
			return fd
		}
	}
	return -1
}

close_waitable :: proc(w: Wfd) {
	if w >= 0 do posix.close(w)
}

@(private = "file") private_tmp: string

// Scratch space only we can write: XDG_RUNTIME_DIR, or our own mkdtemp folder (0700) —
// never a guessable name in shared /tmp, where another user could plant a symlink.
private_dir :: proc() -> string {
	if dir := os.get_env("XDG_RUNTIME_DIR", context.temp_allocator); dir != "" do return dir
	if private_tmp == "" {
		tmpl := [?]u8{'/', 't', 'm', 'p', '/', 'a', 'm', 'e', '-', 'f', 'm', '-', 'X', 'X', 'X', 'X', 'X', 'X', 0}
		if d := posix.mkdtemp(&tmpl[0]); d != nil do private_tmp = strings.clone(string(d))
	}
	return private_tmp if private_tmp != "" else app_config_dir() // still private, if all else fails
}

// Reads what the pipe has within timeout_ms: >0 bytes, 0 = nothing yet, -1 = closed or failed.
pipe_read :: proc(f: ^os.File, buf: []u8, timeout_ms: int) -> int {
	fd := posix.FD(os.fd(f))
	pfd := posix.pollfd{fd = fd, events = {.IN}}
	r := posix.poll(&pfd, 1, c.int(timeout_ms))
	if r == 0 do return 0
	if r < 0 do return -1
	n := posix.read(fd, raw_data(buf), len(buf))
	return int(n) if n > 0 else -1
}

// For the document helper: a hostile file gets this much memory and CPU, then the kernel stops it.
limit_self :: proc(mem_bytes: u64, cpu_seconds: u64) {
	lim := posix.rlimit{rlim_cur = posix.rlim_t(mem_bytes), rlim_max = posix.rlim_t(mem_bytes)}
	posix.setrlimit(.AS, &lim)
	cpu := posix.rlimit{rlim_cur = posix.rlim_t(cpu_seconds), rlim_max = posix.rlim_t(cpu_seconds)}
	posix.setrlimit(.CPU, &cpu)
}

// ---------------------------------------------------------------------------
// Reading folders fast: readdir's d_type says what each entry is, so a stat is needed
// only for sizes (and on filesystems that leave d_type unknown).

Ent_Kind :: enum u8 {Other, Dir, File, Link}

Dir_Ent :: struct {
	name: string, // valid until the next dir_next
	kind: Ent_Kind,
	size: i64, // -1: not known without a stat (entry_size)
}

Dir_Iter :: struct {
	d:    posix.DIR,
	path: string,
}

dir_open :: proc(path: string) -> (it: Dir_Iter, ok: bool) {
	it.d = posix.opendir(strings.clone_to_cstring(path, context.temp_allocator))
	it.path = path
	return it, it.d != nil
}

dir_close :: proc(it: ^Dir_Iter) {
	if it.d != nil do posix.closedir(it.d)
	it.d = nil
}

// The next entry, skipping . and ..
dir_next :: proc(it: ^Dir_Iter) -> (e: Dir_Ent, ok: bool) {
	for {
		ent := posix.readdir(it.d)
		if ent == nil do return
		e.name = string(cstring(&ent.d_name[0]))
		if e.name == "." || e.name == ".." do continue
		e.size = -1
		#partial switch ent.d_type {
		case .DIR: e.kind = .Dir
		case .REG: e.kind = .File
		case .LNK: e.kind = .Link
		case .UNKNOWN: // some filesystems don't fill d_type
			e.kind, e.size, _ = path_kind(strings.concatenate({it.path, "/", e.name}, context.temp_allocator))
		case: e.kind = .Other
		}
		return e, true
	}
}

// What a path is (not following a symlink at its end), with its size.
path_kind :: proc(path: string) -> (kind: Ent_Kind, size: i64, ok: bool) {
	st: posix.stat_t
	if posix.lstat(strings.clone_to_cstring(path, context.temp_allocator), &st) != .OK do return .Other, -1, false
	switch {
	case posix.S_ISDIR(st.st_mode): kind = .Dir
	case posix.S_ISREG(st.st_mode): kind = .File
	case posix.S_ISLNK(st.st_mode): kind = .Link
	}
	return kind, i64(st.st_size), true
}

// An entry's size (following symlinks for files), 0 if unknown.
entry_size :: proc(dir: string, e: Dir_Ent) -> i64 {
	if e.size >= 0 do return e.size
	st: posix.stat_t
	if posix.stat(strings.clone_to_cstring(strings.concatenate({dir, "/", e.name}, context.temp_allocator), context.temp_allocator), &st) != .OK do return 0
	return i64(st.st_size)
}

// Which filesystem a path is on (for "same drive: move, else copy"); ok=false if unreadable.
device_of :: proc(path: string) -> (dev: u64, ok: bool) {
	st: posix.stat_t
	if posix.stat(strings.clone_to_cstring(path, context.temp_allocator), &st) != .OK do return 0, false
	return u64(st.st_dev), true
}

disk_space :: proc(path: string) -> (free, total: u64, ok: bool) {
	v: posix.statvfs_t
	if posix.statvfs(strings.clone_to_cstring(path, context.temp_allocator), &v) != .OK || v.f_blocks == 0 do return
	return u64(v.f_bavail) * u64(v.f_frsize), u64(v.f_blocks) * u64(v.f_frsize), true
}
