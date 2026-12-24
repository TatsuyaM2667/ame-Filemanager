package main

import "core:mem"
import "core:strings"

// Homebrew: `brew list --versions` (formulae and casks), `brew leaves` = installed on purpose.
// Reading its JSON would cost a Ruby start per query, so sizes are left unknown.
scan_system :: proc(out: ^[dynamic]Package, a: mem.Allocator) {
	leaves := make(map[string]bool, 256, context.temp_allocator)
	for f in tool_lines({"brew", "leaves", "--installed-on-request"}) do leaves[f[0]] = true
	for kind in ([]string{"--formula", "--cask"}) {
		for f in tool_lines({"brew", "list", "--versions", kind}) {
			fields := strings.fields(f[0], context.temp_allocator)
			if len(fields) < 1 do continue
			v := fields[len(fields) - 1] if len(fields) > 1 else ""
			explicit := kind == "--cask" || fields[0] in leaves
			append(out, Package{strings.clone(fields[0], a), strings.clone(v, a), "", -1, .Brew, explicit, false, false, "", ""})
		}
	}
}
