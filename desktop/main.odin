package main

import "../core/ui"
import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:log"
import "core:math"
import "core:mem"
import vmem "core:mem/virtual"
import "core:os"
import "core:strings"
import sdl "ext:odin-sdl3"

WindowAppName :: "vdbg"
WindowWidth :: 1440
WindowHeight :: 900

// Longest step an update sees, in seconds. After a sleep, the real elapsed time would
// make the first animated frame jump.
MaxFrameTime :: 1.0 / 30.0

// More than a person types in one frame. An input method can commit a longer text at once,
// and the rest of that is lost.
MaxKeyPresses :: 256

Platform :: struct {
	clock_freq:     f64,
	gpu_renderer:   GPU_Renderer,
	app:            App_State,
	app_input:      App_Input,
	keys:           [dynamic; MaxKeyPresses]ui.Key_Press,
	stats:          Run_Stats,
	started_at:     u64,
	last_update_at: u64, // when the app last ran; dt is measured from here
	cursors:        [ui.Cursor]^sdl.Cursor,
	cursor:         ui.Cursor,
}

platform: Platform

main :: proc() {
	platform_close_started_at: u64
	// First: names the main thread before any zone. The Tracy client itself starts at load.
	trace_init()
	platform_init_at := time_now()

	defer {
		// too lazy to come up with somehting better, but good enough for now.
		platform_close_ended_at := time_now()
		lifecycle_record(.Platform_Teardown, platform_close_started_at, platform_close_ended_at)
		print_run_report(&platform.stats)

		// No log.destroy_console_logger: the logger lives in the permanent
		// arena, which cannot free it individually; process exit releases the
		// arena.
	}
	vd_hello()

	platform.clock_freq = f64(sdl.GetPerformanceFrequency())

	// App memory — growable virtual memory arenas
	// Initial block sizes are our best guess. If they grow, we log it so we can tune.
	// todo - we need a permanet for the app memory and one for the platform,
	//  do this when we get to hot reloading
	//	main_started_at := time_now()
	permanent_arena: vmem.Arena
	if vmem.arena_init_growing(&permanent_arena, 64 * mem.Megabyte) != nil {
		panic("Failed to init permanent arena")
	}
	permanent_allocator := vmem.arena_allocator(&permanent_arena)

	scratch_arena: vmem.Arena
	if vmem.arena_init_growing(&scratch_arena, 16 * mem.Megabyte) != nil {
		panic("Failed to init scratch arena")
	}
	scratch_allocator := vmem.arena_allocator(&scratch_arena)

	// Own all temp memory — tprintf and friends go through our scratch arena
	// Tracy Memory view: each arena is a named pool (unwrapped when Tracy is off).
	tracked_permanent, tracked_scratch: Tracked_Arena
	context.allocator = tracked_arena_allocator(&tracked_permanent, permanent_allocator, "permanent")
	context.temp_allocator = tracked_arena_allocator(&tracked_scratch, scratch_allocator, "scratch")

	context.logger = log.create_console_logger()

	// Track arena usage, and growth so we can tune initial sizes
	arena_stats_init(&platform.stats.permanent_arena, &permanent_arena)
	arena_stats_init(&platform.stats.scratch_arena, &scratch_arena)


	run_info_capture_backend(&platform.stats.info)
	log.infof("Permanent arena: %s reserved", format_bytes(permanent_arena.total_reserved))
	log.infof("Scratch arena: %s reserved", format_bytes(scratch_arena.total_reserved))

	// Init SDL
	_ctx := context
	sdl.SetLogPriorities(.VERBOSE when ODIN_DEBUG else .INFO)
	sdl.SetLogOutputFunction(sdl_log_output_proc, &_ctx)
	// Trackpad scrolling runs on for a moment after the fingers lift, as in other Mac apps. SDL
	// turns that off unless asked, and only looks at this once, in Init.
	if !sdl.SetHint(sdl.HINT_MAC_SCROLL_MOMENTUM, "1") {
		log_sdl_warn("trackpad scrolling will have no momentum")
	}
	if !sdl.Init({.VIDEO, .AUDIO}) {
		log_sdl_fatal("failed to init SDL")
	}

	platform.stats.info.sdl_version = sdl.GetVersion()
	platform.stats.info.sdl_revision = string(sdl.GetRevision())

	defer sdl.Quit()

	// init renderer and all assets needed, then clear the temp allocator to
	// let the app start fresh.
	temp_scratch_arena := vmem.arena_temp_begin(&scratch_arena)

	init_renderer()
	defer deinit_renderer()
	platform.cursors = {
		.Arrow    = sdl.CreateSystemCursor(.DEFAULT),
		.Hand     = sdl.CreateSystemCursor(.POINTER),
		.Text     = sdl.CreateSystemCursor(.TEXT),
		.Resize_X = sdl.CreateSystemCursor(.EW_RESIZE),
		.Resize_Y = sdl.CreateSystemCursor(.NS_RESIZE),
	}

	// clear the temp arena so we can start the app loop fresh; sample its use first
	arena_stats_sample(&platform.stats.scratch_arena, &scratch_arena, 0)
	vmem.arena_temp_end(temp_scratch_arena)
	vmem.arena_check_temp(&scratch_arena)

	platform_init_ended_at := time_now()
	lifecycle_record(.Platform_Startup, platform_init_at, platform_init_ended_at)

	// Main loop and Frame timing
	// todo(hector) - make these timings be scope based as well, like niice
	app_init(&platform.app)
	defer player_close(&platform.app.player)
	if len(os.args) > 1 {
		player_open(&platform.app.player, os.args[1])
	}

	if !sdl.AddEventWatch(live_resize_watch, &_ctx) {
		log_sdl_warn("the window will not redraw during a live resize")
	}

	app_init_ended_at := time_now()
	lifecycle_record(.App_Setup, platform_init_ended_at, app_init_ended_at)
	platform.stats.loop_started_at = app_init_ended_at

	platform.started_at = app_init_ended_at
	platform.last_update_at = app_init_ended_at
	app_running, global_pause := true, false

	// The loop sleeps until there is input or the app asked to be woken.
	wake_after: Maybe(f64)
	animating := true // the first frame has nothing to wait for
	for app_running {
		if !animating {
			stage_scope(.Wait)
			wait_for_event(wake_after)
		}

		// Measure frame time. Stages (see trace.odin) feed the run report and Tracy.
		now := time_now()
		frame_num := frame_begin(now, platform.last_update_at, animating)

		// Process input events
		input := stage_begin(.Input)
		reset_app_input(&platform.app_input)
		clear(&platform.keys)
		// A frame has one mouse position, so it ends at a button. Otherwise a press followed by
		// a quick move would land where the mouse is now, and not where it was pressed.
		saw_button := false
		event: sdl.Event
		for !saw_button && sdl.PollEvent(&event) {
			#partial switch event.type {
			case .QUIT:
				app_running = false
			case .WINDOW_FOCUS_LOST:
				// todo
				log.infof("window has lost focus")
			case .WINDOW_MINIMIZED:
				// todo
				log.infof("window has been minimized")
			case .WINDOW_OCCLUDED:
				// todo
				log.infof("window has been occluded")
			case .TEXT_INPUT:
				// Command+C is a shortcut, not the letter c.
				if .Shortcut not_in ui_modifiers(sdl.GetModState()) {
					for character in string(event.text.text) {
						append(&platform.keys, ui.Key_Press{character = character})
					}
				}
			case .KEY_DOWN, .KEY_UP:
				// todo: contexts + raw key array (see input_system_spec.md)
				is_down := event.type == .KEY_DOWN
				if is_down {
					if key, ok := ui_key(event.key.key); ok {
						press := ui.Key_Press {
							key       = key,
							modifiers = ui_modifiers(event.key.mod),
						}
						append(&platform.keys, press)
					}
				}
				// The keys below are plain letters, so they only work while no widget has the keyboard.
				is_free := platform.app.ui.focus == 0
				for btn in InputAction {
					if event.key.scancode != key_bindings[btn] || (is_down && !is_free) {
						continue
					}
					if !event.key.repeat {
						update_button(&platform.app_input.buttons[btn], is_down)
					} else if btn in RepeatingActions {
						platform.app_input.buttons[btn].half_transitions += 2
					}
				}
			case .MOUSE_WHEEL:
				// The system has already applied its natural scrolling setting.
				platform.app_input.mouse_scroll_delta += event.wheel.y
				platform.app_input.mouse_pan_delta += event.wheel.x

			case .MOUSE_MOTION:
				platform.app_input.mouse_position_delta.x += event.motion.xrel
				platform.app_input.mouse_position_delta.y += event.motion.yrel
				platform.app_input.mouse_position = {event.motion.x, event.motion.y}

			case .MOUSE_BUTTON_DOWN, .MOUSE_BUTTON_UP:
				saw_button = true
				is_down := event.type == .MOUSE_BUTTON_DOWN
				if event.button.button == sdl.BUTTON_LEFT {
					update_button(&platform.app_input.mouse_left, is_down)
					platform.app_input.mouse_clicks = int(event.button.clicks)
				}
				if event.button.button == sdl.BUTTON_RIGHT do update_button(&platform.app_input.mouse_right, is_down)

			case .DROP_FILE:
				player_open(&platform.app.player, string(event.drop.data))

			case .WINDOW_MOUSE_LEAVE:
				// Nothing is under the pointer any more.
				platform.app_input.mouse_position = {-1000, -1000}
			}
		}
		platform.app_input.keys = platform.keys[:]
		stage_end(input)

		if button_is_pressed(platform.app_input.buttons[.GlobalGamePause]) {
			global_pause = !global_pause
			// The player runs on threads of its own, which would play on.
			platform.app.player.playing = false
		}

		// App update
		previous_debug_mode := platform.app.debug_mode
		previous_vsync_mode := platform.app.vsync
		// Nobody can see a hidden window, and acquiring its next frame can block for a second
		// (Metal has no drawable to give). Sleep instead: SDL sends WINDOW_EXPOSED when it is
		// back. A paused app also just sleeps, and keeps what it last drew.
		wake_after = nil
		presented := false
		if global_pause {
			platform.stats.paused_frames += 1
		} else if renderer_window_is_visible() {
			wake_after, presented = update_and_present(&platform.app_input)
		}
		if !presented {
			platform.stats.skipped_frames += 1
		}

		if global_pause && is_key_pressed(&platform.app_input, .Cancel) {
			app_running = false
		}

		if platform.app.debug_mode != previous_debug_mode {
			assert(
				sdl.SetWindowRelativeMouseMode(platform.gpu_renderer.window, platform.app.debug_mode),
				"failed to set relative mouse mode",
			)
			log.infof("Debug camera %s", platform.app.debug_mode ? "ON" : "OFF")
		}

		if platform.app.vsync != previous_vsync_mode {
			renderer_enable_vsync(platform.app.vsync)
			log.infof("VSync: %s", platform.app.vsync ? "ON" : "OFF")
		}
		if platform.app.quit_app {
			app_running = false
		}

		// Presenting every frame is what paces the loop while it animates. If a present
		// failed, sleep until something happens rather than spin.
		next_wake, has_deadline := wake_after.?
		animating = presented && has_deadline && next_wake <= 0

		// Sample arenas before the scratch reset. Growth means our initial sizes were too small.
		permanent_reserved := platform.stats.permanent_arena.reserved
		if arena_stats_sample(&platform.stats.permanent_arena, &permanent_arena, frame_num) {
			log.warnf(
				"Permanent arena grew: %s -> %s",
				format_bytes(permanent_reserved),
				format_bytes(permanent_arena.total_reserved),
			)
		}

		scratch_reserved := platform.stats.scratch_arena.reserved
		if arena_stats_sample(&platform.stats.scratch_arena, &scratch_arena, frame_num) {
			log.warnf(
				"Scratch arena grew: %s -> %s",
				format_bytes(scratch_reserved),
				format_bytes(scratch_arena.total_reserved),
			)
		}

		trace_plot_bytes("permanent_used", permanent_arena.total_used)
		trace_plot_bytes("scratch_used", scratch_arena.total_used)

		// Wipe scratch — everything allocated this frame is gone
		free_all(context.temp_allocator)
	}
	platform.stats.loop_ended_at = time_now()
	run_info_capture_clip(&platform.stats.info, &platform.app.player)
	run_info_capture_display(&platform.stats.info, platform.gpu_renderer.window, platform.gpu_renderer.device)
	platform_close_started_at = time_now()
}

// Runs the app once and puts the result on screen. Called by the loop, and by
// live_resize_watch while the loop is stuck.
update_and_present :: proc(input: ^App_Input) -> (wake_after: Maybe(f64), presented: bool) {
	now := time_now()
	dt := min(elapsed_from(platform.last_update_at, now), MaxFrameTime)
	platform.last_update_at = now
	input.time = elapsed_from(platform.started_at, now)
	input.modifiers = ui_modifiers(sdl.GetModState())
	input.window_focused = .INPUT_FOCUS in sdl.GetWindowFlags(platform.gpu_renderer.window)

	frame: ui.Frame
	{
		stage_scope(.App_Update)
		window_size, window_scale := renderer_window_size()
		frame = app_update_and_render(&platform.app, input, dt, window_size, window_scale)
	}
	set_text_input(platform.app.ui.next_focus != 0)
	if frame.cursor != platform.cursor {
		platform.cursor = frame.cursor
		_ = sdl.SetCursor(platform.cursors[frame.cursor])
	}
	presented = renderer_present_frame(&platform.app.player, frame)
	return frame.wake_after, presented
}

// SDL only reports typed text while this is on, and then an input method can take the keys for
// itself. So it is off while no widget has the keyboard and keys are only shortcuts.
set_text_input :: proc(on: bool) {
	window := platform.gpu_renderer.window
	if on == sdl.TextInputActive(window) {
		return
	}
	ok := sdl.StartTextInput(window) if on else sdl.StopTextInput(window)
	if !ok {
		log_sdl_warn("failed to turn text input on or off")
	}
}

// Blocks until an event is queued or wake_after seconds pass; nil waits for an event
// only. The event stays in the queue for the input stage.
wait_for_event :: proc(wake_after: Maybe(f64)) {
	seconds, has_deadline := wake_after.?
	if !has_deadline {
		if !sdl.WaitEvent(nil) {
			log_sdl_fatal("failed to wait for events")
		}
		return
	}
	// Round up: waking a fraction of a millisecond early would only wait again.
	milliseconds := i32(math.ceil(seconds * 1000))
	// False means the deadline passed, which is a reason to wake like any other.
	_ = sdl.WaitEventTimeout(nil, milliseconds)
}

// macOS runs its own event loop while the user drags a window edge, so ours is stuck
// inside an SDL call until they let go. SDL sends this expose from inside that loop, on
// the main thread, about 60 times a second. Without this the last frame stretches and
// playback stops.
live_resize_watch :: proc "c" (userdata: rawptr, event: ^sdl.Event) -> bool {
	is_live_resize := event.type == .WINDOW_EXPOSED && event.window.data1 == 1
	if is_live_resize {
		context = (cast(^runtime.Context)userdata)^
		trace_scope("live_resize")
		// The app must not see this frame's clicks and keys twice, so give it a copy without them.
		quiet_input := platform.app_input
		reset_app_input(&quiet_input)
		platform.stats.in_live_resize = true
		update_and_present(&quiet_input)
		platform.stats.in_live_resize = false
		platform.stats.live_resize_frames += 1
		// The loop resets scratch once per iteration, and a long drag is one iteration.
		free_all(context.temp_allocator)
	}
	return true
}

// Makes the loop run once, from any thread. The event itself means nothing.
wake_main_loop :: proc() {
	event: sdl.Event
	event.type = .USER
	if !sdl.PushEvent(&event) {
		log_sdl_warn("failed to wake the main loop")
	}
}

clipboard_set :: proc(text: string) {
	text_c := strings.clone_to_cstring(text, context.temp_allocator)
	if !sdl.SetClipboardText(text_c) {
		log_sdl_warn("failed to copy to the clipboard")
	}
}

time_now :: proc() -> u64 {
	return u64(sdl.GetPerformanceCounter())
}

elapsed_ms :: proc(start: u64) -> f64 {
	return elapsed(start) * 1000.0
}

elapsed_from_ms :: proc(start, end: u64) -> f64 {
	return elapsed_from(start, end) * 1000.0
}

elapsed :: proc(start: u64) -> f64 {
	return f64(sdl.GetPerformanceCounter() - start) / platform.clock_freq
}

elapsed_from :: proc(start, end: u64) -> f64 {
	return f64(end - start) / platform.clock_freq
}

format_bytes :: proc(bytes: uint) -> string {
	GB :: 1024 * 1024 * 1024
	MB :: 1024 * 1024
	KB :: 1024
	if bytes >= GB {
		return fmt.tprintf("%.2f GB", f64(bytes) / f64(GB))
	} else if bytes >= MB {
		return fmt.tprintf("%.2f MB", f64(bytes) / f64(MB))
	} else if bytes >= KB {
		return fmt.tprintf("%.2f KB", f64(bytes) / f64(KB))
	}
	return fmt.tprintf("%v B", bytes)
}

log_sdl_warn :: proc(msg: string, location := #caller_location) {
	log.warnf("%s: %s", msg, sdl.GetError(), location = location)
}

log_sdl_error :: proc(msg: string, location := #caller_location) {
	log.errorf("%s: %s", msg, sdl.GetError(), location = location)
}

log_sdl_fatal :: proc(msg: string, location := #caller_location) -> ! {
	log.fatalf("%s: %s", msg, sdl.GetError(), location = location)
	when ODIN_DEBUG {
		intrinsics.debug_trap()
	}
	panic("fatal error encountered", loc = location)
}

sdl_log_output_proc :: proc "c" (
	userdata: rawptr,
	category: sdl.LogCategory,
	priority: sdl.LogPriority,
	message: cstring,
) {
	context = (cast(^runtime.Context)userdata)^
	log.debugf("SDL {} [{}]: {}", category, priority, message)
}
