package main

import "core:c"
import "core:strings"
import "core:sys/posix"

foreign import libc_cwd "system:c"
@(default_calling_convention = "c")
foreign libc_cwd {
	@(link_name = "sysctl") cwd_sysctl :: proc(name: [^]c.int, namelen: c.uint, oldp: rawptr, oldlenp: ^c.size_t, newp: rawptr, newlen: c.size_t) -> c.int ---
}

// kern.proc.cwd.<pid> gives a struct kinfo_file (KINFO_FILE_SIZE 1392 bytes) ending in kf_path[PATH_MAX].
proc_cwd :: proc(pid: posix.pid_t) -> string {
	mib := [4]c.int{1, 14, 42, c.int(pid)} // CTL_KERN, KERN_PROC, KERN_PROC_CWD
	buf: [1392]u8
	n := c.size_t(len(buf))
	if cwd_sysctl(&mib[0], 4, &buf[0], &n, nil, 0) != 0 || n < 1392 do return ""
	return strings.clone_from_cstring(cstring(&buf[1392 - 1024]), context.temp_allocator)
}
