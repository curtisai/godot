#[compute]
#version 450

// One workgroup writes a 2048-cell row. Templates have a guard of one
// word horizontally and five rows vertically for the OTCA overhang.
layout(local_size_x = 64) in;
layout(std430, binding = 0) readonly buffer Tiles { uint tiles[]; };
layout(std430, binding = 1) writeonly buffer Field { uint words[]; };
layout(push_constant, std430) uniform Translation {
    int n, stride, pad, overhang;
    uvec2 state, dirty;
};

bool test_bit(uvec2 bits, int index) {
    return (bits[index >> 5] & (1u << (index & 31))) != 0u;
}

void main() {
    int index = int(gl_WorkGroupID.z);
    if (!test_bit(dirty, index)) return;
    int col = index % n, row = index / n;
    int x = int(gl_LocalInvocationID.x), y = int(gl_WorkGroupID.y);
    // OR the overlapping words of all present neighbors. Outer guards
    // stay zero, exactly like the genuine field builder's clipping.
    uint value = 0u;
    for (int dy = (y < overhang && row > 0 ? -1 : 0);
         dy <= (y >= 2048 - overhang && row + 1 < n ? 1 : 0); ++dy) {
        for (int dx = (x == 0 && col > 0 ? -1 : 0);
             dx <= (x == 63 && col + 1 < n ? 1 : 0); ++dx) {
            int bank = test_bit(state, index + dy * n + dx) ? 1 : 0;
            int line = bank * (2048 + 2 * overhang) + overhang + y - dy * 2048;
            value |= tiles[line * 66 + 1 + x - dx * 64];
        }
    }
    words[(pad + row * 2048 + y) * stride + (pad >> 5) + col * 64 + x] = value;
}
