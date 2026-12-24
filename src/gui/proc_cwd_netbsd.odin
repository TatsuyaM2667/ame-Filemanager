package main

import "core:c"
import "core:strings"
import "core:sys/posix"

foreign import libc_cwd "system:c"
@(default_calling_convention = "c")
foreign libc_cwd {
	@(link_name = "sysctl") cwd_sysctl :: proc(name: [^]c.int, namelen: c.uint, oldp: rawptr, oldlenp: ^c.size_t, newp: rawptr, newlen: c.size_t) -> c.int ---
}

proc_cwd :: proc(pid: posix.pid_t) -> string {
	mib := [4]c.int{1, 48, c.int(pid), 6} // CTL_KERN, KERN_PROC_ARGS, pid, KERN_PROC_CWD: the path itself
	buf: [1024]u8
	n := c.size_t(len(buf))
	if cwd_sysctl(&mib[0], 4, &buf[0], &n, nil, 0) != 0 do return ""
	return strings.clone_from_cstring(cstring(&buf[0]), context.temp_allocator)
}
