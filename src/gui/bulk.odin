package main

// Bulk rename in your text editor (yazi style): the names go into a file, one per line,
// $VISUAL / $EDITOR opens it in the terminal panel, and when it closes each changed
// line renames that item. The * / ## dialog (F2 on several items) stays as it was.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"

@(private = "file")
bulk: struct {
	dir, file: string,
	olds:      [dynamic]string,
}

bulk_rename :: proc() {
	if in_archive() || is_tag_view() || in_trash() {
		toastf(tr("ここでは使えません"))
		return
	}
	if tp.job != nil {
		toastf(tr("エディターが開いたままです"))
		return
	}
	names := make([dynamic]string, context.temp_allocator)
	for vi in selection() do append(&names, app.entries[vi].name)
	if len(names) == 0 do for vi in app.view do append(&names, app.entries[vi].name)
	if len(names) == 0 do return
	for n in names {
		if strings.contains_any(n, "\n/") {
			toastf(tr("「%s」は一行に書けないため、この方法では変更できません"), filepath.base(n))
			return
		}
	}
	rt := os.get_env("XDG_RUNTIME_DIR", context.temp_allocator)
	file := fmt.tprintf("%s/ame-rename-%d.txt", rt if rt != "" else "/tmp", posix.getpid())
	if os.write_entire_file_from_string(file, strings.concatenate({strings.join(names[:], "\n", context.temp_allocator), "\n"}, context.temp_allocator)) != nil {
		toastf(tr("一時ファイルを作れません"))
		return
	}
	editor := os.get_env("VISUAL", context.temp_allocator)
	if editor == "" do editor = os.get_env("EDITOR", context.temp_allocator)
	if editor == "" do editor = "vi"
	if !term_run_job({"sh", "-c", strings.concatenate({editor, " ", shell_quote(file)}, context.temp_allocator)}, app.cwd) {
		os.remove(file)
		toastf(tr("エディターを起動できません: %s"), editor)
		return
	}
	bulk_clear()
	bulk.dir, bulk.file = strings.clone(app.cwd), strings.clone(file)
	for n in names do append(&bulk.olds, strings.clone(n))
}

@(private = "file")
bulk_clear :: proc() {
	if bulk.file != "" do os.remove(bulk.file)
	for s in bulk.olds do delete(s)
	delete(bulk.olds)
	delete(bulk.dir)
	delete(bulk.file)
	bulk = {}
}

// Old → new names from the edited lines, or the reason nothing will be renamed.
// exists: whether a name is taken in the folder (by something not being renamed).
bulk_plan :: proc(olds: []string, text: string, exists: proc(name: string) -> bool) -> (pairs: [dynamic][2]string, problem: string) {
	pairs = make([dynamic][2]string, context.temp_allocator)
	lines := strings.split_lines(strings.trim_right(text, "\n"), context.temp_allocator)
	if len(lines) != len(olds) do return pairs, fmt.tprintf(tr("行の数が変わっています（%d → %d）"), len(olds), len(lines))
	renamed := make(map[string]bool, context.temp_allocator)
	for o in olds do renamed[o] = true
	seen := make(map[string]bool, context.temp_allocator)
	for l, i in lines {
		n := strings.trim_right(l, "\r")
		switch {
		case strings.trim_space(n) == "":     return pairs, fmt.tprintf(tr("%d 行目が空です"), i + 1)
		case strings.contains_rune(n, '/'):   return pairs, fmt.tprintf(tr("%d 行目: 名前に「/」は使えません"), i + 1)
		case n == "." || n == "..":           return pairs, fmt.tprintf(tr("%d 行目: その名前は使えません"), i + 1)
		case n in seen:                       return pairs, fmt.tprintf(tr("「%s」が重複しています"), n)
		}
		seen[n] = true
		if n == olds[i] do continue
		if n not_in renamed && exists(n) do return pairs, fmt.tprintf(tr("「%s」は既にあります"), n)
		append(&pairs, [2]string{olds[i], n})
	}
	return pairs, ""
}

// The editor in the terminal panel closed.
job_finished :: proc(ok: bool) {
	if net_job_done(ok) do return
	if bulk.file == "" do return
	defer bulk_clear()
	data, err := os.read_entire_file_from_path(bulk.file, context.temp_allocator)
	if !ok || err != nil {
		toastf(tr("エディターが失敗したため、名前は変えませんでした"))
		return
	}
	@(static) dir: string
	dir = bulk.dir
	pairs, problem := bulk_plan(bulk.olds[:], string(data), proc(name: string) -> bool {
		p, _ := filepath.join({dir, name}, context.temp_allocator)
		return os.exists(p)
	})
	if problem != "" {
		toastf(tr("%s。名前は変えませんでした"), problem)
		return
	}
	if len(pairs) == 0 {
		toastf(tr("変更はありませんでした"))
		return
	}
	abs := make([dynamic][2]string, context.temp_allocator)
	for pr in pairs {
		a, _ := filepath.join({bulk.dir, pr[0]}, context.temp_allocator)
		b, _ := filepath.join({bulk.dir, pr[1]}, context.temp_allocator)
		append(&abs, [2]string{a, b})
	}
	n, done := rename_pairs(abs[:])
	if !done do return
	if app.cwd == bulk.dir do reload()
	toast_undo(fmt_items(n, "名前変更しました"))
}
