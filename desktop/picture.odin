package main

// Work on the decoded picture: what the scopes show, and the overlays that recolor it.
// This is real code running on whatever picture it is given.

HistogramBins :: 64
WaveformWidth :: 320
WaveformHeight :: 128

Scopes :: struct {
	histogram: [3][HistogramBins]f32, // R, G, B; the tallest bin is 1
	waveform:  []u32, // RGBA, WaveformWidth×WaveformHeight; brighter where more pixels share a level
}

Overlays :: struct {
	hud:         bool,
	false_color: bool,
	zebras:      bool,
}

// BT.709 weights in 1/256ths. 0..255.
luma :: proc(pixel: u32) -> u32 {
	r := pixel & 255
	g := pixel >> 8 & 255
	b := pixel >> 16 & 255
	return (r * 54 + g * 183 + b * 19) >> 8
}

scopes_measure :: proc(scopes: ^Scopes, pixels: []u32, width, height: int) {
	// Every third pixel both ways is plenty for a scope a few hundred pixels wide.
	Step :: 3
	bins: [3][HistogramBins]u32
	levels: [WaveformWidth * WaveformHeight]u16
	for y := 0; y < height; y += Step {
		row := pixels[y * width:][:width]
		for x := 0; x < width; x += Step {
			pixel := row[x]
			bins[0][(pixel & 255) * HistogramBins / 256] += 1
			bins[1][(pixel >> 8 & 255) * HistogramBins / 256] += 1
			bins[2][(pixel >> 16 & 255) * HistogramBins / 256] += 1
			column := x * WaveformWidth / width
			level := WaveformHeight - 1 - int(luma(pixel)) * WaveformHeight / 256
			levels[level * WaveformWidth + column] += 1
		}
	}

	tallest: u32 = 1
	for channel in bins {
		for count in channel {
			tallest = max(tallest, count)
		}
	}
	for channel, i in bins {
		for count, bin in channel {
			scopes.histogram[i][bin] = f32(count) / f32(tallest)
		}
	}
	for count, i in levels {
		brightness := min(u32(count) * 40, 255)
		scopes.waveform[i] = 0x00c8f0b4 | brightness << 24
	}
}

// Recolors the picture in place.
overlays_apply :: proc(overlays: Overlays, pixels: []u32, width: int, frame: int) {
	if !overlays.false_color && !overlays.zebras {
		return
	}
	ZebraLevel :: 224
	for &pixel, i in pixels {
		level := luma(pixel)
		if overlays.false_color {
			pixel = false_color(level)
		}
		if overlays.zebras && level >= ZebraLevel {
			// Diagonal stripes over anything close to clipping. They crawl with the frame
			// number, so they can't be mistaken for texture in the picture.
			x, y := i % width, i / width
			if (x + y + frame) / 6 % 2 == 0 {
				pixel = 0xff101010
			}
		}
	}
}

// Exposure at a glance: crushed blacks purple, middle grey green, near clipping yellow,
// clipped red. Everything in between stays grey.
false_color :: proc(level: u32) -> u32 {
	switch {
	case level < 14:
		return 0xffb0308c
	case level < 34:
		return 0xffc86428
	case level >= 104 && level < 122:
		return 0xff50b43c
	case level >= 244:
		return 0xff2828dc
	case level >= 224:
		return 0xff28d2f0
	}
	return level | level << 8 | level << 16 | 0xff000000
}
