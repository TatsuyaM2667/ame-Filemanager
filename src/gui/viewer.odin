package main

// Content loaders for the viewer (Space / double-click), so every file shows something:
//   PDF  → poppler-glib + cairo, loaded at runtime (dlopen): no hard dependency
//   SVG  → librsvg (same), fonts → FreeType sample sheet (font.odin)
//   PDF and SVG are parsed in a separate helper process (`ame-filemanager --render …`,
//   with memory / CPU limits and a timeout): a malicious or broken document can crash or
//   hang only the helper, never the file manager.
//   Word / Writer / PowerPoint / Excel / EPUB → their text, pulled out of the zip with bsdtar
//   archives → bsdtar listing, folders → their contents, anything else → hex dump

import "core:c"
import "core:image"
import "core:image/png"
import "core:strconv"
import "core:sys/posix"
import "core:dynlib"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"

// ---------------------------------------------------------------------------
// Runtime-loaded libraries

@(private = "file")
Libs :: struct {
	tried:                bool,
	pdf_ok, svg_ok:       bool,
	// gobject
	g_object_unref:       proc "c" (obj: rawptr),
	// cairo
	surface_create:       proc "c" (format: c.int, w, h: c.int) -> rawptr,
	cairo_create:         proc "c" (surface: rawptr) -> rawptr,
	cairo_scale:          proc "c" (cr: rawptr, sx, sy: f64),
	cairo_set_source_rgb: proc "c" (cr: rawptr, r, g, b: f64),
	cairo_paint:          proc "c" (cr: rawptr),
	surface_flush:        proc "c" (surface: rawptr),
	surface_data:         proc "c" (surface: rawptr) -> [^]u8,
	surface_stride:       proc "c" (surface: rawptr) -> c.int,
	cairo_destroy:        proc "c" (cr: rawptr),
	surface_destroy:      proc "c" (surface: rawptr),
	// poppler
	doc_new:              proc "c" (uri: cstring, password: cstring, err: rawptr) -> rawptr,
	doc_n_pages:          proc "c" (doc: rawptr) -> c.int,
	doc_page:             proc "c" (doc: rawptr, index: c.int) -> rawptr,
	page_size:            proc "c" (page: rawptr, w, h: ^f64),
	page_render:          proc "c" (page: rawptr, cr: rawptr),
	// rsvg
	svg_new:              proc "c" (path: cstring, err: rawptr) -> rawptr,
	svg_size:             proc "c" (h: rawptr, w, hh: ^f64) -> c.int,
	svg_render:           proc "c" (h: rawptr, cr: rawptr, viewport: ^[4]f64, err: rawptr) -> c.int,
}
@(private = "file") L: Libs

@(private = "file")
open_lib :: proc(names: []string) -> (dynlib.Library, bool) {
	for n in names {
		if lib, ok := dynlib.load_library(n); ok do return lib, true
	}
	return nil, false
}

@(private = "file")
sym :: proc(lib: dynlib.Library, name: string, dst: ^$T) -> bool {
	p, ok := dynlib.symbol_address(lib, name)
	if ok do dst^ = cast(T)p
	return ok
}

@(private = "file")
load_libs :: proc() {
	if L.tried do return
	L.tried = true
	gobj, ok1 := open_lib({"libgobject-2.0.so.0", "libgobject-2.0.so"})
	cairo, ok2 := open_lib({"libcairo.so.2", "libcairo.so"})
	if !ok1 || !ok2 do return
	base := sym(gobj, "g_object_unref", &L.g_object_unref) &&
		sym(cairo, "cairo_image_surface_create", &L.surface_create) &&
		sym(cairo, "cairo_create", &L.cairo_create) &&
		sym(cairo, "cairo_scale", &L.cairo_scale) &&
		sym(cairo, "cairo_set_source_rgb", &L.cairo_set_source_rgb) &&
		sym(cairo, "cairo_paint", &L.cairo_paint) &&
		sym(cairo, "cairo_surface_flush", &L.surface_flush) &&
		sym(cairo, "cairo_image_surface_get_data", &L.surface_data) &&
		sym(cairo, "cairo_image_surface_get_stride", &L.surface_stride) &&
		sym(cairo, "cairo_destroy", &L.cairo_destroy) &&
		sym(cairo, "cairo_surface_destroy", &L.surface_destroy)
	if !base do return
	if pop, ok := open_lib({"libpoppler-glib.so.8", "libpoppler-glib.so"}); ok {
		L.pdf_ok =
			sym(pop, "poppler_document_new_from_file", &L.doc_new) &&
			sym(pop, "poppler_document_get_n_pages", &L.doc_n_pages) &&
			sym(pop, "poppler_document_get_page", &L.doc_page) &&
			sym(pop, "poppler_page_get_size", &L.page_size) &&
			sym(pop, "poppler_page_render", &L.page_render)
	}
	if rsvg, ok := open_lib({"librsvg-2.so.2", "librsvg-2.so"}); ok {
		L.svg_ok =
			sym(rsvg, "rsvg_handle_new_from_file", &L.svg_new) &&
			sym(rsvg, "rsvg_handle_get_intrinsic_size_in_pixels", &L.svg_size) &&
			sym(rsvg, "rsvg_handle_render_document", &L.svg_render)
	}
}

// Draws into a fresh cairo surface (white for documents) and returns its pixels.
@(private = "file")
with_surface :: proc(w, h: int, white: bool, draw: proc(cr: rawptr, data: rawptr), data: rawptr) -> []u32 {
	surf := L.surface_create(0, c.int(w), c.int(h)) // CAIRO_FORMAT_ARGB32: premultiplied, like ours
	cr := L.cairo_create(surf)
	if white {
		L.cairo_set_source_rgb(cr, 1, 1, 1)
		L.cairo_paint(cr)
	}
	draw(cr, data)
	L.surface_flush(surf)
	src := L.surface_data(surf)
	stride := int(L.surface_stride(surf))
	out := make([]u32, w * h)
	for y in 0 ..< h do copy(out[y * w:][:w], slice.reinterpret([]u32, src[y * stride:][:w * 4]))
	L.cairo_destroy(cr)
	L.surface_destroy(surf)
	return out
}

// ---------------------------------------------------------------------------
// PDF

@(private = "file")
_pdf_open :: proc(path: string) -> (doc: rawptr, pages: int) {
	load_libs()
	if !L.pdf_ok do return nil, 0
	uri := strings.clone_to_cstring(file_uri(path), context.temp_allocator)
	doc = L.doc_new(uri, nil, nil)
	if doc == nil do return nil, 0
	return doc, int(L.doc_n_pages(doc))
}

// Renders page `index` at `width` pixels wide.
@(private = "file")
_pdf_render :: proc(doc: rawptr, index, width: int) -> (img: []u32, w, h: int) {
	page := L.doc_page(doc, c.int(index))
	if page == nil do return
	defer L.g_object_unref(page)
	pw, ph: f64
	L.page_size(page, &pw, &ph)
	if pw <= 0 || ph <= 0 do return
	w = max(width, 16)
	h = int(f64(w) * ph / pw)
	Ctx :: struct {page: rawptr, s: f64}
	ctx := Ctx{page, f64(w) / pw}
	img = with_surface(w, h, true, proc(cr: rawptr, data: rawptr) {
		x := (^Ctx)(data)
		L.cairo_scale(cr, x.s, x.s)
		L.page_render(x.page, cr)
	}, &ctx)
	return
}

// ---------------------------------------------------------------------------
// SVG

@(private = "file")
_svg_render :: proc(path: string, max_side: int) -> (img: []u32, w, h: int) {
	load_libs()
	if !L.svg_ok do return
	handle := L.svg_new(strings.clone_to_cstring(path, context.temp_allocator), nil)
	if handle == nil do return
	defer L.g_object_unref(handle)
	iw, ih: f64
	if L.svg_size(handle, &iw, &ih) == 0 || iw <= 0 || ih <= 0 do iw, ih = 512, 512
	s := f64(max_side) / max(iw, ih)
	w, h = max(int(iw * s), 1), max(int(ih * s), 1)
	Ctx :: struct {handle: rawptr, vp: [4]f64}
	ctx := Ctx{handle, {0, 0, f64(w), f64(h)}}
	img = with_surface(w, h, false, proc(cr: rawptr, data: rawptr) {
		x := (^Ctx)(data)
		L.svg_render(x.handle, cr, &x.vp, nil)
	}, &ctx)
	return
}

// ---------------------------------------------------------------------------
// The helper process (runs before any window or font is opened)

// `ame-filemanager --render pdf-info PATH` → "AMEPDF <pages>\n"
// `ame-filemanager --render pdf PATH PAGE WIDTH` / `--render svg PATH MAX` → "AMEIMG <w> <h>\n" + w*h ARGB words
render_helper_main :: proc(args: []string) -> int {
	// a hostile document gets 1.5 GB and 20 s of CPU, then the kernel stops it
	lim := posix.rlimit{rlim_cur = 1536 << 20, rlim_max = 1536 << 20}
	posix.setrlimit(.AS, &lim)
	cpu := posix.rlimit{rlim_cur = 20, rlim_max = 20}
	posix.setrlimit(.CPU, &cpu)
	num :: proc(s: string) -> int {v, _ := strconv.parse_int(s); return v}
	img: []u32
	w, h: int
	switch {
	case len(args) == 2 && args[0] == "pdf-info":
		_, pages := _pdf_open(args[1])
		fmt.printf("AMEPDF %d\n", pages)
		return 0 if pages > 0 else 1
	case len(args) == 4 && args[0] == "pdf":
		doc, pages := _pdf_open(args[1])
		page := num(args[2])
		if doc == nil || page < 0 || page >= pages do return 1
		img, w, h = _pdf_render(doc, page, clamp(num(args[3]), 16, 8192))
	case len(args) == 3 && args[0] == "svg":
		img, w, h = _svg_render(args[1], clamp(num(args[2]), 16, 8192))
	case len(args) == 3 && args[0] == "thumb": // PDF's first page / SVG as a 128 px PNG (thumbs.odin)
		return 0 if render_thumb(args[1], args[2]) else 1
	case:
		return 2
	}
	if img == nil do return 1
	header := fmt.tprintf("AMEIMG %d %d\n", w, h)
	if _, err := os.write(os.stdout, transmute([]u8)header); err != nil do return 1
	if _, err := os.write(os.stdout, slice.to_bytes(img)); err != nil do return 1
	return 0
}

// Runs the helper and collects its stdout (10 s, 512 MB at most); ok=false if it failed.
@(private = "file")
run_helper :: proc(args: ..string) -> (data: []u8, ok: bool) {
	exe, eerr := os.get_executable_path(context.temp_allocator)
	if eerr != nil do return
	r, w, perr := os.pipe()
	if perr != nil do return
	cmd := make([dynamic]string, context.temp_allocator)
	append(&cmd, exe, "--render")
	append(&cmd, ..args)
	p, serr := os.process_start({command = cmd[:], stdout = w})
	os.close(w)
	defer os.close(r)
	if serr != nil do return
	fd := posix.FD(os.fd(r))
	buf := make([dynamic]u8, context.temp_allocator)
	chunk: [65536]u8
	deadline := ticks_ms() + 10_000
	failed := false
	for {
		left := deadline - ticks_ms()
		pfd := posix.pollfd{fd = fd, events = {.IN}}
		if left <= 0 || posix.poll(&pfd, 1, c.int(left)) <= 0 {failed = true; break} // hung
		n := posix.read(fd, &chunk[0], len(chunk))
		if n <= 0 do break
		append(&buf, ..chunk[:n])
		if len(buf) > 512 << 20 {failed = true; break}
	}
	if failed do _ = os.process_kill(p)
	state, _ := os.process_wait(p)
	if failed || !state.exited || state.exit_code != 0 do return
	return buf[:], true
}

@(private = "file")
helper_image :: proc(args: ..string) -> (img: []u32, w, h: int) {
	data, ok := run_helper(..args)
	if !ok do return
	nl := strings.index_byte(string(data), '\n')
	if nl < 0 do return
	f := strings.fields(string(data[:nl]), context.temp_allocator)
	if len(f) != 3 || f[0] != "AMEIMG" do return
	iw, _ := strconv.parse_int(f[1])
	ih, _ := strconv.parse_int(f[2])
	px := data[nl + 1:]
	if iw <= 0 || ih <= 0 || iw > 8192 || ih > 65536 || len(px) != iw * ih * 4 do return // trust nothing it says
	img = make([]u32, iw * ih)
	copy(slice.to_bytes(img), px)
	return img, iw, ih
}

// In the helper: a thumbnail of a PDF (first page) or SVG, fitted in 128×128, saved as PNG.
@(private = "file")
render_thumb :: proc(path, out: string) -> bool {
	img: []u32
	w, h: int
	if strings.to_lower(filepath.ext(path), context.temp_allocator) == ".pdf" {
		doc, pages := _pdf_open(path)
		if doc == nil || pages < 1 do return false
		img, w, h = _pdf_render(doc, 0, THUMB_SIZE)
		if h > THUMB_SIZE && h > 0 do img, w, h = _pdf_render(doc, 0, max(THUMB_SIZE * w / h, 8)) // tall page: fit the height
	} else {
		img, w, h = _svg_render(path, THUMB_SIZE)
	}
	if img == nil || w <= 0 || h <= 0 do return false
	rgba := make([dynamic]u8, w * h * 4)
	for p, i in img { // premultiplied ARGB → straight RGBA
		a := p >> 24
		un :: proc(c, a: u32) -> u8 {return u8(min(c * 255 / a, 255)) if a > 0 else 0}
		rgba[i * 4], rgba[i * 4 + 1], rgba[i * 4 + 2], rgba[i * 4 + 3] = un((p >> 16) & 255, a), un((p >> 8) & 255, a), un(p & 255, a), u8(a)
	}
	im := image.Image{width = w, height = h, channels = 4, depth = 8, pixels = rgba}
	return png.save_to_file(out, &im) == nil
}

// The viewer's handle for an open PDF: just its path (each page is rendered by a helper).
@(private = "file")
Pdf_Doc :: struct {
	path: string,
}

pdf_open :: proc(path: string) -> (doc: rawptr, pages: int) {
	data, ok := run_helper("pdf-info", path)
	if !ok do return nil, 0
	f := strings.fields(string(data), context.temp_allocator)
	if len(f) != 2 || f[0] != "AMEPDF" do return nil, 0
	n, _ := strconv.parse_int(f[1])
	if n <= 0 do return nil, 0
	d := new(Pdf_Doc)
	d.path = strings.clone(path)
	return d, n
}

pdf_close :: proc(doc: rawptr) {
	if doc == nil do return
	d := (^Pdf_Doc)(doc)
	delete(d.path)
	free(d)
}

pdf_render :: proc(doc: rawptr, index, width: int) -> (img: []u32, w, h: int) {
	if doc == nil do return
	return helper_image("pdf", (^Pdf_Doc)(doc).path, fmt.tprint(index), fmt.tprint(width))
}

svg_render_file :: proc(path: string, max_side: int) -> (img: []u32, w, h: int) {
	return helper_image("svg", path, fmt.tprint(max_side))
}

// ---------------------------------------------------------------------------
// Office documents / EPUB: their text

@(private = "file")
unzip_member :: proc(path, member: string) -> string {
	_, out, _, err := os.process_exec({command = {"bsdtar", "-xOf", path, "--", member}}, context.temp_allocator) // "--": a member named "-T…" stays a name
	return string(out) if err == nil else ""
}

@(private = "file")
zip_members :: proc(path: string) -> []string {
	_, out, _, err := os.process_exec({command = {"bsdtar", "-tf", path}}, context.temp_allocator)
	if err != nil do return nil
	return strings.split_lines(strings.trim_space(string(out)), context.temp_allocator)
}

// XML/HTML → text: paragraphs and rows become new lines, tabs stay, tags vanish.
xml_text :: proc(xml: string, b: ^strings.Builder) {
	in_body := !strings.contains(xml, "<body")
	for i := 0; i < len(xml); {
		ch := xml[i]
		if ch == '<' {
			end := strings.index_byte(xml[i:], '>')
			if end < 0 do break
			tag := xml[i + 1:i + end]
			i += end + 1
			name := strings.trim_left(tag, "/")
			if k := strings.index_any(name, " /\t\n"); k >= 0 do name = name[:k]
			if colon := strings.index_byte(name, ':'); colon >= 0 do name = name[colon + 1:]
			switch name {
			case "body": in_body = true
			case "script", "style":
				if !strings.has_prefix(tag, "/") { // skip their contents
					close := strings.concatenate({"</", name}, context.temp_allocator)
					if k := strings.index(xml[i:], close); k >= 0 do i += k
				}
			case "p", "h", "h1", "h2", "h3", "h4", "h5", "h6", "li", "tr", "row", "si", "br", "line-break", "div":
				if in_body && (strings.has_prefix(tag, "/") || strings.has_suffix(tag, "/") || name == "br") do strings.write_byte(b, '\n')
			case "tab", "td", "c":
				if in_body && (strings.has_prefix(tag, "/") || strings.has_suffix(tag, "/")) do strings.write_byte(b, '\t')
			}
			continue
		}
		if !in_body {
			i += 1
			continue
		}
		if ch == '&' {
			ents := [?][2]string{{"&amp;", "&"}, {"&lt;", "<"}, {"&gt;", ">"}, {"&quot;", "\""}, {"&apos;", "'"}, {"&nbsp;", " "}}
			matched := false
			for e in ents do if strings.has_prefix(xml[i:], e[0]) {
				strings.write_string(b, e[1])
				i += len(e[0])
				matched = true
				break
			}
			if matched do continue
		}
		strings.write_byte(b, ch)
		i += 1
	}
}

// Returns the readable text of an office document / EPUB ("" if not one).
document_text :: proc(path: string) -> string {
	if !have_tool("bsdtar") do return ""
	b := strings.builder_make(context.temp_allocator)
	switch strings.to_lower(filepath.ext(path), context.temp_allocator) {
	case ".docx": xml_text(unzip_member(path, "word/document.xml"), &b)
	case ".xlsx": xml_text(unzip_member(path, "xl/sharedStrings.xml"), &b)
	case ".odt", ".ods", ".odp": xml_text(unzip_member(path, "content.xml"), &b)
	case ".pptx":
		slides := make([dynamic]string, context.temp_allocator)
		for m in zip_members(path) do if strings.has_prefix(m, "ppt/slides/slide") && strings.has_suffix(m, ".xml") do append(&slides, m)
		slice.sort_by(slides[:], natural_less)
		for m, i in slides {
			fmt.sbprintf(&b, tr("── スライド %d ──\n"), i + 1)
			xml_text(unzip_member(path, m), &b)
			strings.write_string(&b, "\n\n")
		}
	case ".epub":
		for m in zip_members(path) {
			lm := strings.to_lower(m, context.temp_allocator)
			if strings.has_suffix(lm, ".xhtml") || strings.has_suffix(lm, ".html") || strings.has_suffix(lm, ".htm") {
				xml_text(unzip_member(path, m), &b)
				strings.write_string(&b, "\n")
			}
		}
	case:
		return ""
	}
	// squeeze runs of blank lines
	out := strings.builder_make(context.temp_allocator)
	blank := 0
	for line in strings.split_lines(strings.to_string(b), context.temp_allocator) {
		l := strings.trim_right_space(line)
		if l == "" {
			blank += 1
			if blank > 1 do continue
		} else do blank = 0
		strings.write_string(&out, l)
		strings.write_byte(&out, '\n')
	}
	return strings.to_string(out)
}

// ---------------------------------------------------------------------------
// Archives, folders, binaries

archive_listing :: proc(path: string) -> string {
	if !have_tool("bsdtar") do return ""
	_, out, _, err := os.process_exec({command = {"bsdtar", "-tvf", path}}, context.temp_allocator)
	return string(out) if err == nil else ""
}

folder_listing :: proc(path: string) -> string {
	infos, err := os.read_all_directory_by_path(path, context.temp_allocator)
	if err != nil do return ""
	slice.sort_by(infos, proc(a, b: os.File_Info) -> bool {
		if (a.type == .Directory) != (b.type == .Directory) do return a.type == .Directory
		return natural_less(a.name, b.name)
	})
	b := strings.builder_make(context.temp_allocator)
	for fi in infos {
		if fi.type == .Directory do fmt.sbprintf(&b, "▸ %s/\n", fi.name)
		else do fmt.sbprintf(&b, "   %s    %s\n", fi.name, format_size(fi.size))
	}
	return strings.to_string(b)
}

hex_dump :: proc(data: []u8) -> string {
	b := strings.builder_make(context.temp_allocator)
	for off := 0; off < len(data); off += 16 {
		row := data[off:min(off + 16, len(data))]
		fmt.sbprintf(&b, "%08x  ", off)
		for i in 0 ..< 16 {
			if i < len(row) do fmt.sbprintf(&b, "%02x ", row[i])
			else do strings.write_string(&b, "   ")
			if i == 7 do strings.write_byte(&b, ' ')
		}
		strings.write_string(&b, " |")
		for x in row do strings.write_byte(&b, x if x >= 0x20 && x < 0x7f else '.')
		strings.write_string(&b, "|\n")
	}
	return strings.to_string(b)
}
