#+build linux, freebsd, openbsd, netbsd, darwin
package main

// The terminal panel's program on a Unix pseudo-terminal (pty_windows.odin: ConPTY).

import "core:c"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"

foreign import libc_term "system:c"
@(default_calling_convention = "c")
foreign libc_term {
	@(link_name = "ioctl") c_ioctl :: proc(fd: c.int, req: c.ulong, #c_vararg args: ..any) -> c.int ---
	@(link_name = "execve") c_execve :: proc(path: cstring, argv: [^]cstring, envp: [^]cstring) -> c.int ---
}

when ODIN_OS == .Linux {
	TIOCSWINSZ :: 0x5414
	TIOCSCTTY :: 0x540E
} else {
	TIOCSWINSZ :: 0x80087467
	TIOCSCTTY :: 0x20007461
}

@(private = "file")
Winsize :: struct {
	row, col, xpix, ypix: u16,
}

Pty :: struct {
	fd:     posix.FD,
	pid:    posix.pid_t,
	status: c.int,
}

// Ctrl+E Ctrl+U: to the end of the line, then erase it — a clean prompt first.
LINE_CLEAR :: "\x05\x15"

default_shell :: proc() -> string {
	sh := os.get_env("SHELL", context.temp_allocator)
	return sh if sh != "" else "/bin/sh"
}

// Leading space: not saved in the shell's history (HISTCONTROL=ignorespace / setopt histignorespace).
cd_command :: proc(dir: string) -> string {
	return strings.concatenate({LINE_CLEAR, " cd -- ", shell_quote(dir), "\r"}, context.temp_allocator)
}

pty_resize :: proc(t: ^Term, cols, rows: int) {
	if t.fd > 0 {
		ws := Winsize{u16(rows), u16(cols), 0, 0}
		c_ioctl(c.int(t.fd), TIOCSWINSZ, &ws)
	}
}

pty_wfds :: proc(t: ^Term, out: ^[dynamic]Wfd) {append(out, t.fd)}

pty_exit_ok :: proc(t: ^Term) -> bool {return posix.WIFEXITED(t.status) && posix.WEXITSTATUS(t.status) == 0}

// Runs argv on a new pty in dir. nil if it can't start.
term_spawn :: proc(argv: []string, dir: string, cols, rows: int) -> ^Term {
	fd := posix.posix_openpt({.RDWR, .NOCTTY})
	if fd < 0 do return nil
	if posix.grantpt(fd) != .OK || posix.unlockpt(fd) != .OK {
		posix.close(fd)
		return nil
	}
	slave := strings.clone_to_cstring(string(posix.ptsname(fd)), context.temp_allocator)
	// everything the child needs is prepared here: after fork only async-signal-safe calls
	exe := find_in_path(argv[0])
	if exe == "" {
		posix.close(fd)
		return nil
	}
	cexe := strings.clone_to_cstring(exe, context.temp_allocator)
	cargs := make([dynamic]cstring, context.temp_allocator)
	for a in argv do append(&cargs, strings.clone_to_cstring(a, context.temp_allocator))
	append(&cargs, nil)
	env := make([dynamic]cstring, context.temp_allocator)
	envs, _ := os.environ(context.temp_allocator)
	for e in envs {
		if strings.has_prefix(e, "TERM=") || strings.has_prefix(e, "COLORTERM=") || strings.has_prefix(e, "COLUMNS=") || strings.has_prefix(e, "LINES=") do continue
		append(&env, strings.clone_to_cstring(e, context.temp_allocator))
	}
	append(&env, "TERM=xterm-256color", "COLORTERM=truecolor", nil)
	cdir := strings.clone_to_cstring(dir, context.temp_allocator)
	ws := Winsize{u16(rows), u16(cols), 0, 0}
	c_ioctl(c.int(fd), TIOCSWINSZ, &ws)
	pid := posix.fork()
	if pid == 0 {
		posix.setsid()
		s := posix.open(slave, {.RDWR})
		if s < 0 do posix._exit(127)
		c_ioctl(c.int(s), TIOCSCTTY, c.int(0))
		posix.dup2(s, 0)
		posix.dup2(s, 1)
		posix.dup2(s, 2)
		if s > 2 do posix.close(s)
		posix.close(fd)
		posix.chdir(cdir)
		c_execve(cexe, raw_data(cargs), raw_data(env))
		posix._exit(127)
	}
	if pid < 0 {
		posix.close(fd)
		return nil
	}
	posix.fcntl(fd, .SETFL, posix.fcntl(fd, .GETFL) | posix.O_NONBLOCK)
	posix.fcntl(fd, .SETFD, posix.FD_CLOEXEC) // other children (xdg-open…) don't get it
	t := new(Term)
	term_init(t, cols, rows)
	t.fd, t.pid = fd, pid
	return t
}

find_in_path :: proc(name: string) -> string {
	if strings.contains_rune(name, '/') do return name if os.exists(name) else ""
	for d in strings.split(os.get_env("PATH", context.temp_allocator), ":", context.temp_allocator) {
		p, _ := filepath.join({d if d != "" else ".", name}, context.temp_allocator)
		if fi, err := os.stat(p, context.temp_allocator); err == nil && fi.type != .Directory do return p
	}
	return ""
}

term_write :: proc(t: ^Term, s: string) {
	if t == nil || t.exited do return
	data := transmute([]u8)s
	for len(data) > 0 {
		n := posix.write(t.fd, raw_data(data), len(data))
		if n <= 0 do break
		data = data[n:]
	}
}

// Reads what the program wrote; true if the screen changed.
term_read :: proc(t: ^Term) -> bool {
	if t == nil || t.exited do return false
	buf: [16384]u8 = ---
	changed := false
	reply := make([dynamic]u8, context.temp_allocator)
	for {
		n := posix.read(t.fd, &buf[0], len(buf))
		if n > 0 {
			term_feed(t, buf[:n], &reply)
			changed = true
			continue
		}
		if n < 0 && posix.errno() == .EAGAIN do break
		// EOF / EIO: the program is gone
		t.exited = true
		posix.waitpid(t.pid, &t.status, {})
		posix.close(t.fd)
		changed = true
		break
	}
	if len(reply) > 0 do term_write(t, string(reply[:]))
	if changed do t.view_off = 0
	return changed
}

term_kill :: proc(t: ^Term) {
	if t == nil do return
	if !t.exited {
		posix.kill(-t.pid, .SIGHUP) // its whole session
		posix.kill(t.pid, .SIGHUP)
		posix.close(t.fd)
		posix.waitpid(t.pid, &t.status, {})
	}
	term_free(t)
	free(t)
}

// The shell is waiting at its prompt (no program of its own in the foreground).
term_idle :: proc(t: ^Term) -> bool {return t != nil && !t.exited && posix.tcgetpgrp(t.fd) == t.pid}

// The shell's current folder, "" if unknown (proc_cwd_<os>.odin).
term_cwd :: proc(t: ^Term) -> string {return proc_cwd(t.pid)}


// $EDITOR on a file in the panel (bulk rename); vi when none is set.
editor_argv :: proc(editor, file: string) -> []string {
	ed := editor if editor != "" else "vi"
	return slice_of({"sh", "-c", strings.concatenate({ed, " ", shell_quote(file)}, context.temp_allocator)})
}
