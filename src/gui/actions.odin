package main

// Custom actions in the right-click menu (like Thunar's), from config.ame:
//   action "画像を半分に縮小" { command "magick mogrify -resize 50% %f"  match "*.png *.jpg" }
// %f / %F = the selected paths, %n / %N = their names, %d = the current folder, %% = %.
// Each value is shell-quoted, so names with spaces or quotes stay one argument.

import "core:path/filepath"
import "core:strings"

shell_quote :: proc(s: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, '\'')
	for i in 0 ..< len(s) {
		if s[i] == '\'' do strings.write_string(&b, `'\''`)
		else do strings.write_byte(&b, s[i])
	}
	strings.write_byte(&b, '\'')
	return strings.to_string(b)
}

expand_command :: proc(cmd: string, paths: []string, dir: string) -> string {
	join :: proc(list: []string, names: bool) -> string {
		q := make([dynamic]string, context.temp_allocator)
		for p in list do append(&q, shell_quote(filepath.base(p) if names else p))
		return strings.join(q[:], " ", context.temp_allocator)
	}
	b := strings.builder_make(context.temp_allocator)
	for i := 0; i < len(cmd); i += 1 {
		if cmd[i] != '%' || i + 1 >= len(cmd) {
			strings.write_byte(&b, cmd[i])
			continue
		}
		i += 1
		switch cmd[i] {
		case 'f', 'F': strings.write_string(&b, join(paths, false))
		case 'n', 'N': strings.write_string(&b, join(paths, true))
		case 'd':      strings.write_string(&b, shell_quote(dir))
		case '%':      strings.write_byte(&b, '%')
		case:          strings.write_byte(&b, '%'); strings.write_byte(&b, cmd[i])
		}
	}
	return strings.to_string(b)
}

// Whether the action is offered for these entries (all of them must fit).
action_applies :: proc(a: Action, names: []string, dirs: []bool) -> bool {
	if len(names) == 0 do return false
	for n, i in names {
		if dirs[i] && !a.folders do return false
		if !dirs[i] && !a.files do return false
		if !dirs[i] && a.match != "" && !pattern_matches(a.match, filepath.base(n)) do return false
	}
	return true
}

@(private = "file")
selected_for_actions :: proc() -> (names: [dynamic]string, dirs: [dynamic]bool) {
	names = make([dynamic]string, context.temp_allocator)
	dirs = make([dynamic]bool, context.temp_allocator)
	for vi in selection() {
		append(&names, app.entries[vi].name)
		append(&dirs, app.entries[vi].is_dir)
	}
	return
}

// Adds the custom actions that fit to the menu being built (background: the folder's menu).
add_actions :: proc(background: bool) {
	if in_archive() || in_trash() || is_tag_view() do return
	names, dirs := selected_for_actions()
	for a, i in cfg.actions {
		ok := a.background if background else action_applies(a, names[:], dirs[:])
		if ok do append(&app.menu_items, Menu_Item{label = a.name, act = .Custom_Action, arg = i, has_arg = true, ok = true})
	}
}

run_action :: proc(i: int) {
	if i < 0 || i >= len(cfg.actions) || in_archive() do return
	a := cfg.actions[i]
	names, dirs := selected_for_actions()
	paths := make([dynamic]string, context.temp_allocator)
	if action_applies(a, names[:], dirs[:]) {
		for n in names do append(&paths, full_path(n))
	} else if a.background && !is_tag_view() {
		append(&paths, app.cwd)
	} else {
		toastf(tr("「%s」は選んだアイテムには使えません"), a.name)
		return
	}
	cmd := expand_command(a.command, paths[:], app.cwd)
	if a.terminal {
		term_run_shell(cmd) // its output stays visible in the panel
		return
	}
	if spawn({"sh", "-c", cmd}, app.cwd) == 0 do toastf(tr("「%s」を実行できません"), a.name)
}
