#version 460

// One quad per Rect_Instance (core/ui/draw.odin). Positions arrive in logical units and
// leave in pixels, so the fragment shader can reason about pixel edges.

layout(location = 0) in vec4 a_dst; // min.xy, max.xy
layout(location = 1) in vec4 a_src;
layout(location = 2) in vec4 a_top_left;
layout(location = 3) in vec4 a_top_right;
layout(location = 4) in vec4 a_bottom_left;
layout(location = 5) in vec4 a_bottom_right;
layout(location = 6) in vec3 a_shape; // radius, border, softness
layout(location = 7) in uint a_fill;

layout(set = 1, binding = 0) uniform Frame {
    vec2 u_size; // logical units
    float u_scale; // pixels per logical unit
};

layout(location = 0) out vec4 v_color;
layout(location = 1) out vec2 v_position; // pixels, from the center of the rect
layout(location = 2) out vec2 v_src;
layout(location = 3) flat out vec2 v_half_size; // pixels
layout(location = 4) flat out vec3 v_shape; // pixels
layout(location = 5) flat out vec4 v_segment; // Line: end points in pixels, from the center
layout(location = 6) flat out uint v_fill;

const uint FILL_COLOR = 0;
const uint FILL_LINE = 3;

void main() {
    vec2 corner = vec2(gl_VertexIndex & 1, gl_VertexIndex >> 1);
    vec2 half_size = (a_dst.zw - a_dst.xy) * 0.5;
    vec2 center = (a_dst.xy + a_dst.zw) * 0.5;

    // Soft edges reach outside the rect, and an antialiased edge needs one more pixel.
    float outset = 0.0;
    if (a_fill == FILL_COLOR || a_fill == FILL_LINE) {
        outset = a_shape.z + 1.0 / u_scale;
    }
    vec2 offset = (corner * 2.0 - 1.0) * (half_size + outset);
    vec2 position = center + offset;

    v_color = mix(mix(a_top_left, a_top_right, corner.x), mix(a_bottom_left, a_bottom_right, corner.x), corner.y);
    v_position = offset * u_scale;
    v_src = mix(a_src.xy, a_src.zw, corner);
    v_half_size = half_size * u_scale;
    v_shape = a_shape * u_scale;
    v_segment = (a_src - center.xyxy) * u_scale;
    v_fill = a_fill;

    // Logical units with y down, to clip space with y up.
    vec2 clip = position / u_size * 2.0 - 1.0;
    gl_Position = vec4(clip.x, -clip.y, 0.0, 1.0);
}
