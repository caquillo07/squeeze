package main

import sdl "ext:odin-sdl3"

// Draws the decoded picture with its overlays into a texture of the same size, which the UI
// then shows like any other image. On the GPU because recoloring every pixel of a 4K
// picture is a lot of work for one CPU thread and none for a shader.

// Drawn over the video. The HUD is part of the UI; the shader does the rest.
Overlays :: struct {
	hud:         bool,
	false_color: bool,
	zebras:      bool,
}

PictureFormat :: sdl.GPUTextureFormat.R8G8B8A8_UNORM

picture_pipeline_create :: proc(
	device: ^sdl.GPUDevice,
	vert_shader, frag_shader: ^sdl.GPUShader,
) -> ^sdl.GPUGraphicsPipeline {
	target := sdl.GPUColorTargetDescription {
		format = PictureFormat,
	}
	pipeline := sdl.CreateGPUGraphicsPipeline(
		device,
		{
			vertex_shader = vert_shader,
			fragment_shader = frag_shader,
			primitive_type = .TRIANGLELIST,
			target_info = {num_color_targets = 1, color_target_descriptions = &target},
		},
	)
	if pipeline == nil {
		log_sdl_fatal("Failed to create the picture pipeline")
	}
	return pipeline
}

picture_target_create :: proc(device: ^sdl.GPUDevice, width, height: int) -> ^sdl.GPUTexture {
	texture := sdl.CreateGPUTexture(
		device,
		{
			type = .D2,
			format = PictureFormat,
			width = u32(width),
			height = u32(height),
			layer_count_or_depth = 1,
			num_levels = 1,
			usage = {.SAMPLER, .COLOR_TARGET},
		},
	)
	if texture == nil {
		log_sdl_fatal("Failed to create the picture target")
	}
	return texture
}

picture_draw :: proc(
	cmd: ^sdl.GPUCommandBuffer,
	pipeline: ^sdl.GPUGraphicsPipeline,
	sampler: ^sdl.GPUSampler,
	picture, target: ^sdl.GPUTexture,
	overlays: Overlays,
	frame: int,
) {
	// Uniform block Overlays in picture.frag.glsl.
	Overlay_Uniforms :: struct {
		false_color: u32,
		zebras:      u32,
		frame:       u32,
		_:           u32,
	}
	uniforms := Overlay_Uniforms {
		false_color = u32(overlays.false_color),
		zebras      = u32(overlays.zebras),
		frame       = u32(frame),
	}
	color_target := sdl.GPUColorTargetInfo {
		texture  = target,
		load_op  = .DONT_CARE,
		store_op = .STORE,
		cycle    = true,
	}
	pass := sdl.BeginGPURenderPass(cmd, &color_target, 1, nil)
	sdl.BindGPUGraphicsPipeline(pass, pipeline)
	binding := sdl.GPUTextureSamplerBinding {
		texture = picture,
		sampler = sampler,
	}
	sdl.BindGPUFragmentSamplers(pass, 0, &binding, 1)
	sdl.PushGPUFragmentUniformData(cmd, 0, &uniforms, size_of(uniforms))
	sdl.DrawGPUPrimitives(pass, 3, 1, 0, 0)
	sdl.EndGPURenderPass(pass)
}
