#[compute]
#version 450

layout(local_size_x = 8, local_size_y = 8) in;
layout(std430, binding = 0) readonly buffer Field { uint words[]; };
layout(std430, binding = 1) buffer Pyramid { uint counts[]; };
layout(push_constant, std430) uniform Level {
    int src_offset, src_width, dst_offset, dst_width;
};

void main() {
    ivec2 p = ivec2(gl_GlobalInvocationID.xy);
    if (any(greaterThanEqual(p, ivec2(dst_width)))) return;

    uint sum = 0u;
    if (dst_offset == 0) {
        // The first level stores exact populations of aligned 4x4 blocks.
        int i = 4 * p.y * src_width + (p.x >> 3);
        uint mask = 15u << ((p.x & 7) * 4);
        for (int row = 0; row < 4; ++row)
            sum += uint(bitCount(words[i + row * src_width] & mask));
    } else {
        // Odd-sized levels have an implicit zero border.
        for (int y = 2*p.y; y < min(2*p.y + 2, src_width); ++y)
            for (int x = 2*p.x; x < min(2*p.x + 2, src_width); ++x)
                sum += counts[src_offset + y * src_width + x];
    }
    counts[dst_offset + p.y * dst_width + p.x] = sum;
}
