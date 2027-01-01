#[compute]
#version 450

layout(local_size_x = 8, local_size_y = 8) in;
layout(std430, binding = 0) readonly buffer Templates { uint words[]; };
layout(std430, binding = 1) readonly buffer Pyramid { uint counts[]; };
layout(std430, binding = 2) writeonly buffer Viewport { uint pixels[]; };
layout(std430, binding = 3) readonly buffer Projection { uint bits[]; };
layout(push_constant, std430) uniform View {
    ivec2 size;
    int side, span;
    ivec2 fine, coarse;
    vec2 pan; // top left of the tile under screen (0,0)
    float zoom, blend;
    int stride, points;
};

int live(int offset, int i) {
    return int((bits[offset + (i >> 5)] >> (i & 31)) & 1u);
}

float population(ivec2 p, int block_size, ivec2 level) {
    // Map each sample independently, including neighboring tiles at a seam.
    int width = level.y / 2;
    ivec2 tile = ivec2(floor(vec2(p) / float(width)));
    int bank = live(0, (tile.y + 1) * stride + tile.x + 1);
    p -= tile * width;
    p.x += bank * width;
    if (block_size >= 4)
        return float(counts[level.x + p.y * level.y + p.x]);
    ivec2 cell = p * block_size;
    int row = side >> 5;
    int i = cell.y * row + (cell.x >> 5);
    uint mask = 1u << (cell.x & 31);
    if (block_size == 1) return float((words[i] & mask) != 0u);
    mask |= mask << 1;
    return float(bitCount(words[i] & mask) + bitCount(words[i + row] & mask));
}

float density(vec2 world, int block_size, ivec2 level) {
    vec2 q = world / float(block_size) - 0.5;
    ivec2 p = ivec2(floor(q));
    vec2 f = fract(q);
    float top = mix(population(p, block_size, level),
                    population(p + ivec2(1,0), block_size, level), f.x);
    float bottom = mix(population(p + ivec2(0,1), block_size, level),
                       population(p + ivec2(1,1), block_size, level), f.x);
    return mix(top, bottom, f.y) / float(block_size * block_size);
}

void main() {
    ivec2 p = ivec2(gl_GlobalInvocationID.xy);
    if (any(greaterThanEqual(p, size))) return;
    int i = p.y * size.x + p.x;
    vec2 world = (vec2(p) + 0.5 - pan) / zoom;
    vec3 background = vec3(0.06, 0.07, 0.09);
    float pitch = zoom * float(side / 2);
    float value = 0.0;
    if (zoom >= 1.0) {
        value = population(ivec2(floor(world)), 1, fine);
        if (zoom >= 8.0 && min(fract(world.x), fract(world.y)) * zoom < 1.0)
            background = vec3(0.18, 0.22, 0.27);
    } else if (pitch > 1.0) {
        float a = span == 1 ? population(ivec2(floor(world)), 1, fine)
                            : density(world, span, fine);
        float b = density(world, span * 2, coarse);
        float gain = mix(1.0, 48.0, smoothstep(0.0, 4.0, -log2(zoom)));
        value = min(1.0, mix(a, b, blend) * gain);
    }
    if (pitch < 2.0)
        value = mix(float(live(points, i)), value, smoothstep(1.0, 2.0, pitch));
    pixels[i] = packUnorm4x8(vec4(mix(background, vec3(0.45, 0.85, 0.55), value), 1.0));
}
