package ui

import "core:math"
import stbtt "vendor:stb/truetype"

// Text is baked: at startup, and when the window moves to a display with another scale,
// every glyph below is rasterized for every style into one atlas. Drawing a string is
// then one table lookup and one rect per character. No shaping, kerning, or glyphs
// outside this list; a missing character draws as '?'.

FirstAscii :: ' '
LastAscii :: '~'
AsciiCount :: int(LastAscii) - int(FirstAscii) + 1
ExtraGlyphs :: [?]rune{'·', '×', '±', 'µ', '–', '—', '−', '…', '→', '▶', '◀', '◆'}
GlyphCount :: AsciiCount + len(ExtraGlyphs)

AtlasSize :: 1024

// A font at a size. Text in the app picks one of these, never a raw size, which is what
// keeps a screen consistent.
Text_Style :: enum {
	Caption, // axis labels, hints
	Body,
	Strong, // section headers, buttons
	Title,
	Icon,
}

Style_Font :: struct {
	font: Font,
	size: f32, // logical units per em
}

Font :: enum {
	Regular,
	Semibold,
}

style_fonts := [Text_Style]Style_Font {
	.Caption = {.Regular, 10},
	.Body    = {.Regular, 12},
	.Strong  = {.Semibold, 12},
	.Title   = {.Semibold, 13},
	.Icon    = {.Regular, 16},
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

Baked_Style :: struct {
	glyphs:     [GlyphCount]Glyph,
	cap_height: f32, // pixels
}

text_width :: proc(c: ^Context, style: Text_Style, text: string) -> f32 {
	width: f32
	for character in text {
		width += c.styles[style].glyphs[glyph_index(character)].advance
	}
	return width / c.scale
}

// Centers the text vertically in r by its capital letters, which is what looks centered.
// Doesn't clip or wrap: text that doesn't fit runs over the edge.
draw_text :: proc(c: ^Context, r: Rect, style: Text_Style, color: Color, text: string, align: Align = .Left) {
	baked := &c.styles[style]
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
	baseline := math.round(rect_center(r).y * c.scale + baked.cap_height / 2)
	for character in text {
		glyph := baked.glyphs[glyph_index(character)]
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
glyph_index :: proc(character: rune) -> int {
	if character >= FirstAscii && character <= LastAscii {
		return int(character - FirstAscii)
	}
	extra_glyphs := ExtraGlyphs
	for extra, i in extra_glyphs {
		if extra == character {
			return AsciiCount + i
		}
	}
	return int('?' - FirstAscii)
}

@(private)
glyph_character :: proc(index: int) -> rune {
	if index < AsciiCount {
		return FirstAscii + rune(index)
	}
	extra_glyphs := ExtraGlyphs
	return extra_glyphs[index - AsciiCount]
}

// Fills c.styles and c.atlas for c.scale. Glyphs are packed left to right in rows.
@(private)
bake_text :: proc(c: ^Context) {
	for &texel in c.atlas {
		texel = 0
	}
	// One empty texel around each glyph, so neighbors never bleed into each other.
	x, y, row_height: i32 = 1, 1, 0

	for style in Text_Style {
		baked := &c.styles[style]
		font := &c.fonts[style_fonts[style].font]
		scale := stbtt.ScaleForMappingEmToPixels(font, style_fonts[style].size * c.scale)

		cap_x0, cap_y0, cap_x1, cap_y1: i32
		stbtt.GetCodepointBox(font, 'H', &cap_x0, &cap_y0, &cap_x1, &cap_y1)
		baked.cap_height = f32(cap_y1) * scale

		for i in 0 ..< GlyphCount {
			character := glyph_character(i)
			advance, left_bearing: i32
			stbtt.GetCodepointHMetrics(font, character, &advance, &left_bearing)
			x0, y0, x1, y1: i32
			stbtt.GetCodepointBitmapBox(font, character, scale, scale, &x0, &y0, &x1, &y1)
			width, height := x1 - x0, y1 - y0

			if x + width + 1 > AtlasSize {
				x = 1
				y += row_height + 1
				row_height = 0
			}
			if y + height + 1 > AtlasSize {
				// Only a much higher display scale or many more styles gets here. The rest of
				// the glyphs stay empty: missing text, not a crash.
				assert(false, "glyph atlas is full: raise AtlasSize")
				return
			}
			if width > 0 && height > 0 {
				texels := &c.atlas[y * AtlasSize + x]
				stbtt.MakeCodepointBitmap(font, texels, width, height, AtlasSize, scale, scale, character)
			}
			baked.glyphs[i] = {
				src     = {{f32(x), f32(y)}, {f32(x + width), f32(y + height)}},
				offset  = {f32(x0), f32(y0)},
				advance = f32(advance) * scale,
			}
			x += width + 1
			row_height = max(row_height, height)
		}
		make_digits_same_width(baked)
	}
	c.atlas_version += 1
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
