package main

// The terminal panel's program on a Windows pseudo console (ConPTY). Its output pipe can't
// be waited on, so a small thread reads it into a buffer and sets an event for plat_wait.

import "core:strings"
import "core:sync"
import "core:thread"
import win "core:sys/windows"

foreign import kernel32_pty "system:Kernel32.lib"

@(default_calling_convention = "system", private = "file")
foreign kernel32_pty {
	CreatePseudoConsole :: proc(size: u32, input, output: win.HANDLE, flags: u32, pc: ^rawptr) -> i32 ---
	ResizePseudoConsole :: proc(pc: rawptr, size: u32) -> i32 ---
	ClosePseudoConsole :: proc(pc: rawptr) ---
	InitializeProcThreadAttributeList :: proc(list: rawptr, count: u32, flags: u32, size: ^uint) -> win.BOOL ---
	UpdateProcThreadAttribute :: proc(list: rawptr, flags: u32, attr: uintptr, value: rawptr, size: uint, prev: rawptr, ret: ^uint) -> win.BOOL ---
	DeleteProcThreadAttributeList :: proc(list: rawptr) ---
}

@(private = "file")
STARTUPINFOEXW :: struct {
	si:   win.STARTUPINFOW,
	list: rawptr,
}

Pty :: struct {
	pc:           rawptr, // HPCON
	in_w, out_r:  win.HANDLE,
	process, ev:  win.HANDLE,
	pid:          u32,
	code:         u32,
	reader:       ^thread.Thread,
	mu:           sync.Mutex,
	pending:      [dynamic]u8, // read by the thread, not yet fed to the screen
}

// Esc clears the input line in cmd.exe and PowerShell alike.
LINE_CLEAR :: "\x1b"

@(private = "file") shell_is_cmd: bool

default_shell :: proc() -> string {return "powershell.exe"}

cd_command :: proc(dir: string) -> string {
	if shell_is_cmd do return strings.concatenate({LINE_CLEAR, "cd /d \"", dir, "\"\r"}, context.temp_allocator)
	q, _ := strings.replace_all(dir, "'", "''", context.temp_allocator)
	return strings.concatenate({LINE_CLEAR, "Set-Location -LiteralPath '", q, "'\r"}, context.temp_allocator)
}

@(private = "file")
coord :: proc(cols, rows: int) -> u32 {return u32(u16(cols)) | u32(u16(rows)) << 16}

// argv → one command line, quoted the way the C runtime splits it again.
@(private = "file")
command_line :: proc(argv: []string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for a, i in argv {
		if i > 0 do strings.write_byte(&b, ' ')
		if a != "" && !strings.contains_any(a, " \t\"") {
			strings.write_string(&b, a)
			continue
		}
		strings.write_byte(&b, '"')
		slashes := 0
		for ch in transmute([]u8)a {
			switch ch {
			case '\\': slashes += 1
			case '"':
				for _ in 0 ..< slashes + 1 do strings.write_byte(&b, '\\')
				slashes = 0
			case: slashes = 0
			}
			strings.write_byte(&b, ch)
		}
		for _ in 0 ..< slashes do strings.write_byte(&b, '\\')
		strings.write_byte(&b, '"')
	}
	return strings.to_string(b)
}

term_spawn :: proc(argv: []string, dir: string, cols, rows: int) -> ^Term {
	in_r, in_w, out_r, out_w: win.HANDLE
	if !win.CreatePipe(&in_r, &in_w, nil, 0) do return nil
	if !win.CreatePipe(&out_r, &out_w, nil, 0) {
		win.CloseHandle(in_r); win.CloseHandle(in_w)
		return nil
	}
	pc: rawptr
	hr := CreatePseudoConsole(coord(cols, rows), in_r, out_w, 0, &pc)
	win.CloseHandle(in_r) // the console has its own copies now
	win.CloseHandle(out_w)
	if hr < 0 {
		win.CloseHandle(in_w); win.CloseHandle(out_r)
		return nil
	}
	size: uint
	InitializeProcThreadAttributeList(nil, 1, 0, &size)
	list := make([]u8, size, context.temp_allocator)
	six := STARTUPINFOEXW{list = raw_data(list)}
	six.si.cb = size_of(six)
	pi: win.PROCESS_INFORMATION
	ok := InitializeProcThreadAttributeList(six.list, 1, 0, &size) &&
		UpdateProcThreadAttribute(six.list, 0, 0x20016, pc, size_of(rawptr), nil, nil) && // PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE
		win.CreateProcessW(nil, win.utf8_to_wstring(command_line(argv), context.temp_allocator), nil, nil, false,
			win.EXTENDED_STARTUPINFO_PRESENT, nil, win.utf8_to_wstring(dir, context.temp_allocator), &six.si, &pi)
	if six.list != nil do DeleteProcThreadAttributeList(six.list)
	if !ok {
		ClosePseudoConsole(pc)
		win.CloseHandle(in_w); win.CloseHandle(out_r)
		return nil
	}
	win.CloseHandle(pi.hThread)
	base := strings.to_lower(argv[0], context.temp_allocator)
	if strings.has_suffix(base, "cmd") || strings.has_suffix(base, "cmd.exe") do shell_is_cmd = true
	t := new(Term)
	term_init(t, cols, rows)
	t.pc, t.in_w, t.out_r, t.process, t.pid = pc, in_w, out_r, pi.hProcess, pi.dwProcessId
	t.ev = win.CreateEventW(nil, false, false, nil)
	t.reader = thread.create_and_start_with_poly_data(&t.pty, reader)
	return t
}

@(private = "file")
reader :: proc(p: ^Pty) {
	buf: [16384]u8
	for {
		n: u32
		if !win.ReadFile(p.out_r, &buf[0], len(buf), &n, nil) || n == 0 do break
		sync.mutex_lock(&p.mu)
		append(&p.pending, ..buf[:n])
		sync.mutex_unlock(&p.mu)
		win.SetEvent(p.ev)
	}
	win.SetEvent(p.ev)
}

pty_resize :: proc(t: ^Term, cols, rows: int) {
	if t.pc != nil do ResizePseudoConsole(t.pc, coord(cols, rows))
}

pty_wfds :: proc(t: ^Term, out: ^[dynamic]Wfd) {
	append(out, Wfd(uintptr(t.ev)), Wfd(uintptr(t.process)))
}

pty_exit_ok :: proc(t: ^Term) -> bool {return t.code == 0}

term_write :: proc(t: ^Term, s: string) {
	if t == nil || t.exited do return
	data := transmute([]u8)s
	for len(data) > 0 {
		n: u32
		if !win.WriteFile(t.in_w, raw_data(data), u32(len(data)), &n, nil) || n == 0 do break
		data = data[n:]
	}
}

@(private = "file")
take :: proc(t: ^Term, reply: ^[dynamic]u8) -> bool {
	sync.mutex_lock(&t.mu)
	defer sync.mutex_unlock(&t.mu)
	if len(t.pending) == 0 do return false
	term_feed(t, t.pending[:], reply)
	clear(&t.pending)
	return true
}

// The console and the reader go; the program is gone or being ended.
@(private = "file")
close_console :: proc(t: ^Term) {
	if t.pc == nil do return
	ClosePseudoConsole(t.pc) // its output pipe closes, so the reader ends
	t.pc = nil
	win.CloseHandle(t.in_w)
	thread.join(t.reader)
	thread.destroy(t.reader)
	win.CloseHandle(t.out_r)
}

term_read :: proc(t: ^Term) -> bool {
	if t == nil || t.exited do return false
	reply := make([dynamic]u8, context.temp_allocator)
	changed := take(t, &reply)
	if win.WaitForSingleObject(t.process, 0) == win.WAIT_OBJECT_0 {
		close_console(t)
		if take(t, &reply) do changed = true // its last words
		win.GetExitCodeProcess(t.process, &t.code)
		t.exited = true
		changed = true
	}
	if len(reply) > 0 && !t.exited do term_write(t, string(reply[:]))
	if changed do t.view_off = 0
	return changed
}

term_kill :: proc(t: ^Term) {
	if t == nil do return
	if !t.exited do win.TerminateProcess(t.process, 1)
	close_console(t)
	win.CloseHandle(t.process)
	win.CloseHandle(t.ev)
	delete(t.pending)
	term_free(t)
	free(t)
}

// Idle at its prompt: the shell has no program of its own running.
term_idle :: proc(t: ^Term) -> bool {
	if t == nil || t.exited do return false
	snap := win.CreateToolhelp32Snapshot(win.TH32CS_SNAPPROCESS, 0)
	if snap == win.INVALID_HANDLE_VALUE do return true
	defer win.CloseHandle(snap)
	e := win.PROCESSENTRY32W{dwSize = size_of(win.PROCESSENTRY32W)}
	for ok := win.Process32FirstW(snap, &e); ok; ok = win.Process32NextW(snap, &e) {
		if e.th32ParentProcessID == t.pid do return false
	}
	return true
}

// shortcut: another process's current folder needs reading its PEB; the view doesn't follow
// the shell's cd on Windows (the shell still follows the view).
term_cwd :: proc(t: ^Term) -> string {return ""}


// $EDITOR on a file in the panel (bulk rename); Notepad when none is set.
editor_argv :: proc(editor, file: string) -> []string {
	ed := editor if editor != "" else "notepad.exe"
	return slice_of({"cmd.exe", "/c", strings.concatenate({ed, " \"", file, "\""}, context.temp_allocator)})
}
