package main

import "base:runtime"

// Damage tracking: which parts of the window changed since the frame on screen.
// - Each frame is compared with the one on screen and only the changed bands are sent to
//   the compositor (it uploads and recomposes only those); an unchanged frame isn't sent.
// - Frames that only move a spinner or a progress bar are drawn inside their rect only
//   (the canvas limit), on top of a buffer first brought up to date with the screen.

DMG_MAX :: 6

Damage :: struct {
	r: [DMG_MAX][4]i32, // x0, y0, x1, y1 in buffer px
	n: int,
}

dmg_add :: proc(d: ^Damage, r: [4]i32) {
	if r[2] <= r[0] || r[3] <= r[1] do return
	if d.n == DMG_MAX { // out of slots: grow the last one
		l := &d.r[DMG_MAX - 1]
		l^ = {min(l[0], r[0]), min(l[1], r[1]), max(l[2], r[2]), max(l[3], r[3])}
		return
	}
	d.r[d.n] = r
	d.n += 1
}

// Bands of rows that differ between two frames, within area. Changed rows close together
// join one band: a few larger rects cost the compositor less than many slivers.
frame_diff :: proc(a, b: [^]u32, stride: i32, area: [4]i32) -> (d: Damage) {
	GAP :: 24
	w := area[2] - area[0]
	if w <= 0 do return
	open := false
	band: [4]i32
	last: i32
	for y in area[1] ..< area[3] {
		ra := a[y * stride + area[0]:][:w]
		rb := b[y * stride + area[0]:][:w]
		if runtime.memory_equal(raw_data(ra), raw_data(rb), int(w) * 4) do continue
		l, r := i32(0), w - 1
		for ra[l] == rb[l] do l += 1
		for ra[r] == rb[r] do r -= 1
		x0, x1 := area[0] + l, area[0] + r + 1
		if open && y - last <= GAP {
			band = {min(band[0], x0), band[1], max(band[2], x1), y + 1}
		} else {
			if open do dmg_add(&d, band)
			band, open = {x0, y, x1, y + 1}, true
		}
		last = y
	}
	if open do dmg_add(&d, band)
	return
}

// The damage of the last few frames sent, to bring an older buffer up to date.
@(private = "file")
hist: [4]struct {
	seq:  int,
	d:    Damage,
	full: bool,
}
screen_seq: int // frames sent so far: the one on screen

dmg_presented :: proc(d: Damage, full: bool) -> int {
	screen_seq += 1
	hist[screen_seq % len(hist)] = {screen_seq, d, full}
	return screen_seq
}

// Makes dst (showing frame dst_seq; 0 = unknown) show the frame on screen, held in src:
// only what changed in between is copied.
dmg_catch_up :: proc(dst, src: [^]u32, stride, w, h: i32, dst_seq: int) {
	regions: Damage
	whole := dst_seq <= 0 || screen_seq - dst_seq > len(hist)
	if !whole do for s in dst_seq + 1 ..= screen_seq {
		e := hist[s % len(hist)]
		if e.seq != s || e.full {
			whole = true
			break
		}
		for r in e.d.r[:e.d.n] do dmg_add(&regions, r)
	}
	if whole {
		regions = {}
		dmg_add(&regions, {0, 0, w, h})
	}
	for r in regions.r[:regions.n] {
		x0, y0, x1, y1 := max(r[0], 0), max(r[1], 0), min(r[2], w), min(r[3], h)
		for y in y0 ..< y1 do copy(dst[y * stride + x0:][:x1 - x0], src[y * stride + x0:][:x1 - x0])
	}
}
