#version 460

layout(set = 2, binding = 0) uniform sampler2D u_picture;

// Overlay_Uniforms in picture_renderer.odin.
layout(std140, set = 3, binding = 0) uniform Overlays {
    uint u_false_color;
    uint u_zebras;
    uint u_frame;
};

layout(location = 0) out vec4 frag_color;

// Exposure at a glance: crushed blacks purple, middle grey green, near clipping yellow,
// clipped red. Everything in between stays grey. Level is 0..255.
vec3 false_color(float level) {
    if (level < 14.0) return vec3(0.55, 0.19, 0.69);
    if (level < 34.0) return vec3(0.16, 0.39, 0.78);
    if (level >= 104.0 && level < 122.0) return vec3(0.24, 0.71, 0.31);
    if (level >= 244.0) return vec3(0.86, 0.16, 0.16);
    if (level >= 224.0) return vec3(0.94, 0.82, 0.16);
    return vec3(level / 255.0);
}

void main() {
    // The target is as large as the picture, so every pixel has exactly one to copy.
    vec3 color = texelFetch(u_picture, ivec2(gl_FragCoord.xy), 0).rgb;
    float level = floor(dot(color, vec3(0.2126, 0.7152, 0.0722)) * 255.0 + 0.5);
    if (u_false_color != 0) {
        color = false_color(level);
    }
    if (u_zebras != 0 && level >= 224.0) {
        // Diagonal stripes over anything close to clipping. They crawl with the frame
        // number, so they can't be mistaken for texture in the picture.
        uvec2 pixel = uvec2(gl_FragCoord.xy);
        if ((pixel.x + pixel.y + u_frame) / 6 % 2 == 0) {
            color = vec3(0.06);
        }
    }
    frag_color = vec4(color, 1.0);
}
