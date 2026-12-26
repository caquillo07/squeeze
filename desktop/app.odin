package main

import "../core/index"
import "../core/ui"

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
	editor:     Editor,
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
	mouse_clicks:         int, // of the last left press: 2 for a double-click

	// Keyboard
	keys:                 []ui.Key_Press, // since the last frame, in order; from Platform.keys
	modifiers:            bit_set[ui.Key_Modifier], // held now
	window_focused:       bool,

	// Seconds since startup. Unlike dt it is never capped, so use it for deadlines.
	time:                 f64,
}

// folder is what the editor shows: an absolute path.
app_init :: proc(app: ^App_State, folder: string) {
	regular_font := #load("fonts/Inter-Regular.otf")
	semibold_font := #load("fonts/Inter-SemiBold.otf")
	mono_font := #load("fonts/JetBrainsMono-Medium.ttf")
	ui.style_fonts[.Body].size = 13
	ui.style_fonts[.Strong].size = 13
	if ui.init(&app.ui, regular_font, semibold_font, mono_font, EditorTheme) != nil {
		panic("Failed to allocate the UI")
	}
	editor_init(&app.editor, folder)
}

// The user closed the window, or asked to quit. Returns false when they should see something
// first. time is Input.time.
app_can_quit :: proc(app: ^App_State, time: f64) -> bool {
	return editor_can_quit(&app.editor, time)
}

app_close :: proc(app: ^App_State) {
	index.stop(&app.editor.symbols.code_index)
	text_search_stop(&app.editor.search.text)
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
		mouse              = app_input.mouse_position,
		mouse_down         = button_is_down(app_input.mouse_left),
		mouse_pressed      = button_is_pressed(app_input.mouse_left),
		mouse_clicks       = app_input.mouse_clicks,
		keys               = app_input.keys,
		modifiers          = app_input.modifiers,
		window_focused     = app_input.window_focused,
		scroll             = {app_input.mouse_pan_delta, app_input.mouse_scroll_delta},
		time               = app_input.time,
		scroll_bars_always = system_always_shows_scroll_bars(),
	}
	ui.begin(&app.ui, ui_input, window_size, window_scale, dt)
	editor_screen(&app.ui, &app.editor)
	return ui.end(&app.ui)
}
