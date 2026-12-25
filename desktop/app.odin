package main

import "../core/ui"
import "core:fmt"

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
	ui:         ui.Context,
	clicks:     int,
}

App_Input :: struct {
	buttons:              [InputAction]Button_State,

	// Mouse
	// Accumulated per-frame
	mouse_scroll_delta:   f32,
	mouse_pan_delta:      f32, // sideways scroll; positive moves right
	mouse_position:       Vec2,
	mouse_position_delta: Vec2,
	mouse_left:           Button_State,
	mouse_right:          Button_State,

	// Seconds since startup. Unlike dt it is never capped, so use it for deadlines.
	time:                 f64,
}

app_init :: proc(app: ^App_State) {
	regular_font := #load("fonts/Inter-Regular.otf")
	semibold_font := #load("fonts/Inter-SemiBold.otf")
	if ui.init(&app.ui, regular_font, semibold_font, ui.DarkTheme) != nil {
		panic("Failed to allocate the UI")
	}
}

// Advances the app and builds its screen. The frame's wake_after says when to call this
// again if no input arrives first: 0 for the next display frame, nil to sleep until input.
app_update_and_render :: proc(
	app: ^App_State,
	app_input: ^App_Input,
	dt: f64,
	window_size: Vec2,
	window_scale: f32,
) -> ui.Frame {
	ui_input := ui.Input {
		mouse         = app_input.mouse_position,
		mouse_down    = button_is_down(app_input.mouse_left),
		mouse_pressed = button_is_pressed(app_input.mouse_left),
		scroll        = {app_input.mouse_pan_delta, app_input.mouse_scroll_delta},
	}
	ui.begin(&app.ui, ui_input, window_size, window_scale, dt)
	hello_screen(app)
	return ui.end(&app.ui)
}

// Placeholder until there is a real screen.
hello_screen :: proc(app: ^App_State) {
	c := &app.ui
	screen := ui.Rect{{0, 0}, c.size}
	ui.draw_rect(c, screen, c.theme.background)
	area := ui.rect_centered(screen, {200, 60})
	ui.draw_text(c, ui.cut_top(&area, 32), .Body, c.theme.text, fmt.tprintf("%d clicks", app.clicks), .Center)
	if ui.button(c, ui.id("click"), area, "Click") {
		app.clicks += 1
	}
}
