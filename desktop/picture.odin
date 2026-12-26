package main

import "core:slice"

// Measures the decoded picture for the scopes. Runs on the video thread.

HistogramBins :: 64
WaveformWidth :: 320
WaveformHeight :: 128

Scopes :: struct {
	histogram: [3][HistogramBins]f32, // R, G, B; the tallest bin is 1
	waveform:  []u32, // RGBA, WaveformWidth×WaveformHeight; brighter where more pixels share a level
}

// BT.709 weights in 1/256ths. 0..255.
luma :: proc(pixel: u32) -> u32 {
	r := pixel & 255
	g := pixel >> 8 & 255
	b := pixel >> 16 & 255
	return (r * 54 + g * 183 + b * 19) >> 8
}

scopes_measure :: proc(scopes: ^Scopes, pixels: []u32, width, height: int) {
	// Two samples per waveform column are plenty, however large the picture is.
	step := max(width / (2 * WaveformWidth), 1)
	bins: [3][HistogramBins]u32
	// Counts pixels first, and turns into colors at the end.
	levels := scopes.waveform
	slice.zero(levels)
	for y := 0; y < height; y += step {
		row := pixels[y * width:][:width]
		for x := 0; x < width; x += step {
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
	// A level that holds a thirtieth of its column is as bright as it gets.
	column_samples := u32(max((height / step) * (width / step) / WaveformWidth, 1))
	for &level in levels {
		brightness := min(level * 30 * 255 / column_samples, 255)
		level = 0x00c8f0b4 | brightness << 24
	}
}
