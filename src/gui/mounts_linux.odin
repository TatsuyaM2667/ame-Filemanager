package main

import "core:mem"
import "core:os"
import "core:strings"

read_mounts :: proc(out: ^[dynamic]Mount, a: mem.Allocator) {
	data, err := os.read_entire_file_from_path("/proc/self/mounts", context.temp_allocator)
	if err != nil do return
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		f := strings.fields(line, context.temp_allocator)
		if len(f) < 3 do continue
		dir, _ := strings.replace_all(f[1], "\\040", " ", a) // spaces are escaped
		append(out, Mount{strings.clone(f[0], a), dir, strings.clone(f[2], a)})
	}
}
