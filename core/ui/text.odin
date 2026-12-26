package ui

import "core:math"
import stbtt "vendor:stb/truetype"

// Text is baked: at startup, and when the window moves to a display with another scale,
// every ASCII glyph is rasterized for every style into one atlas. Any other character joins
// the atlas the first time it is drawn. Drawing a string is then one table lookup and one
// rect per character. No shaping or kerning.

FirstAscii :: ' '
LastAscii :: '~'
AsciiCount :: int(LastAscii) - int(FirstAscii) + 1
MaxOtherGlyphs :: 1024 // in all styles together; past it they draw as '?'
MissingGlyph :: '□' // for characters the font doesn't have; both fonts have this one

AtlasSize :: 1024

// A font at a size. Text in the app picks one of these, never a raw size, which is what
// keeps a screen consistent.
Text_Style :: enum {
	Caption, // axis labels, hints
	Body,
	Strong, // section headers, buttons
	Title,
	Icon,
	Code, // every character is equally wide
}

Style_Font :: struct {
	font: Font,
	size: f32, // logical units per em
}

Font :: enum {
	Regular,
	Semibold,
	Mono,
}

style_fonts := [Text_Style]Style_Font {
	.Caption = {.Regular, 10},
	.Body    = {.Regular, 12},
	.Strong  = {.Semibold, 12},
	.Title   = {.Semibold, 13},
	.Icon    = {.Regular, 16},
	.Code    = {.Mono, 14},
}

Align :: enum {
	Left,
	Center,
	Right,
}

Glyph :: struct {
	src:     Rect, // atlas texels
	offset:  Vec2, // pixels from the pen position on the baseline to the glyph's top left
	advance: f32, // pixels
}

// Names a character outside ASCII.
Glyph_Key :: struct {
	style:     Text_Style,
	character: rune,
}

Baked_Style :: struct {
	glyphs:     [AsciiCount]Glyph,
	cap_height: f32, // pixels
}

text_width :: proc(c: ^Context, style: Text_Style, text: string) -> f32 {
	width: f32
	for character in text {
		width += find_glyph(c, style, character).advance
	}
	return width / c.scale
}

// Centers the text vertically in r by its capital letters, which is what looks centered.
// Doesn't clip or wrap: text that doesn't fit runs over the edge.
draw_text :: proc(c: ^Context, r: Rect, style: Text_Style, color: Color, text: string, align: Align = .Left) {
	x := r.min.x
	switch align {
	case .Left:
	case .Center:
		x = rect_center(r).x - text_width(c, style, text) / 2
	case .Right:
		x = r.max.x - text_width(c, style, text)
	}

	// Glyphs land on whole pixels, or the bitmaps would blur.
	pen := x * c.scale
	baseline := math.round(rect_center(r).y * c.scale + c.styles[style].cap_height / 2)
	for character in text {
		glyph := find_glyph(c, style, character)
		size := rect_size(glyph.src)
		if size.x > 0 {
			top_left := Vec2{math.round(pen) + glyph.offset.x, baseline + glyph.offset.y}
			push_instance(
				c,
				{
					dst = {top_left / c.scale, (top_left + size) / c.scale},
					src = glyph.src,
					colors = {color, color, color, color},
					fill = .Glyph,
				},
			)
		}
		pen += glyph.advance
	}
}

@(private)
find_glyph :: proc(c: ^Context, style: Text_Style, character: rune) -> Glyph {
	if character >= FirstAscii && character <= LastAscii {
		return c.styles[style].glyphs[character - FirstAscii]
	}
	key := Glyph_Key{style, character}
	if glyph, found := c.other_glyphs[key]; found {
		return glyph
	}
	if stbtt.FindGlyphIndex(&c.fonts[style_fonts[style].font], character) == 0 {
		key.character = MissingGlyph
		if glyph, found := c.other_glyphs[key]; found {
			return glyph
		}
	}

	baked: bool
	glyph: Glyph
	if len(c.other_glyphs) < MaxOtherGlyphs {
		glyph, baked = bake_glyph(c, style, key.character)
	}
	if !baked {
		return c.styles[style].glyphs['?' - FirstAscii]
	}
	c.other_glyphs[key] = glyph
	c.atlas_version += 1
	return glyph
}

// Fills c.styles and c.atlas for c.scale.
@(private)
bake_text :: proc(c: ^Context) {
	for &texel in c.atlas {
		texel = 0
	}
	c.atlas_next = {1, 1}
	c.atlas_row = 0
	clear(&c.other_glyphs)

	for style in Text_Style {
		baked := &c.styles[style]
		font := &c.fonts[style_fonts[style].font]
		cap_x0, cap_y0, cap_x1, cap_y1: i32
		stbtt.GetCodepointBox(font, 'H', &cap_x0, &cap_y0, &cap_x1, &cap_y1)
		baked.cap_height = f32(cap_y1) * stbtt.ScaleForMappingEmToPixels(font, style_fonts[style].size * c.scale)

		for i in 0 ..< AsciiCount {
			ok: bool
			baked.glyphs[i], ok = bake_glyph(c, style, FirstAscii + rune(i))
			// Only a much higher display scale or many more styles gets here. In a release build
			// the rest of the glyphs stay empty: missing text, not a crash.
			assert(ok, "glyph atlas is full: raise AtlasSize")
		}
		make_digits_same_width(baked)
	}
	c.atlas_version += 1
}

// Rasterizes one glyph into the next free place of the atlas, which fills left to right in
// rows. Returns false when there is no place left.
@(private)
bake_glyph :: proc(c: ^Context, style: Text_Style, character: rune) -> (glyph: Glyph, ok: bool) {
	font := &c.fonts[style_fonts[style].font]
	scale := stbtt.ScaleForMappingEmToPixels(font, style_fonts[style].size * c.scale)
	advance, left_bearing: i32
	stbtt.GetCodepointHMetrics(font, character, &advance, &left_bearing)
	x0, y0, x1, y1: i32
	stbtt.GetCodepointBitmapBox(font, character, scale, scale, &x0, &y0, &x1, &y1)
	width, height := x1 - x0, y1 - y0

	// One empty texel around each glyph, so neighbors never bleed into each other.
	if c.atlas_next.x + width + 1 > AtlasSize {
		c.atlas_next = {1, c.atlas_next.y + c.atlas_row + 1}
		c.atlas_row = 0
	}
	x, y := c.atlas_next.x, c.atlas_next.y
	if y + height + 1 > AtlasSize {
		return {}, false
	}
	if width > 0 && height > 0 {
		texels := &c.atlas[y * AtlasSize + x]
		stbtt.MakeCodepointBitmap(font, texels, width, height, AtlasSize, scale, scale, character)
	}
	c.atlas_next.x += width + 1
	c.atlas_row = max(c.atlas_row, height)

	glyph = {
		src     = {{f32(x), f32(y)}, {f32(x + width), f32(y + height)}},
		offset  = {f32(x0), f32(y0)},
		advance = f32(advance) * scale,
	}
	return glyph, true
}

// Inter's digits have different widths, so a running timecode would shake. Give every
// digit the width of the widest and center it there.
@(private)
make_digits_same_width :: proc(baked: ^Baked_Style) {
	digits := baked.glyphs['0' - FirstAscii:'9' - FirstAscii + 1]
	widest: f32
	for digit in digits {
		widest = max(widest, digit.advance)
	}
	for &digit in digits {
		digit.offset.x += math.round((widest - digit.advance) / 2)
		digit.advance = widest
	}
}
