#[compute]
#version 460

// Bit-packed Conway's Game of Life step.
// One invocation computes 32 cells (one uint32 word) for one row.
// Buffers are padded with zero guard words/rows by the host script.
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(std430, binding = 0) readonly buffer Src {
    uint data[];
} src_buf;

layout(std430, binding = 1) writeonly buffer Dst {
    uint data[];
} dst_buf;

layout(std430, binding = 2) readonly buffer Params {
    uint words_x;
    uint rows_y;
} params;

// Add a 1-bit-per-cell mask into a 4-bit-per-cell ripple-carry counter
// whose bit planes are sum.x (LSB) .. sum.w (MSB). Every uint operation runs
// on 32 cells in parallel.
void add_bit(inout uvec4 sum, uint bits) {
    uint carry = bits;
    uint t = sum.x ^ carry;
    carry = sum.x & carry;
    sum.x = t;
    t = sum.y ^ carry;
    carry = sum.y & carry;
    sum.y = t;
    t = sum.z ^ carry;
    carry = sum.z & carry;
    sum.z = t;
    t = sum.w ^ carry;
    carry = sum.w & carry;
    sum.w = t;
}

void main() {
    uint gx = gl_GlobalInvocationID.x;
    uint gy = gl_GlobalInvocationID.y;
    uint words_x = params.words_x;
    uint rows_y = params.rows_y;
    if (gx == 0u || gx >= words_x - 1u || gy == 0u || gy >= rows_y - 1u) {
        return;
    }

    uint base = gy * words_x + gx;
    uint up_base = base - words_x;
    uint dn_base = base + words_x;

    uint cl = src_buf.data[base - 1u];
    uint cc = src_buf.data[base];
    uint cr = src_buf.data[base + 1u];

    uint ul = src_buf.data[up_base - 1u];
    uint uc = src_buf.data[up_base];
    uint ur = src_buf.data[up_base + 1u];

    uint dl = src_buf.data[dn_base - 1u];
    uint dc = src_buf.data[dn_base];
    uint dr = src_buf.data[dn_base + 1u];

    // Bit b in a word is cell (word_x * 32 + b). Shifting left brings the
    // west neighbor bit (x-1) into position b; shifting right brings the east
    // neighbor (x+1). Neighboring words supply the bits crossing word edges.
    uint w_same = (cc << 1) | (cl >> 31);
    uint e_same = (cc >> 1) | (cr << 31);

    uint w_up = (uc << 1) | (ul >> 31);
    uint n_up = uc;
    uint e_up = (uc >> 1) | (ur << 31);

    uint w_dn = (dc << 1) | (dl >> 31);
    uint s_dn = dc;
    uint e_dn = (dc >> 1) | (dr << 31);

    uvec4 sum = uvec4(0u, 0u, 0u, 0u);
    add_bit(sum, w_same);
    add_bit(sum, e_same);
    add_bit(sum, w_up);
    add_bit(sum, n_up);
    add_bit(sum, e_up);
    add_bit(sum, w_dn);
    add_bit(sum, s_dn);
    add_bit(sum, e_dn);

    uint b0 = sum.x;
    uint b1 = sum.y;
    uint b2 = sum.z;
    uint b3 = sum.w;

    // B3/S23: birth on exactly 3; survive on 2 or 3.
    uint three = b0 & b1 & ~b2 & ~b3;
    uint two = ~b0 & b1 & ~b2 & ~b3;
    uint next = three | (two & cc);

    dst_buf.data[base] = next;
}
