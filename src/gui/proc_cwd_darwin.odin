package main

import "core:c"
import "core:strings"
import "core:sys/posix"

foreign import libproc "system:System.framework"
@(default_calling_convention = "c")
foreign libproc {
	proc_pidinfo :: proc(pid: c.int, flavor: c.int, arg: u64, buffer: rawptr, size: c.int) -> c.int ---
}

// PROC_PIDVNODEPATHINFO: struct proc_vnodepathinfo, whose first member (the current
// directory) is a 152-byte vnode_info followed by its path[MAXPATHLEN].
proc_cwd :: proc(pid: posix.pid_t) -> string {
	buf: [2 * (152 + 1024)]u8
	if proc_pidinfo(c.int(pid), 9, 0, &buf[0], c.int(len(buf))) < 152 + 1 do return ""
	return strings.clone_from_cstring(cstring(&buf[152]), context.temp_allocator)
}
