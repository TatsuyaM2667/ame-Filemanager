package main

import "core:mem"
import "core:strconv"
import "core:strings"

scan_system :: proc(out: ^[dynamic]Package, a: mem.Allocator) {
	// FreeBSD pkg: %a = automatic, %sb = flat size in bytes
	for f in tool_lines({"pkg", "query", "%n\t%v\t%sb\t%a\t%c"}) do if len(f) == 5 {
		n, _ := strconv.parse_i64(f[2])
		append(out, Package{strings.clone(f[0], a), strings.clone(f[1], a), strings.clone(f[4], a), n, .Pkg, f[3] == "0", false, false, "", ""})
	}
}
