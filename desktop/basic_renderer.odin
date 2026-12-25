package main

import log "core:log"
import strings "core:strings"
import sdl "ext:odin-sdl3"

Basic_Renderer :: struct {
	window:        ^sdl.Window,
	renderer:      ^sdl.Renderer,
	video_texture: ^sdl.Texture,
}

basic_renderer_init :: proc() {
	basic_renderer_init_at := time_now()
	basic_renderer := &platform.basic_renderer
	app_name := strings.unsafe_string_to_cstring(WindowAppName)
	sdl.CreateWindowAndRenderer(
		app_name,
		WindowWidth,
		WindowHeight,
		{.HIGH_PIXEL_DENSITY, .RESIZABLE},
		&basic_renderer.window,
		&basic_renderer.renderer,
	)
	// Present waits for the display, which paces the loop while something animates.
	if !sdl.SetRenderVSync(basic_renderer.renderer, 1) {
		log_sdl_warn("no vsync, animation will run unpaced")
	}
	// macOS can launch the window behind the terminal; bring it to the front.
	sdl.RaiseWindow(basic_renderer.window)

	log.infof("created window and basic renderer")
	log.infof("\tusing renderer backend: %s", sdl.GetRendererName(basic_renderer.renderer))
	log.infof("\twindow size: %v", basic_renderer_window_size())

	textureFormat := sdl.PixelFormat.RGBA32
	basic_renderer.video_texture = sdl.CreateTexture(
		basic_renderer.renderer,
		textureFormat,
		.STREAMING,
		WindowWidth,
		WindowHeight,
	)
	if basic_renderer.video_texture == nil {
		log_sdl_fatal("failed to create video texture")
	}
	basic_renderer_ended_at := time_now()
	lifecycle_record(.Basic_Renderer_Setup, basic_renderer_init_at, basic_renderer_ended_at)
}

basic_renderer_deinit :: proc() {
	r := &platform.basic_renderer
	sdl.DestroyTexture(r.video_texture)
	sdl.DestroyRenderer(r.renderer)
	sdl.DestroyWindow(r.window)
	sdl.Quit()
}

// Queues the clear and the video texture; RenderPresent submits them.
basic_renderer_draw :: proc() {
	r := &platform.basic_renderer
	sdl.SetRenderDrawColor(r.renderer, 0, 0, 0, 255)
	sdl.RenderClear(r.renderer)
	sdl.RenderTexture(r.renderer, r.video_texture, nil, nil)
}

basic_renderer_window_is_visible :: proc() -> bool {
	flags := sdl.GetWindowFlags(platform.basic_renderer.window)
	return .HIDDEN not_in flags && .MINIMIZED not_in flags && .OCCLUDED not_in flags
}

basic_renderer_window_size :: proc() -> Vec2i {
	v: Vec2i
	if !sdl.GetWindowSize(platform.basic_renderer.window, &v.x, &v.y) {
		log_sdl_fatal("failed to get window size in pixels")
	}
	return v
}
