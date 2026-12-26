package main

import "../core/ui"
import sdl "ext:odin-sdl3"

Button_State :: struct {
	ended_down:       bool, // is the key held right now?
	half_transitions: i32, // how many times did it change state THIS frame?
}

InputAction :: enum {
	MoveUp,
	MoveDown,
	MoveLeft,
	MoveRight,
	ActionA,
	ActionB,
	Cancel,
	DebugToggle,
	DebugToggleVsync,
	CamFlyUp,
	CamFlyDown,
	GlobalGamePause,
	StepBackward,
	StepForward,
	ToggleHud,
	ToggleInspector,
	ToggleScopes,
	ToggleTimeline,
	VolumeUp,
	VolumeDown,
	ToggleMute,
}

// Holding one of these keys presses it again and again.
RepeatingActions :: bit_set[InputAction]{.StepBackward, .StepForward, .VolumeUp, .VolumeDown}


is_key_down :: proc(i: ^App_Input, a: InputAction) -> bool {
	return button_is_down(i.buttons[a])
}

is_key_pressed :: proc(i: ^App_Input, a: InputAction) -> bool {
	return button_is_pressed(i.buttons[a])
}

is_key_released :: proc(i: ^App_Input, a: InputAction) -> bool {
	return button_is_released(i.buttons[a])
}

button_is_pressed :: proc(b: Button_State) -> bool {
	return b.half_transitions > 1 || (b.half_transitions == 1 && b.ended_down)
}

button_is_released :: proc(b: Button_State) -> bool {
	return b.half_transitions > 1 || (b.half_transitions == 1 && !b.ended_down)
}

button_is_down :: proc(b: Button_State) -> bool {
	return b.ended_down
}

// todo - move all below to platform layer later...

key_bindings := [InputAction]sdl.Scancode {
	.MoveUp           = .W,
	.MoveDown         = .S,
	.MoveLeft         = .A,
	.MoveRight        = .D,
	.ActionA          = .SPACE,
	.ActionB          = .E,
	.Cancel           = .ESCAPE,

	// debug, editor, etc related
	.DebugToggle      = .F1,
	.DebugToggleVsync = .V,
	.CamFlyUp         = .E,
	.CamFlyDown       = .Q,
	.GlobalGamePause  = .P,

	// player; ActionA plays and pauses, Cancel unpins the selected frame
	.StepBackward     = .LEFT,
	.StepForward      = .RIGHT,
	.ToggleHud        = .H,
	.ToggleInspector  = ._1,
	.ToggleScopes     = ._2,
	.ToggleTimeline   = ._3,
	.VolumeUp         = .UP,
	.VolumeDown       = .DOWN,
	.ToggleMute       = .M,
}

// Returns false for a key the UI does nothing with.
ui_key :: proc(keycode: sdl.Keycode) -> (key: ui.Key, ok: bool) {
	switch keycode {
	case sdl.K_LEFT:
		return .Left, true
	case sdl.K_RIGHT:
		return .Right, true
	case sdl.K_UP:
		return .Up, true
	case sdl.K_DOWN:
		return .Down, true
	case sdl.K_HOME:
		return .Home, true
	case sdl.K_END:
		return .End, true
	case sdl.K_PAGEUP:
		return .Page_Up, true
	case sdl.K_PAGEDOWN:
		return .Page_Down, true
	case sdl.K_BACKSPACE:
		return .Backspace, true
	case sdl.K_DELETE:
		return .Delete, true
	case sdl.K_RETURN, sdl.K_KP_ENTER:
		return .Enter, true
	case sdl.K_TAB:
		return .Tab, true
	case sdl.K_ESCAPE:
		return .Escape, true
	case sdl.K_A:
		return .A, true
	case sdl.K_C:
		return .C, true
	case sdl.K_V:
		return .V, true
	case sdl.K_X:
		return .X, true
	case sdl.K_Y:
		return .Y, true
	case sdl.K_Z:
		return .Z, true
	}
	return .Character, false
}

ui_modifiers :: proc(mod: sdl.Keymod) -> bit_set[ui.Key_Modifier] {
	modifiers: bit_set[ui.Key_Modifier]
	if mod & sdl.KMOD_SHIFT != {} {
		modifiers += {.Shift}
	}
	when ODIN_OS == .Darwin {
		if mod & sdl.KMOD_GUI != {} {
			modifiers += {.Shortcut}
		}
		if mod & sdl.KMOD_ALT != {} {
			modifiers += {.Word}
		}
	} else {
		if mod & sdl.KMOD_CTRL != {} {
			modifiers += {.Shortcut, .Word}
		}
	}
	return modifiers
}

update_button :: proc(button: ^Button_State, is_down: bool) {
	if button.ended_down != is_down {
		button.ended_down = is_down
		button.half_transitions += 1
	}
}

reset_app_input :: proc(input: ^App_Input) {
	input.mouse_scroll_delta = 0
	input.mouse_pan_delta = 0
	input.mouse_position_delta = {}
	input.mouse_left.half_transitions = 0
	input.mouse_right.half_transitions = 0
	input.keys = nil

	for &b in input.buttons {
		b.half_transitions = 0
	}
}
