package ui

// Every color a component uses. An app changes the look by changing these, not by
// passing colors to components.
Theme :: struct {
	background:     Color, // behind the panels
	panel:          Color,
	control:        Color, // buttons and tracks at rest
	control_hot:    Color, // under the mouse
	control_held:   Color,
	knob:           Color,
	separator:      Color,
	scroll_bar:     Color,
	scroll_bar_hot: Color,
	scroll_track:   Color,
	shadow:         Color,
	text:           Color,
	text_dim:       Color, // labels
	text_faint:     Color, // hints, axis labels
	accent:         Color,
}

DarkTheme :: Theme {
	background     = {18, 18, 20, 255},
	panel          = {28, 28, 31, 255},
	control        = {52, 53, 58, 255},
	control_hot    = {66, 67, 73, 255},
	control_held   = {40, 41, 45, 255},
	knob           = {240, 240, 243, 255},
	separator      = {255, 255, 255, 20},
	scroll_bar     = {255, 255, 255, 40},
	scroll_bar_hot = {255, 255, 255, 90},
	scroll_track   = {255, 255, 255, 12},
	shadow         = {0, 0, 0, 110},
	text           = {232, 232, 236, 255},
	text_dim       = {160, 161, 168, 255},
	text_faint     = {110, 111, 118, 255},
	accent         = {10, 132, 255, 255},
}
