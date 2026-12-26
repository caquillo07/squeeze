package ui

Vec2 :: [2]f32

// Logical units, y down. A window is the same size in logical units on a Retina display.
Rect :: struct {
	min, max: Vec2,
}

// The cut procs are the whole layout system: each one takes a strip off a side of r and
// returns it, and r keeps what is left. A screen is the window rect cut until every
// piece has a job. A strip never extends past r.

cut_left :: proc(r: ^Rect, amount: f32) -> Rect {
	x := min(r.min.x + amount, r.max.x)
	strip := Rect{r.min, {x, r.max.y}}
	r.min.x = x
	return strip
}

cut_right :: proc(r: ^Rect, amount: f32) -> Rect {
	x := max(r.max.x - amount, r.min.x)
	strip := Rect{{x, r.min.y}, r.max}
	r.max.x = x
	return strip
}

cut_top :: proc(r: ^Rect, amount: f32) -> Rect {
	y := min(r.min.y + amount, r.max.y)
	strip := Rect{r.min, {r.max.x, y}}
	r.min.y = y
	return strip
}

cut_bottom :: proc(r: ^Rect, amount: f32) -> Rect {
	y := max(r.max.y - amount, r.min.y)
	strip := Rect{{r.min.x, y}, r.max}
	r.max.y = y
	return strip
}

rect_size :: proc(r: Rect) -> Vec2 {
	return r.max - r.min
}

rect_center :: proc(r: Rect) -> Vec2 {
	return (r.min + r.max) / 2
}

// Shrinks every side; a negative amount grows it.
rect_inset :: proc(r: Rect, amount: Vec2) -> Rect {
	return {r.min + amount, r.max - amount}
}

// A rect of the given size with the same center as r.
rect_centered :: proc(r: Rect, size: Vec2) -> Rect {
	center := rect_center(r)
	return {center - size / 2, center + size / 2}
}

// The largest rect with this width/height ratio that fits inside r, centered.
rect_fit :: proc(r: Rect, aspect: f32) -> Rect {
	size := rect_size(r)
	if size.x > size.y * aspect {
		size.x = size.y * aspect
	} else {
		size.y = size.x / aspect
	}
	return rect_centered(r, size)
}

// The overlap. Rects that don't touch give an empty rect, never an inside-out one.
rect_intersect :: proc(a, b: Rect) -> Rect {
	low := Vec2{max(a.min.x, b.min.x), max(a.min.y, b.min.y)}
	high := Vec2{min(a.max.x, b.max.x), min(a.max.y, b.max.y)}
	return {low, {max(low.x, high.x), max(low.y, high.y)}}
}

rect_contains :: proc(r: Rect, p: Vec2) -> bool {
	return p.x >= r.min.x && p.x < r.max.x && p.y >= r.min.y && p.y < r.max.y
}
