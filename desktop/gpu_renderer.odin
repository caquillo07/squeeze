package main

import "../core/ui"
import "core:c"
import "core:fmt"
import "core:image"
import "core:image/jpeg"
import "core:image/png"
import "core:log"
import "core:mem"
import "core:os"
import filepath "core:path/filepath"
import strings "core:strings"
import sdl "ext:odin-sdl3"

GPU_Renderer :: struct {
	window:                 ^sdl.Window,
	device:                 ^sdl.GPUDevice,
	fallback_texture:       Texture, // used when materials dont have a texture
	nearest_repeat_sampler: ^sdl.GPUSampler, // pixel art, checkerboard, procedural textures
	nearest_clamp_sampler:  ^sdl.GPUSampler, // sprite sheets (no edge bleed)
	linear_clamp_sampler:   ^sdl.GPUSampler, // video and anything else drawn at another size
	swapchain_format:       sdl.GPUTextureFormat,
	ui:                     UI_Renderer,
	picture_pipeline:       ^sdl.GPUGraphicsPipeline,
}

Texture :: struct {
	sdl_texture: ^sdl.GPUTexture,
	width:       u32,
	height:      u32,
}

Image_Type :: enum {
	PNG,
	JPEG,
}

init_renderer :: proc() {
	// Create window
	renderer_init_at := time_now()
	renderer := &platform.gpu_renderer
	app_name := strings.unsafe_string_to_cstring(WindowAppName)
	renderer.window = sdl.CreateWindow(app_name, WindowWidth, WindowHeight, {.RESIZABLE, .HIGH_PIXEL_DENSITY})
	if renderer.window == nil {
		log_sdl_fatal("Failed to create window")
	}
	// macOS can launch the window behind the terminal; bring it to the front.
	sdl.RaiseWindow(renderer.window)

	// Init ShaderCross — runtime SPIR-V transpilation to native GPU format
	if !ShaderCross_Init() {
		log.fatalf("Failed to init ShaderCross: %s", sdl.GetError())
		panic("ShaderCross init failed")
	}

	shader_formats := ShaderCross_GetSPIRVShaderFormats()
	log.infof("ShaderCross supported formats: %v", shader_formats)

	renderer.device = sdl.CreateGPUDevice(shader_formats, ODIN_DEBUG, nil)
	if renderer.device == nil {
		log_sdl_fatal("Failed to create GPU device")
	}

	// Claim window for GPU rendering
	if !sdl.ClaimWindowForGPUDevice(renderer.device, renderer.window) {
		log_sdl_fatal("Failed to claim window")
	}
	// VSync on by default
	// todo when we are saving settings, make sure to make this load that state
	assert(sdl.SetGPUSwapchainParameters(renderer.device, renderer.window, .SDR, .VSYNC))

	renderer.swapchain_format = sdl.GetGPUSwapchainTextureFormat(renderer.device, renderer.window)
	log.infof("using swapchain format: %v", renderer.swapchain_format)

	// fallback white texture
	renderer.fallback_texture = load_texture_from_pixels(1, 1, []byte{255, 255, 255, 255})

	renderer.nearest_repeat_sampler = sdl.CreateGPUSampler(
		renderer.device,
		sdl.GPUSamplerCreateInfo {
			min_filter = .NEAREST,
			mag_filter = .NEAREST,
			address_mode_u = .REPEAT,
			address_mode_v = .REPEAT,
		},
	)
	if renderer.nearest_repeat_sampler == nil {
		log_sdl_fatal("Failed to create sampler")
	}

	renderer.nearest_clamp_sampler = sdl.CreateGPUSampler(
		renderer.device,
		sdl.GPUSamplerCreateInfo {
			min_filter = .NEAREST,
			mag_filter = .NEAREST,
			address_mode_u = .CLAMP_TO_EDGE,
			address_mode_v = .CLAMP_TO_EDGE,
		},
	)
	if renderer.nearest_clamp_sampler == nil {
		log_sdl_fatal("Failed to create sprite sampler")
	}

	renderer.linear_clamp_sampler = sdl.CreateGPUSampler(
		renderer.device,
		sdl.GPUSamplerCreateInfo {
			min_filter = .LINEAR,
			mag_filter = .LINEAR,
			address_mode_u = .CLAMP_TO_EDGE,
			address_mode_v = .CLAMP_TO_EDGE,
		},
	)
	if renderer.linear_clamp_sampler == nil {
		log_sdl_fatal("Failed to create video sampler")
	}
	renderer_ended_at := time_now()
	lifecycle_record(.GPU_Device_Setup, renderer_init_at, renderer_ended_at)

	// Shaders are compiled into the binary, so it runs from any directory.
	vert_shader := load_shader(#load("../build/shaders/ui.vert.spv"), .VERTEX, 1, 0)
	defer sdl.ReleaseGPUShader(renderer.device, vert_shader)
	frag_shader := load_shader(#load("../build/shaders/ui.frag.spv"), .FRAGMENT, 0, 2)
	defer sdl.ReleaseGPUShader(renderer.device, frag_shader)
	picture_vert_shader := load_shader(#load("../build/shaders/picture.vert.spv"), .VERTEX, 0, 0)
	defer sdl.ReleaseGPUShader(renderer.device, picture_vert_shader)
	picture_frag_shader := load_shader(#load("../build/shaders/picture.frag.spv"), .FRAGMENT, 1, 1)
	defer sdl.ReleaseGPUShader(renderer.device, picture_frag_shader)
	shader_ended_at := time_now()
	lifecycle_record(.GPU_Shader_Setup, renderer_ended_at, shader_ended_at)

	ui_renderer_init(&renderer.ui, renderer.device, renderer.swapchain_format, vert_shader, frag_shader)
	renderer.picture_pipeline = picture_pipeline_create(renderer.device, picture_vert_shader, picture_frag_shader)
	pipelines_ended_at := time_now()
	lifecycle_record(.GPU_Pipeline_Setup, shader_ended_at, pipelines_ended_at)
}

deinit_renderer :: proc() {
	ui_renderer_deinit(&platform.gpu_renderer.ui, platform.gpu_renderer.device)
	sdl.ReleaseGPUGraphicsPipeline(platform.gpu_renderer.device, platform.gpu_renderer.picture_pipeline)
	sdl.ReleaseGPUSampler(platform.gpu_renderer.device, platform.gpu_renderer.linear_clamp_sampler)
	sdl.ReleaseGPUSampler(platform.gpu_renderer.device, platform.gpu_renderer.nearest_clamp_sampler)
	sdl.ReleaseGPUSampler(platform.gpu_renderer.device, platform.gpu_renderer.nearest_repeat_sampler)
	unload_texture(platform.gpu_renderer.fallback_texture)
	sdl.DestroyGPUDevice(platform.gpu_renderer.device)
	sdl.DestroyWindow(platform.gpu_renderer.window)
	ShaderCross_Quit()
}

renderer_enable_vsync :: proc(enable: bool) {
	if !sdl.SetGPUSwapchainParameters(
		platform.gpu_renderer.device,
		platform.gpu_renderer.window,
		.SDR,
		enable ? .VSYNC : .IMMEDIATE,
	) {
		state := enable ? "enable" : "disable"
		log_sdl_warn(fmt.tprintf("failed to %s vsync", state))
	}
}

// Draws and presents one frame. Returns false when there was nothing to draw into.
renderer_present_frame :: proc(player: ^Player, frame: ui.Frame) -> bool {
	r := &platform.gpu_renderer
	cmd := sdl.AcquireGPUCommandBuffer(r.device)
	if cmd == nil {
		log_sdl_error("Failed to acquire GPU command buffer")
		return false
	}

	swapchain: ^sdl.GPUTexture
	{
		stage_scope(.Acquire)
		if !sdl.WaitAndAcquireGPUSwapchainTexture(cmd, r.window, &swapchain, nil, nil) {
			log_sdl_error("Failed to acquire GPU swapchain texture")
		}
	}
	if swapchain == nil {
		// The window went away between the visibility check and here.
		_ = sdl.CancelGPUCommandBuffer(cmd)
		return false
	}

	{
		stage_scope(.Upload)
		copy_pass := sdl.BeginGPUCopyPass(cmd)
		if player.picture_changed {
			stream_texture_upload(copy_pass, player.picture_texture, player.picture.pixels)
			stream_texture_upload(copy_pass, player.waveform_texture, player.picture.scopes.waveform)
		}
		ui_renderer_upload(&r.ui, r.device, copy_pass, frame)
		sdl.EndGPUCopyPass(copy_pass)
	}
	{
		stage_scope(.Render_Commands)
		if player.picture_changed || player.overlays_changed {
			picture_draw(
				cmd,
				r.picture_pipeline,
				r.nearest_clamp_sampler,
				player.picture_texture.texture,
				player.picture_overlaid,
				player.overlays,
				player.frame,
			)
			player.picture_changed = false
			player.overlays_changed = false
		}
		target := sdl.GPUColorTargetInfo {
			texture  = swapchain,
			load_op  = .CLEAR,
			store_op = .STORE,
		}
		render_pass := sdl.BeginGPURenderPass(cmd, &target, 1, nil)
		ui_renderer_draw(&r.ui, cmd, render_pass, frame, r.linear_clamp_sampler)
		sdl.EndGPURenderPass(render_pass)
	}
	{
		stage_scope(.Present)
		if !sdl.SubmitGPUCommandBuffer(cmd) {
			log_sdl_error("Failed to submit GPU command buffer")
			return false
		}
	}
	return true
}

renderer_window_is_visible :: proc() -> bool {
	flags := sdl.GetWindowFlags(platform.gpu_renderer.window)
	return .HIDDEN not_in flags && .MINIMIZED not_in flags && .OCCLUDED not_in flags
}

// Logical size, and how many pixels one logical unit is.
renderer_window_size :: proc() -> (size: Vec2, scale: f32) {
	width, height: c.int
	if !sdl.GetWindowSize(platform.gpu_renderer.window, &width, &height) {
		log_sdl_fatal("failed to get window size")
	}
	return {f32(width), f32(height)}, sdl.GetWindowPixelDensity(platform.gpu_renderer.window)
}

// The largest texture every Metal and Vulkan GPU we run on can hold.
MaxPictureSize :: 16384

// A texture the CPU rewrites often, like a video frame. RGBA, one u32 per pixel.
Stream_Texture :: struct {
	texture:       ^sdl.GPUTexture,
	transfer:      ^sdl.GPUTransferBuffer,
	width, height: u32,
}

stream_texture_create :: proc(width, height: u32) -> Stream_Texture {
	device := platform.gpu_renderer.device
	t := Stream_Texture {
		width  = width,
		height = height,
	}
	t.texture = sdl.CreateGPUTexture(
		device,
		sdl.GPUTextureCreateInfo {
			type = .D2,
			format = .R8G8B8A8_UNORM,
			width = width,
			height = height,
			layer_count_or_depth = 1,
			num_levels = 1,
			usage = {.SAMPLER},
		},
	)
	t.transfer = sdl.CreateGPUTransferBuffer(
		device,
		sdl.GPUTransferBufferCreateInfo{usage = .UPLOAD, size = width * height * 4},
	)
	if t.texture == nil || t.transfer == nil {
		log_sdl_fatal("Failed to create stream texture")
	}
	return t
}

stream_texture_upload :: proc(copy_pass: ^sdl.GPUCopyPass, t: Stream_Texture, pixels: []u32) {
	assert(len(pixels) == int(t.width * t.height))
	device := platform.gpu_renderer.device
	// Cycling hands out fresh memory while the GPU still reads the previous frame's.
	mapped := sdl.MapGPUTransferBuffer(device, t.transfer, true)
	if mapped == nil {
		log_sdl_error("Failed to map stream texture")
		return
	}
	mem.copy(mapped, raw_data(pixels), len(pixels) * size_of(u32))
	sdl.UnmapGPUTransferBuffer(device, t.transfer)
	sdl.UploadToGPUTexture(
		copy_pass,
		sdl.GPUTextureTransferInfo{transfer_buffer = t.transfer, pixels_per_row = t.width, rows_per_layer = t.height},
		sdl.GPUTextureRegion{texture = t.texture, w = t.width, h = t.height, d = 1},
		true,
	)
}

texture_destroy :: proc(texture: ^sdl.GPUTexture) {
	sdl.ReleaseGPUTexture(platform.gpu_renderer.device, texture)
}

stream_texture_destroy :: proc(t: Stream_Texture) {
	device := platform.gpu_renderer.device
	sdl.ReleaseGPUTexture(device, t.texture)
	sdl.ReleaseGPUTransferBuffer(device, t.transfer)
}

load_shader :: proc(
	code: []byte, // SPIR-V
	stage: sdl.GPUShaderStage,
	num_uniform_buffers: u32,
	num_samplers: u32,
) -> ^sdl.GPUShader {
	sc_stage: ShaderCross_ShaderStage = stage == .VERTEX ? .VERTEX : .FRAGMENT

	shader := ShaderCross_CompileGraphicsShaderFromSPIRV(
		platform.gpu_renderer.device,
		&ShaderCross_SPIRV_Info {
			bytecode = raw_data(code),
			bytecode_size = c.size_t(len(code)),
			entrypoint = "main",
			shader_stage = sc_stage,
		},
		&ShaderCross_GraphicsShaderResourceInfo {
			num_samplers = num_samplers,
			num_uniform_buffers = num_uniform_buffers,
		},
		0,
	)

	if shader == nil {
		log_sdl_fatal("Failed to compile shader")
	}
	return shader
}

load_texture :: proc {
	load_texture_from_file,
	load_texture_from_pixels,
	load_texture_from_memory,
}

load_texture_from_file :: proc(path: string) -> Texture {
	file_ext := strings.to_lower(filepath.ext(path), context.temp_allocator)
	image_type: Image_Type
	if file_ext == ".png" {
		image_type = .PNG
	} else if file_ext == ".jpg" || file_ext == ".jpeg" {
		image_type = .JPEG
	} else {
		panic(fmt.tprintf("unknown file type for %s, must be 'png', 'jpeg', or 'jpg'", path))
	}

	buf, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		log.errorf("Failed to read file: %s", path)
		panic("texture file read failed")
	}
	return load_texture_from_memory(buf, image_type)
}

load_texture_from_memory :: proc(buf: []byte, image_type: Image_Type = .PNG) -> Texture {
	img: ^image.Image
	err: image.Error
	switch image_type {
	case .PNG:
		img, err = png.load_from_bytes(buf, {png.Options.alpha_add_if_missing}, context.temp_allocator)
	case .JPEG:
		img, err = jpeg.load_from_bytes(buf, {jpeg.Options.alpha_add_if_missing}, context.temp_allocator)
	}
	if err != nil {
		log.errorf("failed to decode %v: %v", image_type, err)
		panic("texture image load failed")
	}

	log.info("Loading texture from memory buffer")
	return load_texture_from_pixels(u32(img.width), u32(img.height), img.pixels[:])
}

load_texture_from_pixels :: proc(tex_width, tex_height: u32, pixels_buf: []byte) -> Texture {
	sdl_texture := sdl.CreateGPUTexture(
		platform.gpu_renderer.device,
		sdl.GPUTextureCreateInfo {
			type = .D2,
			format = .R8G8B8A8_UNORM,
			width = tex_width,
			height = tex_height,
			layer_count_or_depth = 1,
			num_levels = 1,
			usage = {.SAMPLER},
		},
	)
	if sdl_texture == nil {
		log_sdl_fatal("Failed to create texture")
	}

	tex_transfer := sdl.CreateGPUTransferBuffer(
		platform.gpu_renderer.device,
		sdl.GPUTransferBufferCreateInfo{usage = .UPLOAD, size = u32(len(pixels_buf))},
	)
	transfer_buf_ptr := sdl.MapGPUTransferBuffer(platform.gpu_renderer.device, tex_transfer, false)
	mem.copy(transfer_buf_ptr, raw_data(pixels_buf), len(pixels_buf))
	sdl.UnmapGPUTransferBuffer(platform.gpu_renderer.device, tex_transfer)

	tex_upload_cmd := sdl.AcquireGPUCommandBuffer(platform.gpu_renderer.device)
	tex_copy_pass := sdl.BeginGPUCopyPass(tex_upload_cmd)
	sdl.UploadToGPUTexture(
		tex_copy_pass,
		sdl.GPUTextureTransferInfo {
			transfer_buffer = tex_transfer,
			pixels_per_row = u32(tex_width),
			rows_per_layer = u32(tex_height),
		},
		sdl.GPUTextureRegion{texture = sdl_texture, w = u32(tex_width), h = u32(tex_height), d = 1},
		false,
	)
	sdl.EndGPUCopyPass(tex_copy_pass)
	assert(sdl.SubmitGPUCommandBuffer(tex_upload_cmd), "failed to upload texture cmd buffer")
	sdl.ReleaseGPUTransferBuffer(platform.gpu_renderer.device, tex_transfer)

	log.infof("Loaded texture: %dx%d", tex_width, tex_height)
	return {sdl_texture = sdl_texture, height = tex_height, width = tex_width}
}

unload_texture :: proc(t: Texture) {
	sdl.ReleaseGPUTexture(platform.gpu_renderer.device, t.sdl_texture)
}

renderer_upload_buffer :: proc(data: []$T, usage: sdl.GPUBufferUsageFlag, name: string = "") -> ^sdl.GPUBuffer {
	data_size := u32(len(data) * size_of(T))
	ci := sdl.GPUBufferCreateInfo {
		usage = {usage},
		size  = data_size,
	}
	when ODIN_DEBUG {
		if name != "" {
			ci.props = sdl.CreateProperties()
			name_c := strings.clone_to_cstring(name, context.temp_allocator)
			sdl.SetStringProperty(ci.props, sdl.PROP_GPU_BUFFER_CREATE_NAME_STRING, name_c)
		}
	}
	buffer := sdl.CreateGPUBuffer(platform.gpu_renderer.device, ci)
	if buffer == nil {
		log_sdl_fatal("Failed to create GPU buffer")
	}

	when ODIN_DEBUG {
		if name != "" do sdl.DestroyProperties(ci.props)
	}
	// Upload to GPU with a copy pass
	transfer := sdl.CreateGPUTransferBuffer(
		platform.gpu_renderer.device,
		sdl.GPUTransferBufferCreateInfo{usage = .UPLOAD, size = data_size},
	)
	transfer_ptr := sdl.MapGPUTransferBuffer(platform.gpu_renderer.device, transfer, false)
	mem.copy(transfer_ptr, raw_data(data), int(data_size))
	sdl.UnmapGPUTransferBuffer(platform.gpu_renderer.device, transfer)

	upload_cmd := sdl.AcquireGPUCommandBuffer(platform.gpu_renderer.device)
	copy_pass := sdl.BeginGPUCopyPass(upload_cmd)
	sdl.UploadToGPUBuffer(
		copy_pass,
		sdl.GPUTransferBufferLocation{transfer_buffer = transfer, offset = 0},
		sdl.GPUBufferRegion{buffer = buffer, offset = 0, size = data_size},
		false,
	)
	sdl.EndGPUCopyPass(copy_pass)
	assert(sdl.SubmitGPUCommandBuffer(upload_cmd), "failed to submit GPU buffer upload command")
	sdl.ReleaseGPUTransferBuffer(platform.gpu_renderer.device, transfer)

	return buffer
}

renderer_release_vertex_buffer :: proc(buf: ^sdl.GPUBuffer) {
	sdl.ReleaseGPUBuffer(platform.gpu_renderer.device, buf)
}
