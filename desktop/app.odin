package main

// math and other stuff
Vec4 :: [4]f32
Vec3 :: [3]f32
Vec2 :: [2]f32

Vec4i :: [4]i32
Vec3i :: [3]i32
Vec2i :: [2]i32

Color :: Vec4

ColorYellow :: Color{1, 1, 0, 1}
ColorCyan :: Color{0, 1, 1, 1}

App_State :: struct {
	// settings
	vsync:      bool,
	quit_app:   bool,

	// debug
	debug_mode: bool,

	// Stand-in for a video until decoding exists: a bar sweeps across a solid frame
	// while playing, so the loop has something to animate and something to stop.
	playing:    bool,
	pixels:     []byte, // RGBA, WindowWidth×WindowHeight
	bar_x:      f64,
}

BarWidth :: 40
BarSpeed :: 320 // pixels per second

TestFrameColor :: [4]u8{255, 100, 68, 255}
TestBarColor :: [4]u8{255, 214, 170, 255}

App_Input :: struct {
	buttons:              [InputAction]Button_State,

	// Mouse
	// Accumulated per-frame
	mouse_scroll_delta:   f32,
	mouse_position:       Vec2,
	mouse_position_delta: Vec2,
	mouse_left:           Button_State,
	mouse_right:          Button_State,
}

app_init :: proc(app: ^App_State) {
	app.pixels = make([]byte, WindowWidth * WindowHeight * 4)
	fill_columns(app.pixels, 0, WindowWidth, TestFrameColor)
	fill_columns(app.pixels, 0, BarWidth, TestBarColor)
}

// frame_changed: app.pixels are new and need uploading.
// wake_after: seconds until the next update if no input arrives first. 0 asks for the
// next display frame, nil sleeps until there is input.
app_update_and_render :: proc(
	app: ^App_State,
	app_input: ^App_Input,
	dt: f64,
	window_width, window_height: u32,
) -> (
	frame_changed: bool,
	wake_after: Maybe(f64),
) {
	if is_key_pressed(app_input, .ActionA) {
		app.playing = !app.playing
	}
	if !app.playing {
		return false, nil
	}

	old_x := int(app.bar_x)
	app.bar_x += BarSpeed * dt
	if app.bar_x > WindowWidth - BarWidth {
		app.bar_x = 0
	}
	new_x := int(app.bar_x)
	fill_columns(app.pixels, old_x, old_x + BarWidth, TestFrameColor)
	fill_columns(app.pixels, new_x, new_x + BarWidth, TestBarColor)
	return true, 0
}

fill_columns :: proc(pixels: []byte, first, end: int, color: [4]u8) {
	for row in 0 ..< WindowHeight {
		for col in first ..< end {
			i := (row * WindowWidth + col) * 4
			pixels[i + 0] = color.r
			pixels[i + 1] = color.g
			pixels[i + 2] = color.b
			pixels[i + 3] = color.a
		}
	}
}
