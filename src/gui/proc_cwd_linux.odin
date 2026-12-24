package main

import "core:fmt"
import "core:strings"
import "core:sys/posix"

proc_cwd :: proc(pid: posix.pid_t) -> string {
	buf: [4096]u8
	link := strings.clone_to_cstring(fmt.tprintf("/proc/%d/cwd", pid), context.temp_allocator)
	n := posix.readlink(link, &buf[0], len(buf))
	return strings.clone(string(buf[:n]), context.temp_allocator) if n > 0 else ""
}
