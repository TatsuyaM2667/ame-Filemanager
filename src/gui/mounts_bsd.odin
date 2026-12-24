#+build freebsd, openbsd, netbsd, darwin
package main

import "core:mem"
import "core:os"
import "core:strings"

// No /proc here: mount(8) prints the table. Two shapes:
//   FreeBSD / OpenBSD / macOS:  /dev/ada0p2 on / (ufs, local, soft-updates)
//   NetBSD:                     /dev/wd0a on / type ffs (local)
read_mounts :: proc(out: ^[dynamic]Mount, a: mem.Allocator) {
	_, stdout, _, err := os.process_exec({command = {"mount"}}, context.temp_allocator)
	if err != nil do return
	text := string(stdout)
	for line in strings.split_lines_iterator(&text) {
		on := strings.index(line, " on ")
		if on < 0 do continue
		dev, rest := line[:on], line[on + 4:]
		dir, type: string
		if t := strings.last_index(rest, " type "); t >= 0 {
			dir = rest[:t]
			type = strings.fields(rest[t + 6:], context.temp_allocator)[0] if len(rest) > t + 6 else ""
		} else if p := strings.last_index(rest, " ("); p >= 0 {
			dir = rest[:p]
			type = strings.trim_right(strings.split(rest[p + 2:], ",", context.temp_allocator)[0], ")")
		} else do continue
		append(out, Mount{strings.clone(dev, a), strings.clone(dir, a), strings.clone(type, a)})
	}
}
