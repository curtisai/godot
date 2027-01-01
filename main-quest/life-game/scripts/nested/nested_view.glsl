#[compute]
#version 450

layout(local_size_x = 8, local_size_y = 8) in;
layout(std430, binding = 0) readonly buffer Field { uint words[]; };
layout(std430, binding = 1) readonly buffer Pyramid { uint counts[]; };
layout(std430, binding = 2) writeonly buffer Viewport { uint pixels[]; };
layout(push_constant, std430) uniform View {
    ivec2 size;
    int side, span;
    ivec2 fine, coarse; // offset and width in pyramid
    vec2 pan;
    float zoom, blend;
};

float population(ivec2 p, int block_size, ivec2 level) {
    if (any(lessThan(p, ivec2(0))) || any(greaterThanEqual(p, ivec2(level.y))))
        return 0.0;
    if (block_size >= 4)
        return float(counts[level.x + p.y * level.y + p.x]);
    // Read single cells and aligned 2x2 blocks directly to keep the
    // pyramid smaller than one byte per cell.
    ivec2 cell = p * block_size;
    int stride = side >> 5;
    int i = cell.y * stride + (cell.x >> 5);
    uint mask = 1u << (cell.x & 31);
    if (block_size == 1) return float((words[i] & mask) != 0u);
    mask |= mask << 1;
    return float(bitCount(words[i] & mask) + bitCount(words[i + stride] & mask));
}

float density(vec2 world, int block_size, ivec2 level) {
    vec2 q = world / float(block_size) - 0.5;
    ivec2 p = ivec2(floor(q));
    vec2 f = fract(q);
    float top = mix(population(p, block_size, level),
                    population(p + ivec2(1,0), block_size, level), f.x);
    float bottom = mix(population(p + ivec2(0,1), block_size, level),
                       population(p + ivec2(1,1), block_size, level), f.x);
    return mix(top, bottom, f.y) / (float(block_size) * float(block_size));
}

void main() {
    ivec2 p = ivec2(gl_GlobalInvocationID.xy);
    if (any(greaterThanEqual(p, size))) return;
    vec2 world = (vec2(p) + 0.5 - pan) / zoom;
    vec3 background = vec3(0.06, 0.07, 0.09);
    float value;
    if (zoom >= 1.0) {
        value = population(ivec2(floor(world)), 1, fine);
        if (zoom >= 8.0 && min(fract(world.x), fract(world.y)) * zoom < 1.0)
            background = vec3(0.18, 0.22, 0.27);
    } else {
        float a = span == 1 ? population(ivec2(floor(world)), 1, fine)
                            : density(world, span, fine);
        float b = density(world, span * 2, coarse);
        // Sparse circuitry needs contrast at a distance. Ramp gain from
        // unity to preserve the exact cell colors at the 1 px transition.
        float gain = mix(1.0, 48.0, smoothstep(0.0, 4.0, -log2(zoom)));
        value = min(1.0, mix(a, b, blend) * gain);
    }
    vec3 color = mix(background, vec3(0.45, 0.85, 0.55), value);
    pixels[p.y * size.x + p.x] = packUnorm4x8(vec4(color, 1.0));
}
