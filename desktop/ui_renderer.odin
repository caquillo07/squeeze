package main

import "../core/ui"
import "core:c"
import "core:log"
import "core:mem"
import sdl "ext:odin-sdl3"

// Draws a ui.Frame with SDL GPU: one pipeline, one instance buffer, one draw call per
// batch. The app's textures are ^sdl.GPUTexture passed through ui.Texture.

UI_Renderer :: struct {
	pipeline:         ^sdl.GPUGraphicsPipeline,
	instances:        ^sdl.GPUBuffer,
	instances_upload: ^sdl.GPUTransferBuffer,
	atlas:            ^sdl.GPUTexture,
	atlas_upload:     ^sdl.GPUTransferBuffer,
	atlas_sampler:    ^sdl.GPUSampler,
	atlas_version:    u32, // what the GPU has; 0 is nothing yet
}

InstanceBytes :: ui.MaxRects * size_of(ui.Rect_Instance)

ui_renderer_init :: proc(
	r: ^UI_Renderer,
	device: ^sdl.GPUDevice,
	target_format: sdl.GPUTextureFormat,
	vert_shader, frag_shader: ^sdl.GPUShader,
) {
	r.pipeline = ui_pipeline_create(device, target_format, vert_shader, frag_shader)
	r.instances = sdl.CreateGPUBuffer(device, {usage = {.VERTEX}, size = InstanceBytes})
	r.instances_upload = sdl.CreateGPUTransferBuffer(device, {usage = .UPLOAD, size = InstanceBytes})
	r.atlas = sdl.CreateGPUTexture(
		device,
		{
			type = .D2,
			format = .R8_UNORM,
			width = ui.AtlasSize,
			height = ui.AtlasSize,
			layer_count_or_depth = 1,
			num_levels = 1,
			usage = {.SAMPLER},
		},
	)
	r.atlas_upload = sdl.CreateGPUTransferBuffer(device, {usage = .UPLOAD, size = ui.AtlasSize * ui.AtlasSize})
	// Glyphs are drawn at the size they were baked, so there is nothing to filter.
	r.atlas_sampler = sdl.CreateGPUSampler(device, {address_mode_u = .CLAMP_TO_EDGE, address_mode_v = .CLAMP_TO_EDGE})

	if r.pipeline == nil ||
	   r.instances == nil ||
	   r.instances_upload == nil ||
	   r.atlas == nil ||
	   r.atlas_upload == nil ||
	   r.atlas_sampler == nil {
		log_sdl_fatal("Failed to create the UI renderer")
	}
}

ui_renderer_deinit :: proc(r: ^UI_Renderer, device: ^sdl.GPUDevice) {
	sdl.ReleaseGPUGraphicsPipeline(device, r.pipeline)
	sdl.ReleaseGPUBuffer(device, r.instances)
	sdl.ReleaseGPUTransferBuffer(device, r.instances_upload)
	sdl.ReleaseGPUTexture(device, r.atlas)
	sdl.ReleaseGPUTransferBuffer(device, r.atlas_upload)
	sdl.ReleaseGPUSampler(device, r.atlas_sampler)
}

// Call in the frame's copy pass, before ui_renderer_draw.
ui_renderer_upload :: proc(r: ^UI_Renderer, device: ^sdl.GPUDevice, copy_pass: ^sdl.GPUCopyPass, frame: ui.Frame) {
	// Cycling (the last argument of map and upload) hands out fresh memory while the GPU
	// still reads the previous frame's.
	if len(frame.rects) > 0 {
		mapped := sdl.MapGPUTransferBuffer(device, r.instances_upload, true)
		if mapped == nil {
			log_sdl_error("Failed to map UI instances")
			return
		}
		bytes := len(frame.rects) * size_of(ui.Rect_Instance)
		mem.copy(mapped, raw_data(frame.rects), bytes)
		sdl.UnmapGPUTransferBuffer(device, r.instances_upload)
		sdl.UploadToGPUBuffer(
			copy_pass,
			{transfer_buffer = r.instances_upload},
			{buffer = r.instances, size = u32(bytes)},
			true,
		)
	}

	if r.atlas_version != frame.atlas_version {
		mapped := sdl.MapGPUTransferBuffer(device, r.atlas_upload, true)
		if mapped == nil {
			log_sdl_error("Failed to map the glyph atlas")
			return
		}
		mem.copy(mapped, raw_data(frame.atlas), len(frame.atlas))
		sdl.UnmapGPUTransferBuffer(device, r.atlas_upload)
		sdl.UploadToGPUTexture(
			copy_pass,
			{transfer_buffer = r.atlas_upload, pixels_per_row = ui.AtlasSize, rows_per_layer = ui.AtlasSize},
			{texture = r.atlas, w = ui.AtlasSize, h = ui.AtlasSize, d = 1},
			true,
		)
		r.atlas_version = frame.atlas_version
		log.infof("Glyph atlas uploaded for scale %.2f", frame.scale)
	}
}

ui_renderer_draw :: proc(
	r: ^UI_Renderer,
	cmd: ^sdl.GPUCommandBuffer,
	render_pass: ^sdl.GPURenderPass,
	frame: ui.Frame,
	image_sampler: ^sdl.GPUSampler,
) {
	// Uniform block Frame in ui.vert.glsl.
	Frame_Uniforms :: struct {
		size:  ui.Vec2,
		scale: f32,
		_:     f32,
	}
	uniforms := Frame_Uniforms {
		size  = frame.size,
		scale = frame.scale,
	}
	sdl.PushGPUVertexUniformData(cmd, 0, &uniforms, size_of(uniforms))
	sdl.BindGPUGraphicsPipeline(render_pass, r.pipeline)
	instances := sdl.GPUBufferBinding {
		buffer = r.instances,
	}
	sdl.BindGPUVertexBuffers(render_pass, 0, &instances, 1)

	for batch in frame.batches {
		// Whole pixels, and never outside the window: a scissor past the edge is an error.
		low := batch.clip.min * frame.scale
		high := batch.clip.max * frame.scale
		scissor := sdl.Rect{c.int(low.x), c.int(low.y), c.int(high.x) - c.int(low.x), c.int(high.y) - c.int(low.y)}
		if batch.count == 0 || scissor.w <= 0 || scissor.h <= 0 {
			continue
		}
		sdl.SetGPUScissor(render_pass, scissor)

		// The shader has two texture slots and both must be bound. Without an image, the
		// second gets the atlas and nothing reads it.
		image := (^sdl.GPUTexture)(batch.image) if batch.image != nil else r.atlas
		textures := [2]sdl.GPUTextureSamplerBinding{{r.atlas, r.atlas_sampler}, {image, image_sampler}}
		sdl.BindGPUFragmentSamplers(render_pass, 0, raw_data(&textures), len(textures))
		sdl.DrawGPUPrimitives(render_pass, 4, u32(batch.count), 0, u32(batch.first))
	}
}

@(private = "file")
ui_pipeline_create :: proc(
	device: ^sdl.GPUDevice,
	target_format: sdl.GPUTextureFormat,
	vert_shader, frag_shader: ^sdl.GPUShader,
) -> ^sdl.GPUGraphicsPipeline {
	// Must match ui.Rect_Instance and the inputs of ui.vert.glsl.
	Instance :: ui.Rect_Instance
	Colors :: offset_of(Instance, colors)
	attributes := [?]sdl.GPUVertexAttribute {
		{location = 0, format = .FLOAT4, offset = u32(offset_of(Instance, dst))},
		{location = 1, format = .FLOAT4, offset = u32(offset_of(Instance, src))},
		{location = 2, format = .UBYTE4_NORM, offset = u32(Colors + 0)},
		{location = 3, format = .UBYTE4_NORM, offset = u32(Colors + 4)},
		{location = 4, format = .UBYTE4_NORM, offset = u32(Colors + 8)},
		{location = 5, format = .UBYTE4_NORM, offset = u32(Colors + 12)},
		{location = 6, format = .FLOAT3, offset = u32(offset_of(Instance, radius))},
		{location = 7, format = .UINT, offset = u32(offset_of(Instance, fill))},
	}
	buffer := sdl.GPUVertexBufferDescription {
		slot       = 0,
		pitch      = size_of(Instance),
		input_rate = .INSTANCE,
	}
	target := sdl.GPUColorTargetDescription {
		format = target_format,
		blend_state = {
			enable_blend = true,
			src_color_blendfactor = .SRC_ALPHA,
			dst_color_blendfactor = .ONE_MINUS_SRC_ALPHA,
			color_blend_op = .ADD,
			src_alpha_blendfactor = .ONE,
			dst_alpha_blendfactor = .ONE_MINUS_SRC_ALPHA,
			alpha_blend_op = .ADD,
		},
	}
	return sdl.CreateGPUGraphicsPipeline(
		device,
		{
			vertex_shader = vert_shader,
			fragment_shader = frag_shader,
			vertex_input_state = {
				vertex_buffer_descriptions = &buffer,
				num_vertex_buffers = 1,
				vertex_attributes = raw_data(&attributes),
				num_vertex_attributes = len(attributes),
			},
			primitive_type = .TRIANGLESTRIP,
			rasterizer_state = {fill_mode = .FILL, cull_mode = .NONE},
			target_info = {color_target_descriptions = &target, num_color_targets = 1},
		},
	)
}
