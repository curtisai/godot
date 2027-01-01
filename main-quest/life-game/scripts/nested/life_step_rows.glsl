#[compute]
#version 460

layout(local_size_x = 4, local_size_y = 8) in;
layout(std430, binding = 0) readonly buffer Src { uint data[]; } src;
layout(std430, binding = 1) writeonly buffer Dst { uint data[]; } dst;
layout(std430, binding = 2) readonly buffer Params { uint width; uint height; } p;
layout(std430, binding = 3) readonly buffer Changes { uint data[]; } changes;
layout(std430, binding = 4) writeonly buffer NextChanges { uint data[]; } next_changes;

// A full adder counts three masks in parallel for all 32 cells.
uvec2 count3(uint a, uint b, uint c) {
    return uvec2(a ^ b ^ c, (a & b) | ((a ^ b) & c));
}

uvec3 row(uint i) {
    uint c = src.data[i];
    return uvec3((c << 1) | (src.data[i-1u] >> 31), c,
                 (c >> 1) | (src.data[i+1u] << 31));
}

void main() {
    uint x = gl_GlobalInvocationID.x;
    uint block = gl_GlobalInvocationID.y;
    uint y = block * 16u + 1u;
    uint w = p.width;
    if (x == 0u || x >= w - 1u || y >= p.height - 1u)
        return;

    // If this block and its halo haven't changed since t-1, Life gives
    // the same result as last time (t). The ping-pong
    // destination still holds t-1, which in this block already equals t.
    uint flag = (block + 1u) * w + x;
    // Check only the facing edges. Include corners conservatively by
    // checking the whole facing row of each diagonal block.
    uint above = changes.data[flag-w-1u] | changes.data[flag-w] | changes.data[flag-w+1u];
    uint below = changes.data[flag+w-1u] | changes.data[flag+w] | changes.data[flag+w+1u];
    uint sides = (changes.data[flag-1u] >> 31) | (changes.data[flag+1u] << 31);
    if ((changes.data[flag] | sides | (above & 4u) | (below & 2u)) == 0u) {
        next_changes.data[flag] = 0u;
        return;
    }

    uint i = y * w + x;
    uvec3 n = row(i-w);
    uvec3 c = row(i);
    uint delta = 0u;
    uint first = 0u, last = 0u;
    uint end = min(y + 16u, p.height - 1u);
    for (; y < end; ++y, i += w) {
        uvec3 s = row(i+w);
        uvec2 top = count3(n.x, n.y, n.z);
        uvec2 bot = count3(s.x, s.y, s.z);
        uvec2 low = count3(top.x, bot.x, c.x ^ c.z);
        uvec2 high = count3(top.y, bot.y, c.x & c.z);
        // Exactly one carry of weight two means 2 or 3 neighbors.
        uint next = (high.x ^ low.y) & ~high.y & (low.x | c.y);
        dst.data[i] = next;
        last = next ^ c.y;
        if (y == block * 16u + 1u)
            first = last;
        delta |= last;
        n = c;
        c = s;
    }
    // Preserve the edge bits and record changes anywhere, at top and bottom.
    next_changes.data[flag] = (delta & 0x80000001u) | (delta != 0u ? 8u : 0u)
        | (first != 0u ? 2u : 0u) | (last != 0u ? 4u : 0u);
}
