package main

// Terminal panel (F4, like Dolphin's): a shell on a pseudo-terminal under the file view,
// drawn by a small VT/xterm emulator. It follows the folder you open (cd is typed for you
// while the shell is idle at its prompt), and the view follows the shell's cd on Linux.
// Wayland can't embed another app's window, so ame-Terminal is one click away instead
// (端末で開く / the panel's button opens the configured terminal in the same folder).

import "core:c"
import "core:fmt"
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

// A cell: colors are 0xRRGGBB with C_SET (0 = the default color); attributes ride in fg.
Cell :: struct {
	r:      rune, // 0 = blank, -1 = right half of a wide character
	fg, bg: u32,
}
C_SET :: u32(1) << 24
A_BOLD :: u32(1) << 25
A_REV :: u32(1) << 26
A_UL :: u32(1) << 27

TERM_HISTORY :: 1000 // lines kept above the screen

Term :: struct {
	fd:                     posix.FD,
	pid:                    posix.pid_t,
	cols, rows:             int,
	grid:                   [dynamic]Cell, // rows*cols
	saved:                  [dynamic]Cell, // the main screen while the alternate one is up
	alt:                    bool,
	history:                [dynamic]Cell, // scrolled-off lines, cols cells each
	view_off:               int, // lines scrolled back (0 = live)
	cx, cy, scx, scy:       int,
	top, bot:               int, // scroll region (inclusive)
	fg, bg:                 u32, // the pen
	wrap_next:              bool,
	cursor_hidden:          bool,
	app_cursor, bracketed:  bool, // DECCKM, bracketed paste
	st:                     u8, // parser: 0 text, 1 ESC, 2 CSI, 3 OSC, 4 skip one byte, 5 ESC inside OSC
	params:                 [16]int,
	np:                     int,
	priv:                   u8,
	utf:                    [4]u8,
	un, need:               int,
	exited:                 bool,
	status:                 c.int,
}

// ---------------------------------------------------------------------------
// Emulator (no I/O: unit-testable)

term_init :: proc(t: ^Term, cols, rows: int) {
	t.cols, t.rows = max(cols, 2), max(rows, 1)
	resize(&t.grid, t.cols * t.rows)
	for &c in t.grid do c = {}
	t.top, t.bot = 0, t.rows - 1
}

term_free :: proc(t: ^Term) {
	delete(t.grid)
	delete(t.saved)
	delete(t.history)
}

@(private = "file")
blank :: proc(t: ^Term) -> Cell {return {0, 0, t.bg & ~(A_BOLD | A_REV | A_UL)}}

@(private = "file")
clear_cells :: proc(t: ^Term, from, to: int) {
	b := blank(t)
	for i in max(from, 0) ..< min(to, len(t.grid)) do t.grid[i] = b
}

// Scrolls the region up by n (the top line goes to the history on the main screen).
@(private = "file")
scroll_up :: proc(t: ^Term, n: int) {
	for _ in 0 ..< n {
		if t.top == 0 && !t.alt {
			append(&t.history, ..t.grid[:t.cols])
			if len(t.history) > (TERM_HISTORY + 100) * t.cols do remove_range(&t.history, 0, 100 * t.cols)
		}
		copy(t.grid[t.top * t.cols:(t.bot) * t.cols], t.grid[(t.top + 1) * t.cols:(t.bot + 1) * t.cols])
		clear_cells(t, t.bot * t.cols, (t.bot + 1) * t.cols)
	}
}

@(private = "file")
scroll_down :: proc(t: ^Term, n: int) {
	for _ in 0 ..< n {
		copy(t.grid[(t.top + 1) * t.cols:(t.bot + 1) * t.cols], t.grid[t.top * t.cols:t.bot * t.cols])
		clear_cells(t, t.top * t.cols, (t.top + 1) * t.cols)
	}
}

@(private = "file")
linefeed :: proc(t: ^Term) {
	if t.cy == t.bot do scroll_up(t, 1)
	else if t.cy < t.rows - 1 do t.cy += 1
}

// East Asian wide characters take two cells.
rune_wide :: proc(r: rune) -> bool {
	switch r {
	case 0x1100 ..= 0x115F, 0x2E80 ..= 0x303E, 0x3041 ..= 0x33FF, 0x3400 ..= 0x4DBF, 0x4E00 ..= 0x9FFF, 0xA000 ..= 0xA4CF,
	     0xAC00 ..= 0xD7A3, 0xF900 ..= 0xFAFF, 0xFE30 ..= 0xFE4F, 0xFF00 ..= 0xFF60, 0xFFE0 ..= 0xFFE6,
	     0x1F300 ..= 0x1F64F, 0x1F900 ..= 0x1F9FF, 0x20000 ..= 0x3FFFD:
		return true
	}
	return false
}

@(private = "file")
put :: proc(t: ^Term, r: rune) {
	w := 2 if rune_wide(r) else 1
	if t.wrap_next || t.cx + w > t.cols {
		t.cx = 0
		linefeed(t)
	}
	t.wrap_next = false
	i := t.cy * t.cols + t.cx
	t.grid[i] = {r, t.fg, t.bg}
	if w == 2 do t.grid[i + 1] = {-1, t.fg, t.bg}
	t.cx += w
	if t.cx >= t.cols {
		t.cx = t.cols - 1
		t.wrap_next = true
	}
}

// Feeds output of the program; reply collects answers to queries (cursor position…).
term_feed :: proc(t: ^Term, data: []u8, reply: ^[dynamic]u8 = nil) {
	for b in data {
		switch t.st {
		case 0:
			if t.need > 0 {
				if b & 0xC0 != 0x80 {t.need = 0; continue} // broken sequence
				t.utf[t.un] = b
				t.un += 1
				if t.un == t.need + 1 {
					r: rune
					switch t.need {
					case 1: r = rune(t.utf[0] & 0x1F) << 6 | rune(t.utf[1] & 0x3F)
					case 2: r = rune(t.utf[0] & 0x0F) << 12 | rune(t.utf[1] & 0x3F) << 6 | rune(t.utf[2] & 0x3F)
					case 3: r = rune(t.utf[0] & 0x07) << 18 | rune(t.utf[1] & 0x3F) << 12 | rune(t.utf[2] & 0x3F) << 6 | rune(t.utf[3] & 0x3F)
					}
					t.need = 0
					put(t, r)
				}
				continue
			}
			switch b {
			case 0x1b:             t.st = 1
			case '\r':             t.cx, t.wrap_next = 0, false
			case '\n', 0x0b, 0x0c: linefeed(t); t.wrap_next = false
			case '\b':             t.cx = max(t.cx - 1, 0); t.wrap_next = false
			case '\t':             t.cx = min((t.cx / 8 + 1) * 8, t.cols - 1)
			case 0xC0 ..= 0xDF:    t.utf[0], t.un, t.need = b, 1, 1
			case 0xE0 ..= 0xEF:    t.utf[0], t.un, t.need = b, 1, 2
			case 0xF0 ..= 0xF7:    t.utf[0], t.un, t.need = b, 1, 3
			case 0x20 ..= 0x7E:    put(t, rune(b))
			}
		case 1:
			t.st = 0
			switch b {
			case '[':
				t.st, t.np, t.priv = 2, 0, 0
				t.params = {}
			case ']':      t.st = 3
			case '(', ')', '*', '+', '#': t.st = 4
			case '7':      t.scx, t.scy = t.cx, t.cy
			case '8':      t.cx, t.cy = t.scx, t.scy
			case 'D':      linefeed(t)
			case 'E':      t.cx = 0; linefeed(t)
			case 'M':
				if t.cy == t.top do scroll_down(t, 1)
				else if t.cy > 0 do t.cy -= 1
			case 'c':
				t.fg, t.bg = 0, 0
				term_init(t, t.cols, t.rows)
				t.cx, t.cy = 0, 0
			}
		case 2:
			switch b {
			case '0' ..= '9':
				t.params[t.np] = t.params[t.np] * 10 + int(b - '0')
			case ';', ':':
				if t.np < len(t.params) - 1 do t.np += 1
			case '?', '>', '<', '=':
				t.priv = b
			case 0x20 ..= 0x2F:
			case 0x40 ..= 0x7E:
				t.st = 0
				csi(t, b, reply)
			case:
				t.st = 0
			}
		case 3:
			if b == 0x07 do t.st = 0
			else if b == 0x1b do t.st = 5
		case 4:
			t.st = 0
		case 5:
			t.st = 0 if b == '\\' else 3
		}
	}
}

@(private = "file")
csi :: proc(t: ^Term, final: u8, reply: ^[dynamic]u8) {
	p := t.params[:t.np + 1]
	n := max(p[0], 1)
	t.wrap_next = false
	switch final {
	case 'A': t.cy = max(t.cy - n, 0)
	case 'B': t.cy = min(t.cy + n, t.rows - 1)
	case 'C': t.cx = min(t.cx + n, t.cols - 1)
	case 'D': t.cx = max(t.cx - n, 0)
	case 'E': t.cx, t.cy = 0, min(t.cy + n, t.rows - 1)
	case 'F': t.cx, t.cy = 0, max(t.cy - n, 0)
	case 'G', '`': t.cx = clamp(n - 1, 0, t.cols - 1)
	case 'd': t.cy = clamp(n - 1, 0, t.rows - 1)
	case 'H', 'f':
		t.cy = clamp(max(p[0], 1) - 1, 0, t.rows - 1)
		t.cx = clamp(max(p[1] if len(p) > 1 else 1, 1) - 1, 0, t.cols - 1)
	case 'J':
		here := t.cy * t.cols + t.cx
		switch p[0] {
		case 0: clear_cells(t, here, len(t.grid))
		case 1: clear_cells(t, 0, here + 1)
		case:   clear_cells(t, 0, len(t.grid))
		}
	case 'K':
		row := t.cy * t.cols
		switch p[0] {
		case 0: clear_cells(t, row + t.cx, row + t.cols)
		case 1: clear_cells(t, row, row + t.cx + 1)
		case:   clear_cells(t, row, row + t.cols)
		}
	case 'L', 'M':
		if t.cy < t.top || t.cy > t.bot do return
		saved := t.top
		t.top = t.cy
		if final == 'L' do scroll_down(t, min(n, t.bot - t.cy + 1))
		else do scroll_up_region(t, min(n, t.bot - t.cy + 1))
		t.top = saved
	case 'P', '@', 'X':
		row := t.grid[t.cy * t.cols:][:t.cols]
		n := min(n, t.cols - t.cx)
		b := blank(t)
		switch final {
		case 'P':
			copy(row[t.cx:], row[t.cx + n:])
			for i in t.cols - n ..< t.cols do row[i] = b
		case '@':
			copy(row[t.cx + n:], row[t.cx:t.cols - n])
			for i in t.cx ..< t.cx + n do row[i] = b
		case 'X':
			for i in t.cx ..< t.cx + n do row[i] = b
		}
	case 'S': scroll_up_region(t, n)
	case 'T': scroll_down(t, n)
	case 'm': sgr(t, p)
	case 'r':
		top, bot := max(p[0], 1) - 1, (p[1] if len(p) > 1 && p[1] > 0 else t.rows) - 1
		if top < bot && bot < t.rows {
			t.top, t.bot = top, bot
			t.cx, t.cy = 0, 0
		}
	case 's': t.scx, t.scy = t.cx, t.cy
	case 'u': t.cx, t.cy = t.scx, t.scy
	case 'h', 'l':
		on := final == 'h'
		if t.priv != '?' do return
		for m in p {
			switch m {
			case 1:    t.app_cursor = on
			case 25:   t.cursor_hidden = !on
			case 2004: t.bracketed = on
			case 47, 1047, 1049:
				if on == t.alt do continue
				if on {
					resize(&t.saved, len(t.grid))
					copy(t.saved[:], t.grid[:])
					clear_cells(t, 0, len(t.grid))
					if m == 1049 do t.scx, t.scy = t.cx, t.cy
				} else {
					if len(t.saved) == len(t.grid) do copy(t.grid[:], t.saved[:])
					if m == 1049 do t.cx, t.cy = t.scx, t.scy
				}
				t.alt = on
			}
		}
	case 'n':
		if p[0] == 6 && reply != nil do append(reply, ..transmute([]u8)fmt.tprintf("\x1b[%d;%dR", t.cy + 1, t.cx + 1))
	case 'c':
		if t.priv == 0 && reply != nil do append(reply, "\x1b[?1;2c")
	}
}

@(private = "file")
scroll_up_region :: proc(t: ^Term, n: int) {
	// like scroll_up, but never into the history (deleting lines isn't scrolling off)
	alt := t.alt
	t.alt = true
	scroll_up(t, n)
	t.alt = alt
}

// 16 colors (the theme's dark palette), then the xterm 256-color cube and grays.
PALETTE16 := [16]u32 {
	0x45475a, 0xf38ba8, 0xa6e3a1, 0xf9e2af, 0x89b4fa, 0xf5c2e7, 0x94e2d5, 0xbac2de,
	0x585b70, 0xf38ba8, 0xa6e3a1, 0xf9e2af, 0x89b4fa, 0xf5c2e7, 0x94e2d5, 0xa6adc8,
}

color256 :: proc(i: int) -> u32 {
	switch {
	case i < 16: return PALETTE16[i]
	case i < 232:
		k := i - 16
		lv :: proc(v: int) -> u32 {return u32(0 if v == 0 else 55 + v * 40)}
		return lv(k / 36) << 16 | lv(k / 6 % 6) << 8 | lv(k % 6)
	case:
		g := u32(8 + (i - 232) * 10)
		return g << 16 | g << 8 | g
	}
}

@(private = "file")
sgr :: proc(t: ^Term, p: []int) {
	for i := 0; i < len(p); i += 1 {
		v := p[i]
		switch v {
		case 0:        t.fg, t.bg = 0, 0
		case 1:        t.fg |= A_BOLD
		case 22:       t.fg &~= A_BOLD
		case 4:        t.fg |= A_UL
		case 24:       t.fg &~= A_UL
		case 7:        t.fg |= A_REV
		case 27:       t.fg &~= A_REV
		case 30 ..= 37: t.fg = t.fg & 0xFE000000 | C_SET | PALETTE16[v - 30]
		case 90 ..= 97: t.fg = t.fg & 0xFE000000 | C_SET | PALETTE16[v - 90 + 8]
		case 39:       t.fg &= 0xFE000000
		case 40 ..= 47: t.bg = C_SET | PALETTE16[v - 40]
		case 100 ..= 107: t.bg = C_SET | PALETTE16[v - 100 + 8]
		case 49:       t.bg = 0
		case 38, 48:
			col: u32
			if i + 2 < len(p) && p[i + 1] == 5 {
				col = C_SET | color256(clamp(p[i + 2], 0, 255))
				i += 2
			} else if i + 4 < len(p) && p[i + 1] == 2 {
				col = C_SET | u32(clamp(p[i + 2], 0, 255)) << 16 | u32(clamp(p[i + 3], 0, 255)) << 8 | u32(clamp(p[i + 4], 0, 255))
				i += 4
			} else do continue
			if v == 38 do t.fg = t.fg & 0xFE000000 | col
			else do t.bg = col
		}
	}
}

// Resizes the screen, keeping the bottom of the old one (where the prompt is).
term_resize :: proc(t: ^Term, cols, rows: int) {
	cols, rows := max(cols, 2), max(rows, 1)
	if cols == t.cols && rows == t.rows do return
	old := make([]Cell, len(t.grid), context.temp_allocator)
	copy(old, t.grid[:])
	oc, or_ := t.cols, t.rows
	shift := max(t.cy - rows + 1, 0) // lines that no longer fit above the cursor
	if cols != oc do clear(&t.history) // shortcut: history lines aren't rewrapped, so they go
	t.alt = false
	term_init(t, cols, rows)
	for y in 0 ..< min(rows, or_ - shift) {
		for x in 0 ..< min(cols, oc) do t.grid[y * cols + x] = old[(y + shift) * oc + x]
	}
	t.cy = clamp(t.cy - shift, 0, rows - 1)
	t.cx = clamp(t.cx, 0, cols - 1)
	t.view_off = 0
	if t.fd > 0 {
		ws := Winsize{u16(rows), u16(cols), 0, 0}
		c_ioctl(c.int(t.fd), TIOCSWINSZ, &ws)
	}
}

// ---------------------------------------------------------------------------
// The pseudo-terminal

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

// The shell's current folder (Linux: /proc), "" if unknown.
term_cwd :: proc(t: ^Term) -> string {
	when ODIN_OS == .Linux {
		buf: [4096]u8
		link := strings.clone_to_cstring(fmt.tprintf("/proc/%d/cwd", t.pid), context.temp_allocator)
		n := posix.readlink(link, &buf[0], len(buf))
		if n > 0 do return strings.clone(string(buf[:n]), context.temp_allocator)
	}
	return ""
}

// ---------------------------------------------------------------------------
// The panel

tp: struct {
	open, focused: bool,
	h:             f32, // logical px
	shell:         ^Term,
	job:           ^Term, // a program shown instead of the shell (the bulk-rename editor)
	synced:        string, // the folder both sides agree on
	resizing:      bool,
	grab_y, grab_h: f32,
}

TERM_FONT :: 13

term_height :: proc() -> f32 {return px(tp.h) if tp.open else 0}

@(private = "file")
term_shown :: proc() -> ^Term {return tp.job if tp.job != nil else tp.shell}

term_focused :: proc() -> bool {return tp.open && tp.focused && term_shown() != nil}

@(private = "file")
real_dir :: proc() -> string {
	if in_archive() || is_tag_view() || in_trash() do return app.home
	return app.cwd
}

@(private = "file")
start_shell :: proc() -> bool {
	sh := cfg.shell if cfg.shell != "" else os.get_env("SHELL", context.temp_allocator)
	if sh == "" do sh = "/bin/sh"
	tp.shell = term_spawn({sh}, real_dir(), 80, 12)
	if tp.shell == nil {
		toastf(tr("シェル「%s」を起動できません"), sh)
		return false
	}
	delete(tp.synced)
	tp.synced = strings.clone(real_dir())
	return true
}

term_toggle :: proc() {
	if tp.open {
		tp.open, tp.focused = false, false
		return
	}
	if tp.h == 0 do tp.h = 240
	if tp.shell == nil && !start_shell() do return
	tp.open, tp.focused = true, true
}

// Runs a shell command in the panel's shell (custom actions with `terminal on`).
term_run_shell :: proc(cmd: string) {
	if !tp.open do term_toggle()
	if tp.shell == nil do return
	tp.focused = true
	if !term_idle(tp.shell) {
		toastf(tr("端末で別のコマンドが動いています"))
		return
	}
	term_write(tp.shell, strings.concatenate({"\x05\x15", cmd, "\r"}, context.temp_allocator)) // end + kill line: a clean prompt first
}

// Runs a program in the panel instead of the shell until it exits (e.g. $EDITOR).
term_run_job :: proc(argv: []string, dir: string) -> bool {
	if tp.job != nil do return false
	if tp.h == 0 do tp.h = 300
	tp.job = term_spawn(argv, dir, 80, 12)
	if tp.job == nil do return false
	tp.open, tp.focused = true, true
	return true
}

// Wake-up fds for plat_wait.
term_fds :: proc(out: ^[dynamic]posix.FD) {
	if tp.shell != nil && !tp.shell.exited do append(out, tp.shell.fd)
	if tp.job != nil && !tp.job.exited do append(out, tp.job.fd)
}

// Reads the terminals, keeps folders in step; true if something must be redrawn.
term_poll :: proc() -> bool {
	changed := false
	if tp.job != nil && term_read(tp.job) {
		changed = true
		if tp.job.exited {
			st := tp.job.status
			term_kill(tp.job)
			tp.job = nil
			job_finished(posix.WIFEXITED(st) && posix.WEXITSTATUS(st) == 0)
			if tp.shell == nil do tp.open = false
		}
	}
	if tp.shell != nil {
		if term_read(tp.shell) do changed = true
		if tp.shell.exited { // `exit` typed: the panel closes, a new shell next time
			term_kill(tp.shell)
			tp.shell = nil
			if tp.job == nil do tp.open, tp.focused = false, false
			return true
		}
		// the shell cd'd somewhere: the view follows
		if cwd := term_cwd(tp.shell); cwd != "" && cwd != tp.synced && term_idle(tp.shell) && os.is_dir(cwd) {
			delete(tp.synced)
			tp.synced = strings.clone(cwd)
			if cwd != app.cwd do go_to(cwd)
			changed = true
		}
	}
	return changed
}

// The view moved to another folder: cd there too, if the shell is idle at its prompt.
term_follow :: proc() {
	if !tp.open || tp.shell == nil || tp.synced == app.cwd || in_archive() || is_tag_view() || in_trash() do return
	if !term_idle(tp.shell) do return
	delete(tp.synced)
	tp.synced = strings.clone(app.cwd)
	// leading space: not saved in the shell's history (HISTCONTROL=ignorespace / setopt histignorespace)
	term_write(tp.shell, strings.concatenate({"\x05\x15 cd -- ", shell_quote(app.cwd), "\r"}, context.temp_allocator))
}

// A key while the panel has focus; false lets the app handle it (F4, the palette…).
term_key :: proc(ev: Ev) -> bool {
	t := term_shown()
	if t == nil do return false
	if c, ok := key_command(ev.key, ev.mods); ok && (COMMANDS[c].act == .Term_Panel || COMMANDS[c].act == .Palette) do return false
	ctrl, shift, alt := .Ctrl in ev.mods, .Shift in ev.mods, .Alt in ev.mods
	if ctrl && shift && ev.key == K_V {
		s := plat_get_clipboard_text()
		if t.bracketed do s = strings.concatenate({"\x1b[200~", s, "\x1b[201~"}, context.temp_allocator)
		term_write(t, s)
		return true
	}
	if ctrl && shift && ev.key == K_C do return true // shortcut: no text selection in the panel yet
	seq := ""
	ss3 := t.app_cursor
	switch ev.key {
	case K_RETURN, K_KP_ENTER: seq = "\r"
	case K_BACKSPACE:          seq = "\x08" if ctrl else "\x7f"
	case K_TAB:                seq = "\t"
	case K_ISO_LEFT_TAB:       seq = "\x1b[Z"
	case K_ESCAPE:             seq = "\x1b"
	case K_UP:                 seq = "\x1bOA" if ss3 else "\x1b[A"
	case K_DOWN:               seq = "\x1bOB" if ss3 else "\x1b[B"
	case K_RIGHT:              seq = "\x1bOC" if ss3 else ("\x1b[1;5C" if ctrl else "\x1b[C")
	case K_LEFT:               seq = "\x1bOD" if ss3 else ("\x1b[1;5D" if ctrl else "\x1b[D")
	case K_HOME:               seq = "\x1b[H"
	case K_END:                seq = "\x1b[F"
	case K_PAGEUP:
		if shift {t.view_off = min(t.view_off + t.rows / 2, len(t.history) / t.cols); return true}
		seq = "\x1b[5~"
	case K_PAGEDOWN:
		if shift {t.view_off = max(t.view_off - t.rows / 2, 0); return true}
		seq = "\x1b[6~"
	case K_DELETE:             seq = "\x1b[3~"
	case K_INSERT:             seq = "\x1b[2~"
	case K_F1 ..= K_F1 + 11:
		FKEYS := [12]string{"\x1bOP", "\x1bOQ", "\x1bOR", "\x1bOS", "\x1b[15~", "\x1b[17~", "\x1b[18~", "\x1b[19~", "\x1b[20~", "\x1b[21~", "\x1b[23~", "\x1b[24~"}
		seq = FKEYS[ev.key - K_F1]
	case:
		switch {
		case ctrl && ev.key >= 'a' && ev.key <= 'z': seq = string([]u8{u8(ev.key) & 0x1f})
		case ctrl && ev.key == ' ':                  seq = "\x00"
		case ctrl && (ev.key == '[' || ev.key == ']' || ev.key == '\\'): seq = string([]u8{u8(ev.key) & 0x1f})
		case ev.text != "":                          seq = ev.text
		case alt && ev.key >= 0x20 && ev.key < 0x7f: seq = string([]u8{u8(ev.key)})
		case:                                        return ev.key < 0xfe00 // modifiers alone etc. stay unhandled
		}
	}
	seq = strings.clone(seq, context.temp_allocator)
	if alt && !strings.has_prefix(seq, "\x1b") do seq = strings.concatenate({"\x1b", seq}, context.temp_allocator)
	term_write(t, seq)
	t.view_off = 0
	return true
}

term_text :: proc(s: string) {term_write(term_shown(), s)}

// Draws the panel (header with buttons, then the screen) and handles its mouse input.
draw_term_panel :: proc(r: Rect) {
	if !tp.open || r.h <= 0 do return
	t := term_shown()
	fill({r.x, r.y, r.w, 1}, LINE)
	fill({r.x, r.y + 1, r.w, r.h - 1}, hex(0x000000, 40) if !cfg.light else tint(10))
	// resize by dragging the top edge
	edge := Rect{r.x, r.y - px(3), r.w, px(7)}
	if hovering(edge) && app.pressed && app.button == 1 do tp.resizing, tp.grab_y, tp.grab_h = true, app.my, tp.h
	if tp.resizing {
		if !app.held do tp.resizing = false
		else do tp.h = clamp(tp.grab_h + (tp.grab_y - app.my) / app.S, 80, f32(cv.h) / app.S - 200)
	}
	hh := px(30)
	head := Rect{r.x, r.y + 1, r.w, hh}
	title := "端末" if tp.job == nil else "エディター（保存して閉じると名前が変わります）"
	text(head.x + px(12), baseline(head, fs(12)), title, fs(12), DIM, true)
	bs := px(26)
	close_r := Rect{head.x + head.w - bs - px(6), head.y + (hh - bs) / 2, bs, bs}
	if icon_button(close_r, I_CLOSE) do push(.Term_Panel)
	label := tr("ame-Terminal で開く") if cfg.terminal == "" || strings.contains(cfg.terminal, "ame-terminal") else fmt.tprintf(tr("%s で開く"), filepath.base(cfg.terminal))
	lw := f32(text_width(label, fs(12))) + px(20)
	ext := Rect{close_r.x - lw - px(6), close_r.y, lw, bs}
	if hovering(ext) do rrect(ext, px(6), HOVER)
	text(ext.x + px(10), baseline(ext, fs(12)), label, fs(12), FG)
	if clicked(ext) do push(.Terminal)
	if t == nil do return
	scr := Rect{r.x + px(8), r.y + hh + px(2), r.w - px(16), r.h - hh - px(6)}
	if hovering(scr) && app.pressed do tp.focused = true
	if hovering(scr) && app.wheel != 0 && !t.alt {
		t.view_off = clamp(t.view_off + int(app.wheel * 3), 0, len(t.history) / max(t.cols, 1))
		app.wheel = 0
	}
	size := fs(TERM_FONT)
	cw := f32(max(get_glyph_mono('M', size).adv, 1))
	asc, desc := font_metrics(size)
	ch := f32(asc + desc) * 1.15
	term_resize(t, int(scr.w / cw), int(scr.h / ch))
	set_clip(scr)
	defer reset_clip()
	hist_rows := len(t.history) / max(t.cols, 1)
	for y in 0 ..< t.rows {
		src := y - t.view_off // negative: from the history
		row: []Cell
		if src >= 0 do row = t.grid[src * t.cols:][:t.cols]
		else if hist_rows + src >= 0 do row = t.history[(hist_rows + src) * t.cols:][:t.cols]
		else do continue
		yy := scr.y + f32(y) * ch
		bl := yy + (ch - f32(asc + desc)) / 2 + f32(asc)
		for cell, x in row {
			fg, bg := cell.fg, cell.bg
			if fg & A_REV != 0 {
				f := fg & 0xFFFFFF | (fg & C_SET)
				fg = fg & 0xFE000000 | (bg if bg & C_SET != 0 else C_SET | cfg.bg)
				bg = f if f & C_SET != 0 else C_SET | cfg.fg
			}
			xx := scr.x + f32(x) * cw
			if bg & C_SET != 0 do fill({xx, yy, cw * (2 if rune_wide(cell.r) else 1), ch}, hex(bg & 0xFFFFFF))
			if cell.r <= ' ' do continue
			col := hex(fg & 0xFFFFFF) if fg & C_SET != 0 else FG
			g := get_glyph_mono(cell.r, size)
			draw_glyph(g, i32(xx), i32(bl), col)
			if fg & A_BOLD != 0 do draw_glyph(g, i32(xx) + 1, i32(bl), col) // fake bold: one pixel over
			if fg & A_UL != 0 do fill({xx, bl + px(2), cw, px(1)}, col)
		}
	}
	if t.view_off == 0 && !t.cursor_hidden && !t.exited {
		cr := Rect{scr.x + f32(t.cx) * cw, scr.y + f32(t.cy) * ch, cw, ch}
		if term_focused() do fill(cr, with_alpha(FG, 160))
		else do rrect(cr, 0, with_alpha(FG, 160), px(1))
		if term_focused() do app.ime_rect = {i32(cr.x / app.S), i32(cr.y / app.S), i32(cw / app.S), i32(ch / app.S)}
	}
	if t.view_off > 0 {
		label := fmt.tprintf(tr("%d 行前"), t.view_off)
		text(scr.x + scr.w - f32(text_width(label, fs(11))) - px(4), scr.y + px(14), label, fs(11), DIM)
	}
}

// Blits one glyph with its baseline at (x, y).
draw_glyph :: proc(g: Glyph, x, y: i32, c: Color) {
	gx, gy := x + g.left, y - g.top
	for j in 0 ..< g.h {
		py := gy + j
		if py < cv.clip[1] || py >= cv.clip[3] do continue
		for i in 0 ..< g.w {
			px := gx + i
			if px < cv.clip[0] || px >= cv.clip[2] do continue
			if m := g.px[j * g.w + i]; m != 0 do blend(&cv.px[py * cv.stride + px], c, u32(m))
		}
	}
}

term_shutdown :: proc() {
	term_kill(tp.job)
	term_kill(tp.shell)
	tp.job, tp.shell = nil, nil
}
