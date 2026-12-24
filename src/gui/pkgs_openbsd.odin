package main

import "core:mem"
import "core:strings"

// pkg_info: "name-version  comment"; -m lists what was installed on purpose. Sizes would take
// one pkg_info -s per package, so they are left unknown.
scan_system :: proc(out: ^[dynamic]Package, a: mem.Allocator) {
	manual := make(map[string]bool, 256, context.temp_allocator)
	for f in tool_lines({"pkg_info", "-mq"}) do manual[f[0]] = true
	for f in tool_lines({"pkg_info"}) {
		fields := strings.fields(f[0], context.temp_allocator)
		if len(fields) < 1 do continue
		n, v := split_name_version(fields[0])
		append(out, Package{strings.clone(n, a), strings.clone(v, a), strings.clone(strings.join(fields[1:], " ", context.temp_allocator), a), -1, .Pkg_Add, fields[0] in manual, false, false, "", ""})
	}
}

// "gimp-2.10.38p1" → "gimp", "2.10.38p1" (the version starts after the last '-' before a digit)
split_name_version :: proc(nv: string) -> (name, version: string) {
	for i := len(nv) - 1; i > 0; i -= 1 {
		if nv[i - 1] == '-' && i < len(nv) && nv[i] >= '0' && nv[i] <= '9' do return nv[:i - 1], nv[i:]
	}
	return nv, ""
}
