package main

import "core:mem"
import "core:strings"

// pkgsrc's pkg_info: "name-version  comment"; -u lists the ones not installed as dependencies.
scan_system :: proc(out: ^[dynamic]Package, a: mem.Allocator) {
	manual := make(map[string]bool, 256, context.temp_allocator)
	for f in tool_lines({"pkg_info", "-u"}) {
		fields := strings.fields(f[0], context.temp_allocator)
		if len(fields) > 0 do manual[fields[0]] = true
	}
	for f in tool_lines({"pkg_info"}) {
		fields := strings.fields(f[0], context.temp_allocator)
		if len(fields) < 1 do continue
		n, v := split_name_version(fields[0])
		append(out, Package{strings.clone(n, a), strings.clone(v, a), strings.clone(strings.join(fields[1:], " ", context.temp_allocator), a), -1, .Pkgsrc, fields[0] in manual, false, false, "", ""})
	}
}

split_name_version :: proc(nv: string) -> (name, version: string) {
	for i := len(nv) - 1; i > 0; i -= 1 {
		if nv[i - 1] == '-' && nv[i] >= '0' && nv[i] <= '9' do return nv[:i - 1], nv[i:]
	}
	return nv, ""
}
