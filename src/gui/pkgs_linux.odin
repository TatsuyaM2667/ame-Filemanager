package main

import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"

scan_system :: proc(out: ^[dynamic]Package, a: mem.Allocator) {
	scan_apk(out, a)
	scan_pacman(out, a)
	scan_dpkg(out, a)
	scan_tools(out, a)
}

// /lib/apk/db/installed: blank-line separated records of "K:value" lines; explicit = in /etc/apk/world.
@(private = "file")
scan_apk :: proc(out: ^[dynamic]Package, a: mem.Allocator) {
	db := read_text("/lib/apk/db/installed")
	if db == "" do return
	world := make(map[string]bool, 256, context.temp_allocator)
	w := read_text("/etc/apk/world")
	for line in strings.split_lines_iterator(&w) {
		name := line
		if i := strings.index_any(line, "<>=~@"); i >= 0 do name = line[:i]
		if name != "" do world[strings.trim_space(name)] = true
	}
	p: Package
	p.manager, p.size = .Apk, -1
	flush :: proc(out: ^[dynamic]Package, p: ^Package, world: map[string]bool) {
		if p.name != "" {
			p.explicit = p.name in world
			append(out, p^)
		}
		p^ = Package{manager = .Apk, size = -1}
	}
	text := db
	for line in strings.split_lines_iterator(&text) {
		if line == "" {flush(out, &p, world); continue}
		if len(line) < 2 || line[1] != ':' do continue
		v := line[2:]
		switch line[0] {
		case 'P': p.name = strings.clone(v, a)
		case 'V': p.version = strings.clone(v, a)
		case 'T': p.desc = strings.clone(v, a)
		case 'I': p.size, _ = strconv.parse_i64(v)
		}
	}
	flush(out, &p, world)
}

// /var/lib/pacman/local/<pkg>/desc: "%KEY%" then value lines; %REASON% 1 = dependency.
@(private = "file")
scan_pacman :: proc(out: ^[dynamic]Package, a: mem.Allocator) {
	infos, err := os.read_all_directory_by_path("/var/lib/pacman/local", context.temp_allocator)
	if err != nil do return
	for fi in infos {
		if fi.type != .Directory do continue
		desc := read_text(strings.concatenate({fi.fullpath, "/desc"}, context.temp_allocator))
		if desc == "" do continue
		p := Package{manager = .Pacman, size = -1, explicit = true}
		key := ""
		text := desc
		for line in strings.split_lines_iterator(&text) {
			if strings.has_prefix(line, "%") && strings.has_suffix(line, "%") {key = line; continue}
			if line == "" {key = ""; continue}
			switch key {
			case "%NAME%":    p.name = strings.clone(line, a)
			case "%VERSION%": p.version = strings.clone(line, a)
			case "%DESC%":    p.desc = strings.clone(line, a)
			case "%SIZE%":    p.size, _ = strconv.parse_i64(line)
			case "%REASON%":  p.explicit = line != "1"
			}
			key = ""
		}
		if p.name != "" do append(out, p)
	}
}

// /var/lib/dpkg/status (Installed-Size in KiB); automatic = Auto-Installed in apt's extended_states.
@(private = "file")
scan_dpkg :: proc(out: ^[dynamic]Package, a: mem.Allocator) {
	status := read_text("/var/lib/dpkg/status")
	if status == "" do return
	auto := make(map[string]bool, 1024, context.temp_allocator)
	ext := read_text("/var/lib/apt/extended_states")
	name := ""
	for line in strings.split_lines_iterator(&ext) {
		if strings.has_prefix(line, "Package: ") do name = line[9:]
		else if line == "Auto-Installed: 1" && name != "" do auto[name] = true
	}
	p := Package{manager = .Dpkg, size = -1}
	installed := false
	essential := false
	text := status
	for line in strings.split_lines_iterator(&text) {
		switch {
		case line == "":
			if p.name != "" && installed {
				p.explicit = p.name not_in auto
				p.protected = essential
				append(out, p)
			}
			p, installed, essential = Package{manager = .Dpkg, size = -1}, false, false
		case line == "Essential: yes" || line == "Priority: required": essential = true
		case strings.has_prefix(line, "Package: "):        p.name = strings.clone(line[9:], a)
		case strings.has_prefix(line, "Version: "):        p.version = strings.clone(line[9:], a)
		case strings.has_prefix(line, "Description: "):    p.desc = strings.clone(line[13:], a)
		case strings.has_prefix(line, "Status: "):         installed = strings.has_suffix(line, " installed")
		case strings.has_prefix(line, "Installed-Size: "):
			kb, _ := strconv.parse_i64(line[16:])
			p.size = kb * 1024
		}
	}
	if p.name != "" && installed do append(out, p)
}

// Lines of tab-separated fields from a query tool.

@(private = "file")
scan_tools :: proc(out: ^[dynamic]Package, a: mem.Allocator) {
	// rpm: no "installed on purpose" flag that is cheap to get, so everything counts
	for f in tool_lines({"rpm", "-qa", "--qf", "%{NAME}\t%{VERSION}-%{RELEASE}\t%{SIZE}\t%{SUMMARY}\n"}) do if len(f) == 4 {
		n, _ := strconv.parse_i64(f[2])
		append(out, Package{strings.clone(f[0], a), strings.clone(f[1], a), strings.clone(f[3], a), n, .Rpm, true, false, false, "", ""})
	}
	// xbps: manually installed ones are listed by -m (sizes aren't in its plain output)
	if have_tool("xbps-query") {
		manual := make(map[string]bool, 256, context.temp_allocator)
		for f in tool_lines({"xbps-query", "-m"}) {
			n := f[0]
			if i := strings.last_index_byte(n, '-'); i > 0 do n = n[:i] // name-version_revision
			manual[n] = true
		}
		for f in tool_lines({"xbps-query", "-l"}) { // "ii name-version description"
			fields := strings.fields(f[0], context.temp_allocator)
			if len(fields) < 2 do continue
			nv := fields[1]
			n, v := nv, ""
			if i := strings.last_index_byte(nv, '-'); i > 0 do n, v = nv[:i], nv[i + 1:]
			desc := strings.join(fields[2:], " ", context.temp_allocator)
			append(out, Package{strings.clone(n, a), strings.clone(v, a), strings.clone(desc, a), -1, .Xbps, n in manual, false, false, "", ""})
		}
	}
	// Flatpak apps (sizes come human-readable: "1.2 GB")
	for f in tool_lines({"flatpak", "list", "--app", "--columns=application,version,size,installation,name"}) do if len(f) >= 5 {
		append(out, Package{strings.clone(f[0], a), strings.clone(f[1], a), strings.clone(f[4], a), parse_human_size(f[2]), .Flatpak, true, f[3] == "system", false, "", ""})
	}
}
