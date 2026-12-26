package ui

// One struct draws everything: panels, borders, shadows, glyphs, lines and video. The
// backend draws the instances in order, so what is drawn later is on top.

Color :: [4]u8 // sRGB, straight alpha

White :: Color{255, 255, 255, 255}

// Belongs to the backend (an ^SDL_GPUTexture today); ui only passes it along.
Texture :: distinct rawptr

// Mirrored in ui.frag.glsl.
Fill :: enum u32 {
	Color,
	Glyph, // coverage from the glyph atlas, tinted by the colors
	Image, // the batch's image, tinted by the colors
	Line, // a segment with round ends; src holds its two end points
}

// Read by the vertex shader as per-instance attributes; keep in sync with ui.vert.glsl
// and the vertex layout in the backend.
Rect_Instance :: struct {
	dst:      Rect,
	src:      Rect, // Glyph: atlas texels. Image: 0..1. Line: the end points
	colors:   [4]Color, // top left, top right, bottom left, bottom right
	radius:   f32,
	border:   f32, // 0 is filled; otherwise the width of an outline inside dst
	softness: f32, // how far the edge fades; large values make shadows
	fill:     Fill,
}
#assert(size_of(Rect_Instance) == 64)

// A run of instances that share a clip rect and at most one image.
Batch :: struct {
	first, count: int,
	image:        Texture, // nil when no instance in the run needs one
	clip:         Rect,
}

MaxRects :: 32 * 1024 // 2 MiB of instances; a big window full of small text needs over 16K
MaxBatches :: 256
MaxClips :: 16

// Returns the instance so the caller can set what it needs beyond a filled rect. The
// pointer is valid until the next begin.
draw_rect :: proc(c: ^Context, r: Rect, color: Color, radius: f32 = 0) -> ^Rect_Instance {
	return push_instance(c, {dst = r, colors = {color, color, color, color}, radius = radius})
}

draw_border :: proc(c: ^Context, r: Rect, color: Color, radius: f32 = 0, width: f32 = 1) {
	instance := draw_rect(c, r, color, radius)
	instance.border = width
}

draw_gradient_down :: proc(c: ^Context, r: Rect, top, bottom: Color, radius: f32 = 0) {
	instance := draw_rect(c, r, top, radius)
	instance.colors = {top, top, bottom, bottom}
}

draw_shadow :: proc(c: ^Context, r: Rect, color: Color, radius, softness: f32) {
	instance := draw_rect(c, r, color, radius)
	instance.softness = softness
}

draw_line :: proc(c: ^Context, from, to: Vec2, color: Color, width: f32 = 1) {
	low := Vec2{min(from.x, to.x), min(from.y, to.y)}
	high := Vec2{max(from.x, to.x), max(from.y, to.y)}
	push_instance(
		c,
		{
			dst = rect_inset({low, high}, -width / 2),
			src = {from, to},
			colors = {color, color, color, color},
			border = width,
			fill = .Line,
		},
	)
}

draw_image :: proc(c: ^Context, r: Rect, image: Texture, radius: f32 = 0) {
	instance := Rect_Instance {
		dst    = r,
		src    = {{0, 0}, {1, 1}},
		colors = {White, White, White, White},
		radius = radius,
		fill   = .Image,
	}
	push_instance(c, instance, image)
}

// Everything until pop_clip is cut off at r, and also at the clip already in place.
push_clip :: proc(c: ^Context, r: Rect) {
	assert(c.clip_count < MaxClips, "push_clip without pop_clip?")
	c.clips[c.clip_count] = c.clip
	c.clip_count += 1
	c.clip = rect_intersect(c.clip, r)
}

pop_clip :: proc(c: ^Context) {
	assert(c.clip_count > 0, "pop_clip without push_clip")
	c.clip_count -= 1
	c.clip = c.clips[c.clip_count]
}

with_alpha :: proc(color: Color, alpha: f32) -> Color {
	result := color
	result.a = u8(f32(color.a) * clamp(alpha, 0, 1))
	return result
}

color_mix :: proc(a, b: Color, t: f32) -> Color {
	result: Color
	for i in 0 ..< 4 {
		result[i] = u8(f32(a[i]) + (f32(b[i]) - f32(a[i])) * clamp(t, 0, 1))
	}
	return result
}

@(private)
push_instance :: proc(c: ^Context, instance: Rect_Instance, image: Texture = nil) -> ^Rect_Instance {
	if c.rect_count == MaxRects || !batch_for_image(c, image) {
		// Full: drop it rather than crash, but count it so the loss is visible. Callers may
		// still write through the pointer, so hand them somewhere harmless.
		c.dropped_rects += 1
		c.discarded = instance
		return &c.discarded
	}
	slot := &c.rects[c.rect_count]
	slot^ = instance
	c.rect_count += 1
	c.batches[c.batch_count - 1].count += 1
	return slot
}

// Makes the last batch one that can take an instance with this image: same clip, and
// not already tied to another image. Returns false when the batch table is full.
@(private)
batch_for_image :: proc(c: ^Context, image: Texture) -> bool {
	if c.batch_count > 0 {
		last := &c.batches[c.batch_count - 1]
		same_image := image == nil || last.image == nil || last.image == image
		if last.clip == c.clip && same_image {
			if image != nil {
				last.image = image
			}
			return true
		}
	}
	if c.batch_count == MaxBatches {
		return false
	}
	c.batches[c.batch_count] = {
		first = c.rect_count,
		image = image,
		clip  = c.clip,
	}
	c.batch_count += 1
	return true
}
