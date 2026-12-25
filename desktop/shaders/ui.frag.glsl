#version 460

layout(location = 0) in vec4 v_color;
layout(location = 1) in vec2 v_position; // pixels, from the center of the rect
layout(location = 2) in vec2 v_src;
layout(location = 3) flat in vec2 v_half_size;
layout(location = 4) flat in vec3 v_shape; // radius, border, softness
layout(location = 5) flat in vec4 v_segment;
layout(location = 6) flat in uint v_fill;

layout(set = 2, binding = 0) uniform sampler2D u_atlas;
layout(set = 2, binding = 1) uniform sampler2D u_image;

layout(location = 0) out vec4 frag_color;

// Fill in core/ui/draw.odin.
const uint FILL_GLYPH = 1;
const uint FILL_IMAGE = 2;
const uint FILL_LINE = 3;

// Distance in pixels from the edge of a rounded rect; negative inside.
float rounded_rect_distance(vec2 point, vec2 half_size, float radius) {
    vec2 q = abs(point) - half_size + radius;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
}

float segment_distance(vec2 point, vec2 from, vec2 to) {
    vec2 along = to - from;
    float length_squared = max(dot(along, along), 1e-6);
    float t = clamp(dot(point - from, along) / length_squared, 0.0, 1.0);
    return length(point - from - along * t);
}

void main() {
    if (v_fill == FILL_GLYPH) {
        float coverage = texture(u_atlas, v_src / vec2(textureSize(u_atlas, 0))).r;
        frag_color = vec4(v_color.rgb, v_color.a * coverage);
        return;
    }

    float radius = v_shape.x;
    float border = v_shape.y;
    float softness = v_shape.z;

    float distance;
    if (v_fill == FILL_LINE) {
        distance = segment_distance(v_position, v_segment.xy, v_segment.zw) - border * 0.5;
    } else {
        distance = rounded_rect_distance(v_position, v_half_size, min(radius, min(v_half_size.x, v_half_size.y)));
        if (border > 0.0) {
            // Keep only a band of that width along the inside of the edge.
            distance = abs(distance + border * 0.5) - border * 0.5;
        }
    }

    float coverage = clamp(0.5 - distance, 0.0, 1.0);
    if (softness > 0.0) {
        coverage = 1.0 - smoothstep(-softness, softness, distance);
    }

    vec4 color = v_color;
    if (v_fill == FILL_IMAGE) {
        color *= texture(u_image, v_src);
    }
    frag_color = vec4(color.rgb, color.a * coverage);
}
