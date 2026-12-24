package main

// Software renderer into a premultiplied ARGB8888 buffer (the Wayland shm surface).

import "base:runtime"
import "core:math"

Color :: [4]u8 // r, g, b, a (straight alpha)

Rect :: struct {
	x, y, w, h: f32,
}

Canvas :: struct {
	px:     [^]u32,
	w, h:   i32,
	stride: i32, // in pixels
	clip:   [4]i32, // x0, y0, x1, y1
	limit:  [4]i32, // what this frame may touch (damage.odin); all zero = the whole canvas
}

@(private = "file")
canvas_limit :: proc() -> [4]i32 {return cv.limit if cv.limit[2] > 0 else {0, 0, cv.w, cv.h}}

cv: Canvas
draw_alpha: u32 = 255 // global opacity for fade animations
radius_k: f32 = 1 // corner radius multiplier (config.ame theme.radius)

hex :: proc(v: u32, a: u8 = 255) -> Color {
	return {u8(v >> 16), u8(v >> 8), u8(v), a}
}

with_alpha :: proc(c: Color, a: u8) -> Color {
	return {c.r, c.g, c.b, a}
}

contains :: proc(r: Rect, x, y: f32) -> bool {
	return x >= r.x && y >= r.y && x < r.x + r.w && y < r.y + r.h
}

shrink :: proc(r: Rect, d: f32) -> Rect {
	return {r.x + d, r.y + d, r.w - 2 * d, r.h - 2 * d}
}

set_clip :: proc(r: Rect) {
	l := canvas_limit()
	cv.clip = {
		max(i32(math.floor(r.x)), l[0]),
		max(i32(math.floor(r.y)), l[1]),
		min(i32(math.ceil(r.x + r.w)), l[2]),
		min(i32(math.ceil(r.y + r.h)), l[3]),
	}
}

reset_clip :: proc() {
	cv.clip = canvas_limit()
}

clear_canvas :: proc(c: Color) {
	a := u32(c.a)
	p := a << 24 | (u32(c.r) * a / 255) << 16 | (u32(c.g) * a / 255) << 8 | u32(c.b) * a / 255
	x0, x1 := cv.clip[0], cv.clip[2]
	if x1 <= x0 do return
	for y in cv.clip[1] ..< cv.clip[3] {
		row := cv.px[y * cv.stride + x0:][:x1 - x0]
		for &v in row do v = p
	}
}

// x / 255 rounded, without a division (exact for x < 65536).
div255 :: #force_inline proc "contextless" (x: u32) -> u32 {
	t := x + 128
	return (t + (t >> 8)) >> 8
}

// Premultiplied "over" of a color with alpha a (0..255) onto d: two channels per multiply,
// each 16-bit lane holds at most 255 * 255, so lanes never carry into each other.
@(private = "file")
over :: #force_inline proc "contextless" (d, src_rb, src_ag, inv: u32) -> u32 {
	rb := (d & 0x00ff00ff) * inv + src_rb + 0x00800080
	ag := ((d >> 8) & 0x00ff00ff) * inv + src_ag + 0x00800080
	rb = ((rb + ((rb >> 8) & 0x00ff00ff)) >> 8) & 0x00ff00ff
	ag = (ag + ((ag >> 8) & 0x00ff00ff)) & 0xff00ff00
	return rb | ag
}

blend :: #force_inline proc(p: ^u32, c: Color, cov: u32) {
	a := div255(div255(u32(c.a) * cov) * draw_alpha)
	if a == 0 do return
	inv := 255 - a
	p^ = over(p^, (u32(c.r) * a) << 16 | u32(c.b) * a, (255 * a) << 16 | u32(c.g) * a, inv)
}

// A run of pixels in one color: the source is set up once, opaque runs are plain stores.
blend_span :: proc(row: []u32, c: Color) {
	a := div255(u32(c.a) * draw_alpha)
	if a == 0 do return
	if a == 255 {
		v := 0xff000000 | u32(c.r) << 16 | u32(c.g) << 8 | u32(c.b)
		for &d in row do d = v
		return
	}
	inv := 255 - a
	src_rb := (u32(c.r) * a) << 16 | u32(c.b) * a
	src_ag := (255 * a) << 16 | u32(c.g) * a
	for &d in row do d = over(d, src_rb, src_ag, inv)
}

fill :: proc(r: Rect, c: Color) {
	x0 := max(i32(math.round(r.x)), cv.clip[0])
	y0 := max(i32(math.round(r.y)), cv.clip[1])
	x1 := min(i32(math.round(r.x + r.w)), cv.clip[2])
	y1 := min(i32(math.round(r.y + r.h)), cv.clip[3])
	if x1 <= x0 do return
	for y in y0 ..< y1 do blend_span(cv.px[y * cv.stride + x0:][:x1 - x0], c)
}

// Anti-aliased rounded rectangle; ring > 0 draws only a border of that width.
rrect :: proc(r: Rect, rad: f32, c: Color, ring: f32 = 0) {
	if r.w <= 0 || r.h <= 0 do return
	// circles and pills stay round; other corners follow the theme's radius
	rad := min(rad, r.w / 2, r.h / 2) if rad >= min(r.w, r.h) / 2 - 0.5 else min(rad * radius_k, r.w / 2, r.h / 2)
	x0 := max(i32(math.floor(r.x)), cv.clip[0])
	y0 := max(i32(math.floor(r.y)), cv.clip[1])
	x1 := min(i32(math.ceil(r.x + r.w)), cv.clip[2])
	y1 := min(i32(math.ceil(r.y + r.h)), cv.clip[3])
	cx, cy := r.x + r.w / 2, r.y + r.h / 2
	hx, hy := r.w / 2 - rad, r.h / 2 - rad
	edge_px :: #force_inline proc(x, y: i32, cx, hx, qy, rad, ring: f32, c: Color) {
		qx := abs(f32(x) + 0.5 - cx) - hx
		d: f32
		if qx > 0 && qy > 0 {
			d = math.sqrt(qx * qx + qy * qy) - rad
		} else {
			d = max(qx, qy) - rad
		}
		cov := clamp(0.5 - d, 0, 1)
		if ring > 0 do cov -= clamp(0.5 - d - ring, 0, 1)
		if cov > 0 do blend(&cv.px[y * cv.stride + x], c, u32(cov * 255))
	}
	for y in y0 ..< y1 {
		qy := abs(f32(y) + 0.5 - cy) - hy
		// rows away from the corners: only the left/right edges need anti-aliasing,
		// the middle is solid (filled) or, for a ring, empty (skipped)
		if qy < -0.5 && qy - rad < -(ring + 1) {
			m := min(0, rad - ring - 1)
			ix0 := max(i32(math.ceil(cx - (hx + m) - 0.5)), x0)
			ix1 := min(i32(math.floor(cx + (hx + m) - 0.5)) + 1, x1)
			if ix1 > ix0 {
				for x in x0 ..< ix0 do edge_px(x, y, cx, hx, qy, rad, ring, c)
				if ring <= 0 {
					blend_span(cv.px[y * cv.stride + ix0:][:ix1 - ix0], c)
				}
				for x in ix1 ..< x1 do edge_px(x, y, cx, hx, qy, rad, ring, c)
				continue
			}
		}
		// rows through the rounded ends: between the corners the coverage is the same all along
		// the row (only qy matters), so only the corner pixels need the distance
		if qy >= 0 && hx > 0 {
			ix0 := max(i32(math.ceil(cx - hx - 0.5)), x0)
			ix1 := min(i32(math.floor(cx + hx - 0.5)) + 1, x1)
			if ix1 > ix0 {
				d := qy - rad
				cov := clamp(0.5 - d, 0, 1)
				if ring > 0 do cov -= clamp(0.5 - d - ring, 0, 1)
				for x in x0 ..< ix0 do edge_px(x, y, cx, hx, qy, rad, ring, c)
				if cov > 0 do blend_span(cv.px[y * cv.stride + ix0:][:ix1 - ix0], {c.r, c.g, c.b, u8(f32(c.a) * cov + 0.5)})
				for x in ix1 ..< x1 do edge_px(x, y, cx, hx, qy, rad, ring, c)
				continue
			}
		}
		for x in x0 ..< x1 do edge_px(x, y, cx, hx, qy, rad, ring, c)
	}
}

// Draws text with its baseline at y; returns the advance width.
text :: proc(x, y: f32, s: string, size: i32, c: Color, bold := false) -> f32 {
	return text_raw(x, y, tr(s), size, c, bold)
}

// text() without the English lookup: what the user typed is drawn as it is.
text_raw :: proc(x, y: f32, s: string, size: i32, c: Color, bold := false) -> f32 {
	pen := i32(math.round(x))
	by := i32(math.round(y))
	for r in s {
		g := get_glyph(r, size, bold)
		gx, gy := pen + g.left, by - g.top
		for j in 0 ..< g.h {
			py := gy + j
			if py < cv.clip[1] || py >= cv.clip[3] do continue
			for i in 0 ..< g.w {
				px := gx + i
				if px < cv.clip[0] || px >= cv.clip[2] do continue
				if m := g.px[j * g.w + i]; m != 0 do blend(&cv.px[py * cv.stride + px], c, u32(m))
			}
		}
		pen += g.adv
	}
	return f32(pen) - x
}

// Baseline that vertically centers a line of `size` px text inside r.
baseline :: proc(r: Rect, size: i32) -> f32 {
	asc, desc := font_metrics(size)
	return math.round(r.y + (r.h + f32(asc - desc)) / 2)
}

// Centered single glyph (icons from the symbol font).
glyph_center :: proc(r: Rect, g: rune, size: i32, c: Color) {
	gl := get_glyph(g, size)
	x := r.x + (r.w - f32(gl.w)) / 2 - f32(gl.left)
	y := r.y + (r.h - f32(gl.h)) / 2 + f32(gl.top)
	buf: [4]u8
	n := encode_rune(buf[:], g)
	text(x, y, string(buf[:n]), size, c)
}

encode_rune :: proc(buf: []u8, r: rune) -> int {
	switch {
	case r < 0x80:
		buf[0] = u8(r); return 1
	case r < 0x800:
		buf[0] = u8(0xC0 | r >> 6); buf[1] = u8(0x80 | r & 0x3F); return 2
	case r < 0x10000:
		buf[0] = u8(0xE0 | r >> 12); buf[1] = u8(0x80 | (r >> 6) & 0x3F); buf[2] = u8(0x80 | r & 0x3F); return 3
	}
	buf[0] = u8(0xF0 | r >> 18); buf[1] = u8(0x80 | (r >> 12) & 0x3F)
	buf[2] = u8(0x80 | (r >> 6) & 0x3F); buf[3] = u8(0x80 | r & 0x3F)
	return 4
}

// ---------------------------------------------------------------------------
// Adwaita-style file icons, drawn procedurally (no icon theme / SVG loader needed)

// tint: 0 = Adwaita blue, else the tag's 0xRRGGBB (the folder itself takes the color)
// Folder and page icons are several anti-aliased shapes each, and a folder view shows
// hundreds: each look and size is drawn once into a bitmap, then only copied.
@(private = "file")
Icon_Key :: struct {
	folder, lang: bool,
	kind:         Kind,
	emblem:       rune,
	tint:         u32,
	s:            i32,
}
@(private = "file") icon_bitmaps: map[Icon_Key][]u32

icon_bitmaps_clear :: proc() {
	for _, img in icon_bitmaps do delete(img, runtime.heap_allocator())
	clear(&icon_bitmaps)
}

// Draws the icon from its bitmap (false: too small / big to be worth one, draw it directly).
@(private = "file")
cached_icon :: proc(x, y: f32, key: Icon_Key) -> bool {
	if key.s < 8 || key.s > 256 do return false
	img, ok := icon_bitmaps[key]
	if !ok {
		if len(icon_bitmaps) >= 96 do icon_bitmaps_clear() // zoom animations pass through many sizes
		// the heap, whatever context.allocator is: the cache outlives any one caller
		if icon_bitmaps == nil do icon_bitmaps = make(map[Icon_Key][]u32, runtime.heap_allocator())
		img = make([]u32, int(key.s) * int(key.s), runtime.heap_allocator())
		saved_cv, saved_alpha := cv, draw_alpha
		cv = Canvas{px = raw_data(img), w = key.s, h = key.s, stride = key.s, clip = {0, 0, key.s, key.s}}
		draw_alpha = 255
		if key.folder do folder_shapes(0, 0, f32(key.s), key.emblem, key.tint)
		else do page_shapes(0, 0, f32(key.s), key.kind, key.lang)
		cv, draw_alpha = saved_cv, saved_alpha
		icon_bitmaps[key] = img
	}
	blit_image(x, y, img, int(key.s), int(key.s))
	return true
}

folder_icon :: proc(x, y, s: f32, emblem: rune = 0, tint: u32 = 0) {
	if !cached_icon(x, y, {folder = true, emblem = emblem, tint = tint, s = i32(math.round(s))}) do folder_shapes(x, y, s, emblem, tint)
}

folder_shapes :: proc(x, y, s: f32, emblem: rune, tint: u32) {
	base: u32 = 0x62a0ea if tint == 0 else tint
	shade :: proc(c: u32, f: f32, a: u8 = 255) -> Color {
		return {u8(f32((c >> 16) & 255) * f), u8(f32((c >> 8) & 255) * f), u8(f32(c & 255) * f), a}
	}
	back, mid := shade(base, 0.62), shade(base, 0.8)
	rrect({x + 0.06 * s, y + 0.12 * s, 0.38 * s, 0.14 * s}, 0.05 * s, back)
	rrect({x + 0.06 * s, y + 0.17 * s, 0.88 * s, 0.68 * s}, 0.07 * s, back)
	rrect({x + 0.12 * s, y + 0.24 * s, 0.76 * s, 0.30 * s}, 0.03 * s, hex(0xdeddda))
	rrect({x + 0.06 * s, y + 0.31 * s, 0.88 * s, 0.56 * s}, 0.07 * s, mid)
	rrect({x + 0.06 * s, y + 0.31 * s, 0.88 * s, 0.50 * s}, 0.07 * s, hex(base))
	if emblem != 0 && s >= 32 {
		glyph_center({x + 0.06 * s, y + 0.34 * s, 0.88 * s, 0.48 * s}, emblem, i32(0.24 * s), shade(base, 0.45, 220))
	}
}

Kind :: enum u8 {
	Generic, Text, Code, Image, Video, Audio, Archive, Pdf, Document, Exec,
}

KIND_COLOR := [Kind]u32 {
	.Generic  = 0x9a9996,
	.Text     = 0x77767b,
	.Code     = 0x3584e4,
	.Image    = 0x9141ac,
	.Video    = 0xe01b24,
	.Audio    = 0xe66100,
	.Archive  = 0x865e3c,
	.Pdf      = 0xc01c28,
	.Document = 0x1c71d8,
	.Exec     = 0x26a269,
}

KIND_GLYPH := [Kind]rune {
	.Generic  = 0xf016, // fa-file-o
	.Text     = 0xf0f6, // fa-file-text-o
	.Code     = 0xf121, // fa-code
	.Image    = 0xf03e, // fa-picture-o
	.Video    = 0xf008, // fa-film
	.Audio    = 0xf001, // fa-music
	.Archive  = 0xf1c6, // fa-file-archive-o
	.Pdf      = 0xf1c1, // fa-file-pdf-o
	.Document = 0xf15c, // fa-file-text
	.Exec     = 0xf120, // fa-terminal
}

// name (optional) picks a programming-language logo by extension / file name.
file_icon :: proc(x, y, s: f32, kind: Kind, name := "") {
	l: Lang
	is_lang := false
	if name != "" do l, is_lang = lang_of(name)
	key := Icon_Key{lang = is_lang, kind = .Generic if is_lang else kind, s = i32(math.round(s))}
	if !cached_icon(x, y, key) do page_shapes(x, y, s, key.kind, is_lang)
	if is_lang {
		// small (list rows) gets a bigger share of the page so the logo stays readable
		page := Rect{x + 0.18 * s, y + 0.06 * s, 0.64 * s, 0.86 * s}
		draw_lang({page.x, page.y + page.h * 0.25, page.w, page.h * 0.65}, l, (0.42 if s >= 32 else 0.5) * s)
	}
}

// The page; with its kind's mark unless a logo goes on it.
page_shapes :: proc(x, y, s: f32, kind: Kind, lang: bool) {
	page := Rect{x + 0.18 * s, y + 0.06 * s, 0.64 * s, 0.86 * s}
	rrect(page, 0.06 * s, hex(0xf6f5f4, 240))
	rrect({page.x + page.w - 0.2 * s, page.y, 0.2 * s, 0.2 * s}, 0.04 * s, hex(0xc0bfbc))
	band := Rect{page.x, page.y + page.h * 0.52, page.w, page.h * 0.3}
	if lang do return
	if s >= 32 {
		glyph_center(band, KIND_GLYPH[kind], i32(0.26 * s), hex(KIND_COLOR[kind]))
	} else {
		rrect(shrink(band, 0.08 * s), 0.03 * s, hex(KIND_COLOR[kind]))
	}
}

// Anti-aliased ring sector between radii r0..r1 and angles a0..a1 (radians, clockwise from +x).
ring_seg :: proc(cx, cy, r0, r1, a0, a1: f32, c: Color) {
	if r1 <= 0 || a1 <= a0 do return
	full := a1 - a0 >= 2 * math.PI - 0.001
	// bounding box of the sector only (not of the whole circle)
	bx0, by0, bx1, by1 := cx - r1, cy - r1, cx + r1, cy + r1
	if !full {
		bx0, by0, bx1, by1 = cx, cy, cx, cy
		grow :: proc(b: ^[4]f32, x, y: f32) {b[0] = min(b[0], x); b[1] = min(b[1], y); b[2] = max(b[2], x); b[3] = max(b[3], y)}
		bb := [4]f32{bx0, by0, bx1, by1}
		if r0 > 0 do bb = {cx + math.cos(a0) * r0, cy + math.sin(a0) * r0, cx + math.cos(a0) * r0, cy + math.sin(a0) * r0}
		for a in ([2]f32{a0, a1}) {
			grow(&bb, cx + math.cos(a) * r1, cy + math.sin(a) * r1)
			grow(&bb, cx + math.cos(a) * r0, cy + math.sin(a) * r0)
		}
		for k := math.ceil(a0 / (math.PI / 2)); k * (math.PI / 2) < a1; k += 1 { // axis extremes inside the arc
			a := k * (math.PI / 2)
			grow(&bb, cx + math.cos(a) * r1, cy + math.sin(a) * r1)
		}
		bx0, by0, bx1, by1 = bb[0], bb[1], bb[2], bb[3]
	}
	x0 := max(i32(bx0 - 1), cv.clip[0])
	y0 := max(i32(by0 - 1), cv.clip[1])
	x1 := min(i32(bx1 + 2), cv.clip[2])
	y1 := min(i32(by1 + 2), cv.clip[3])
	// squared radii: outside the band skip, inside it no sqrt (full coverage)
	ro2 := (r1 + 0.5) * (r1 + 0.5)
	ri2 := max(r0 - 0.5, 0) * max(r0 - 0.5, 0)
	in_full := (r0 + 0.5) * (r0 + 0.5) if r0 > 0 else 0
	out_full := max(r1 - 0.5, 0) * max(r1 - 0.5, 0)
	// angular edges as half-planes: cross products are the distance in px to each edge
	ux0, uy0 := math.cos(a0), math.sin(a0)
	ux1, uy1 := math.cos(a1), math.sin(a1)
	wide := a1 - a0 > math.PI
	for y in y0 ..< y1 {
		dy := f32(y) + 0.5 - cy
		dy2 := dy * dy
		if dy2 >= ro2 do continue
		half := math.sqrt(ro2 - dy2)
		xs := max(x0, i32(cx - half))
		xe := min(x1, i32(cx + half) + 1)
		row := cv.px[y * cv.stride:]
		for x in xs ..< xe {
			dx := f32(x) + 0.5 - cx
			d2 := dx * dx + dy2
			if d2 >= ro2 || d2 <= ri2 do continue
			cov: f32 = 1
			if d2 < in_full || d2 > out_full {
				d := math.sqrt(d2)
				cov = clamp(d - r0 + 0.5, 0, 1) * clamp(r1 - d + 0.5, 0, 1)
				if cov <= 0 do continue
			}
			if !full {
				e0 := clamp(ux0 * dy - uy0 * dx + 0.5, 0, 1) // after the start edge
				e1 := clamp(dx * uy1 - dy * ux1 + 0.5, 0, 1) // before the end edge
				cov *= max(e0, e1) if wide else e0 * e1
				if cov <= 0 do continue
			}
			blend(&row[x], c, u32(cov * 255))
		}
	}
}

// Bilinear resize into a new premultiplied image (for caching scaled pictures).
scale_image :: proc(src: []u32, sw, sh, w, h: int, allocator := context.allocator) -> []u32 {
	out := make([]u32, w * h, allocator)
	sx, sy := f32(sw) / f32(w), f32(sh) / f32(h)
	for y in 0 ..< h {
		fy := clamp((f32(y) + 0.5) * sy - 0.5, 0, f32(sh - 1))
		iy := int(fy)
		iy1 := min(iy + 1, sh - 1)
		wy := u32((fy - f32(iy)) * 256)
		for x in 0 ..< w {
			fx := clamp((f32(x) + 0.5) * sx - 0.5, 0, f32(sw - 1))
			ix := int(fx)
			ix1 := min(ix + 1, sw - 1)
			wx := u32((fx - f32(ix)) * 256)
			a, b := src[iy * sw + ix], src[iy * sw + ix1]
			c, d := src[iy1 * sw + ix], src[iy1 * sw + ix1]
			s: u32
			for sh8 := u32(0); sh8 < 32; sh8 += 8 {
				top := ((a >> sh8) & 255) * (256 - wx) + ((b >> sh8) & 255) * wx
				bot := ((c >> sh8) & 255) * (256 - wx) + ((d >> sh8) & 255) * wx
				s |= ((top * (256 - wy) + bot * wy) >> 16) << sh8
			}
			out[y * w + x] = s
		}
	}
	return out
}

// Blends a premultiplied image at (x, y) without scaling (cheap: no sampling).
blit_image :: proc(x, y: f32, img: []u32, w, h: int) {
	ox, oy := i32(math.round(x)), i32(math.round(y))
	x0 := max(ox, cv.clip[0])
	y0 := max(oy, cv.clip[1])
	x1 := min(ox + i32(w), cv.clip[2])
	y1 := min(oy + i32(h), cv.clip[3])
	for py in y0 ..< y1 {
		src := img[int(py - oy) * w:]
		dst := cv.px[py * cv.stride:]
		for px_ in x0 ..< x1 {
			s := src[px_ - ox]
			sa := s >> 24
			if sa == 255 && draw_alpha == 255 {
				dst[px_] = s
				continue
			}
			if draw_alpha != 255 {
				t: u32
				for sh8 := u32(0); sh8 < 32; sh8 += 8 do t |= div255(((s >> sh8) & 255) * draw_alpha) << sh8
				s = t
				sa = s >> 24
			}
			// premultiplied "over", two channels per multiply (SWAR), /256 instead of /255
			inv := 256 - sa
			dd := dst[px_]
			rb := ((dd & 0x00ff00ff) * inv >> 8) & 0x00ff00ff
			ag := ((dd >> 8) & 0x00ff00ff) * inv & 0xff00ff00
			dst[px_] = s + rb + ag
		}
	}
}
