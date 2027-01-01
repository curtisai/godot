#[compute]
#version 460

layout(local_size_x = 8, local_size_y = 8) in;
layout(std430, binding = 0) readonly buffer Src { uint data[]; } src;
layout(std430, binding = 1) writeonly buffer Dst { uint data[]; } dst;
layout(std430, binding = 2) readonly buffer Params { uint width; uint height; } p;

shared uint tile[100];

// A full adder counts three masks in parallel for all 32 cells.
uvec2 count3(uint a, uint b, uint c) {
    return uvec2(a ^ b ^ c, (a & b) | ((a ^ b) & c));
}

void main() {
    // Even lanes outside the last partial group must help load the halo
    // and reach the barrier. Unsigned underflow also fails the bounds test.
    for (uint i = gl_LocalInvocationIndex; i < 100u; i += 64u) {
        uvec2 pos = gl_WorkGroupID.xy * 8u + uvec2(i % 10u, i / 10u) - 1u;
        uint word = 0u;
        if (pos.x < p.width && pos.y < p.height)
            word = src.data[pos.y * p.width + pos.x];
        tile[i] = word;
    }
    barrier();

    uint x = gl_GlobalInvocationID.x;
    uint y = gl_GlobalInvocationID.y;
    // Both buffers start with zero guards. Leave them untouched.
    if (x == 0u || y == 0u || x >= p.width - 1u || y >= p.height - 1u)
        return;

    uint k = gl_LocalInvocationID.y * 10u + gl_LocalInvocationID.x + 11u;
    uint n = tile[k - 10u], c = tile[k], s = tile[k + 10u];
    // Shifts bring adjacent cells into the same bit position across words.
    uvec2 top = count3((n << 1) | (tile[k-11u] >> 31), n, (n >> 1) | (tile[k-9u] << 31));
    uvec2 bot = count3((s << 1) | (tile[k+9u] >> 31), s, (s >> 1) | (tile[k+11u] << 31));
    uint west = (c << 1) | (tile[k-1u] >> 31);
    uint east = (c >> 1) | (tile[k+1u] << 31);
    uvec2 low = count3(top.x, bot.x, west ^ east);
    // Counts 2 and 3 have exactly one carry of weight two. The low bit
    // distinguishes birth (3) from survival only (2).
    uvec2 high = count3(top.y, bot.y, west & east);
    uint two_or_three = (high.x ^ low.y) & ~high.y;
    dst.data[y * p.width + x] = two_or_three & (low.x | c);
}
