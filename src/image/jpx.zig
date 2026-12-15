const std = @import("std");

pub const JpxError = error{
    InvalidMarker,
    UnsupportedComponents,
    UnsupportedProgressionOrder,
    CorruptedBitstream,
    OutOfMemory,
};

pub const JpxHeader = struct {
    width: u32 = 0,
    height: u32 = 0,
    channels: u16 = 0,
};

pub const Image = struct {
    width: u32,
    height: u32,
    channels: u8,
    bpc: u8 = 8,
    has_alpha: bool = false,
    data: []u8,

    pub fn deinit(self: *Image, allocator: std.mem.Allocator) void {
        allocator.free(self.data);
    }
};

inline fn coordTriggersPrecinct(coord: u64, t0: u64, tr0: u32, pp: u8, cstep: u64) bool {
    if ((coord % cstep) == 0) return true;
    if (coord == t0) {
        const p_mask: u32 = (@as(u32, 1) << @intCast(pp)) - 1;
        return (tr0 & p_mask) != 0;
    }
    return false;
}

inline fn nextCoordMultiple(coord: u64, cstep: u64, limit: u64) u64 {
    const q = (coord / cstep) + 1;
    const cand = std.math.mul(u64, q, cstep) catch return limit;
    return @min(cand, limit);
}

inline fn ceilDivU64(num: u64, den: u64) u64 {
    return if (num == 0) 0 else ((num - 1) / den) + 1;
}

inline fn readU32BE(b: []const u8) u32 {
    return (@as(u32, b[0]) << 24) | (@as(u32, b[1]) << 16) | (@as(u32, b[2]) << 8) | b[3];
}

inline fn readU16BE(b: []const u8) u16 {
    return (@as(u16, b[0]) << 8) | b[1];
}

pub fn parseJpxHeader(data: []const u8) ?JpxHeader {
    if (data.len < 16) return null;

    // 1. JP2 signature box: 00 00 00 0C 6A 50 20 20 0D 0A 87 0A
    if (std.mem.startsWith(u8, data, "\x00\x00\x00\x0c\x6a\x50\x20\x20\x0d\x0a\x87\x0a")) {
        var pos: usize = 12;
        while (pos + 8 <= data.len) {
            const box_len = readU32BE(data[pos .. pos + 4]);
            const box_type = data[pos + 4 .. pos + 8];
            const rem = data.len - pos;
            const actual_len: usize = if (box_len == 1 and pos + 16 <= data.len) blk: {
                const len64 = (@as(u64, readU32BE(data[pos + 8 .. pos + 12])) << 32) | readU32BE(data[pos + 12 .. pos + 16]);
                break :blk std.math.cast(usize, @min(len64, @as(u64, rem))) orelse rem;
            } else if (box_len == 0)
                rem
            else
                box_len;

            const hdr_len: usize = if (box_len == 1) 16 else 8;
            if (actual_len < hdr_len or actual_len > rem) break;

            if (std.mem.eql(u8, box_type, "jp2h")) {
                const end_jp2h = pos + actual_len;
                var sub_pos = pos + hdr_len;
                while (sub_pos + 8 <= end_jp2h) {
                    const sub_len_raw = readU32BE(data[sub_pos .. sub_pos + 4]);
                    const sub_type = data[sub_pos + 4 .. sub_pos + 8];
                    const sub_rem = end_jp2h - sub_pos;
                    const sub_len: usize = if (sub_len_raw == 1 and sub_pos + 16 <= end_jp2h) blk: {
                        const len64 = (@as(u64, readU32BE(data[sub_pos + 8 .. sub_pos + 12])) << 32) | readU32BE(data[sub_pos + 12 .. sub_pos + 16]);
                        break :blk std.math.cast(usize, @min(len64, @as(u64, sub_rem))) orelse sub_rem;
                    } else if (sub_len_raw == 0)
                        sub_rem
                    else
                        sub_len_raw;
                    const sub_hdr_len: usize = if (sub_len_raw == 1) 16 else 8;
                    if (sub_len < sub_hdr_len or sub_len > sub_rem) break;
                    if (std.mem.eql(u8, sub_type, "ihdr") and sub_len >= sub_hdr_len + 14) {
                        const p_ihdr = sub_pos + sub_hdr_len;
                        const h = readU32BE(data[p_ihdr .. p_ihdr + 4]);
                        const w = readU32BE(data[p_ihdr + 4 .. p_ihdr + 8]);
                        const nc = readU16BE(data[p_ihdr + 8 .. p_ihdr + 10]);
                        return JpxHeader{
                            .width = w,
                            .height = h,
                            .channels = nc,
                        };
                    }
                    sub_pos += sub_len;
                }
            }
            pos += actual_len;
        }
    }

    // 2. Raw J2K codestream starting with SOC marker: 0xFF 0x4F
    if (data.len >= 4 and data[0] == 0xFF and data[1] == 0x4F) {
        var pos: usize = 2;
        while (pos + 4 <= data.len) {
            if (data[pos] == 0xFF and data[pos + 1] == 0x51) { // SIZ marker
                const siz_len = readU16BE(data[pos + 2 .. pos + 4]);
                if (siz_len >= 38 and siz_len <= data.len - pos - 2) {
                    const p = data[pos + 4 .. pos + 2 + siz_len];
                    const xsiz = readU32BE(p[2..6]);
                    const ysiz = readU32BE(p[6..10]);
                    const xosiz = readU32BE(p[10..14]);
                    const yosiz = readU32BE(p[14..18]);
                    const csiz = readU16BE(p[34..36]);
                    if (xsiz <= xosiz or ysiz <= yosiz) return null;
                    const w = xsiz - xosiz;
                    const h = ysiz - yosiz;
                    return JpxHeader{
                        .width = w,
                        .height = h,
                        .channels = csiz,
                    };
                }
            }
            if (data[pos] == 0xFF and (data[pos + 1] == 0xD9 or data[pos + 1] == 0x90)) break;
            pos += 1;
        }
    }

    return null;
}

// --------------------------------------------------------------------------
// MQ Binary Arithmetic Entropy Decoder (ITU-T T.800 Annex C)
// --------------------------------------------------------------------------

pub const MQState = struct {
    qe: u16,
    nmps: u8,
    nlps: u8,
    switch_flag: u8,
};

pub const MQ_STATES: [47]MQState = .{
    .{ .qe = 0x5601, .nmps = 1, .nlps = 1, .switch_flag = 1 },
    .{ .qe = 0x3401, .nmps = 2, .nlps = 6, .switch_flag = 0 },
    .{ .qe = 0x1801, .nmps = 3, .nlps = 9, .switch_flag = 0 },
    .{ .qe = 0x0AC1, .nmps = 4, .nlps = 12, .switch_flag = 0 },
    .{ .qe = 0x0521, .nmps = 5, .nlps = 29, .switch_flag = 0 },
    .{ .qe = 0x0221, .nmps = 38, .nlps = 33, .switch_flag = 0 },
    .{ .qe = 0x5601, .nmps = 7, .nlps = 6, .switch_flag = 1 },
    .{ .qe = 0x5401, .nmps = 8, .nlps = 14, .switch_flag = 0 },
    .{ .qe = 0x4801, .nmps = 9, .nlps = 14, .switch_flag = 0 },
    .{ .qe = 0x3801, .nmps = 10, .nlps = 14, .switch_flag = 0 },
    .{ .qe = 0x3001, .nmps = 11, .nlps = 17, .switch_flag = 0 },
    .{ .qe = 0x2401, .nmps = 12, .nlps = 18, .switch_flag = 0 },
    .{ .qe = 0x1C01, .nmps = 13, .nlps = 20, .switch_flag = 0 },
    .{ .qe = 0x1601, .nmps = 29, .nlps = 21, .switch_flag = 0 },
    .{ .qe = 0x5601, .nmps = 15, .nlps = 14, .switch_flag = 1 },
    .{ .qe = 0x5401, .nmps = 16, .nlps = 14, .switch_flag = 0 },
    .{ .qe = 0x5101, .nmps = 17, .nlps = 15, .switch_flag = 0 },
    .{ .qe = 0x4801, .nmps = 18, .nlps = 16, .switch_flag = 0 },
    .{ .qe = 0x3801, .nmps = 19, .nlps = 17, .switch_flag = 0 },
    .{ .qe = 0x3401, .nmps = 20, .nlps = 18, .switch_flag = 0 },
    .{ .qe = 0x3001, .nmps = 21, .nlps = 19, .switch_flag = 0 },
    .{ .qe = 0x2801, .nmps = 22, .nlps = 19, .switch_flag = 0 },
    .{ .qe = 0x2401, .nmps = 23, .nlps = 20, .switch_flag = 0 },
    .{ .qe = 0x2201, .nmps = 24, .nlps = 21, .switch_flag = 0 },
    .{ .qe = 0x1C01, .nmps = 25, .nlps = 22, .switch_flag = 0 },
    .{ .qe = 0x1801, .nmps = 26, .nlps = 23, .switch_flag = 0 },
    .{ .qe = 0x1601, .nmps = 27, .nlps = 24, .switch_flag = 0 },
    .{ .qe = 0x1401, .nmps = 28, .nlps = 25, .switch_flag = 0 },
    .{ .qe = 0x1201, .nmps = 29, .nlps = 26, .switch_flag = 0 },
    .{ .qe = 0x1101, .nmps = 30, .nlps = 27, .switch_flag = 0 },
    .{ .qe = 0x0AC1, .nmps = 31, .nlps = 28, .switch_flag = 0 },
    .{ .qe = 0x09C1, .nmps = 32, .nlps = 29, .switch_flag = 0 },
    .{ .qe = 0x08A1, .nmps = 33, .nlps = 30, .switch_flag = 0 },
    .{ .qe = 0x0521, .nmps = 34, .nlps = 31, .switch_flag = 0 },
    .{ .qe = 0x0441, .nmps = 35, .nlps = 32, .switch_flag = 0 },
    .{ .qe = 0x02A1, .nmps = 36, .nlps = 33, .switch_flag = 0 },
    .{ .qe = 0x0221, .nmps = 37, .nlps = 34, .switch_flag = 0 },
    .{ .qe = 0x0141, .nmps = 38, .nlps = 35, .switch_flag = 0 },
    .{ .qe = 0x0111, .nmps = 39, .nlps = 36, .switch_flag = 0 },
    .{ .qe = 0x0085, .nmps = 40, .nlps = 37, .switch_flag = 0 },
    .{ .qe = 0x0049, .nmps = 41, .nlps = 38, .switch_flag = 0 },
    .{ .qe = 0x0025, .nmps = 42, .nlps = 39, .switch_flag = 0 },
    .{ .qe = 0x0015, .nmps = 43, .nlps = 40, .switch_flag = 0 },
    .{ .qe = 0x0009, .nmps = 44, .nlps = 41, .switch_flag = 0 },
    .{ .qe = 0x0005, .nmps = 45, .nlps = 42, .switch_flag = 0 },
    .{ .qe = 0x0001, .nmps = 45, .nlps = 43, .switch_flag = 0 },
    .{ .qe = 0x5601, .nmps = 46, .nlps = 46, .switch_flag = 0 },
};

pub const Context = struct {
    mps: u1 = 0,
    state: u8 = 0,
};

pub const MQDecoder = struct {
    buf: []const u8,
    bp: usize = 0,
    c: u32 = 0,
    a: u16 = 0x8000,
    ct: i32 = 0,
    last_byte: u8 = 0,
    contexts: [19]Context = @splat(Context{}),

    pub fn init(buf: []const u8) MQDecoder {
        var dec = MQDecoder{
            .buf = buf,
        };
        dec.contexts[0].state = 4; // All zero neighbours
        dec.contexts[17].state = 3; // Run-length context
        dec.contexts[18].state = 46; // Uniform context

        if (buf.len > 0) {
            dec.c = @as(u32, buf[0]) << 16;
            dec.bp = 1;
            dec.last_byte = buf[0];
        } else {
            dec.c = 0xFF << 16;
        }

        dec.bytein();
        dec.c <<= 7;
        dec.ct -= 7;
        dec.a = 0x8000;
        return dec;
    }

    inline fn bytein(self: *MQDecoder) void {
        // ITU-T T.800 Fig. C.19: on 0xFF followed by b > 0x8F (marker),
        // keep bp parked before the marker and feed 0xFF00 continuously.
        if (self.bp < self.buf.len) {
            const b = self.buf[self.bp];
            if (self.last_byte == 0xFF) {
                if (b > 0x8F) {
                    self.c +%= 0xFF00;
                    self.ct = 8;
                } else {
                    self.bp += 1;
                    self.c +%= @as(u32, b) << 9;
                    self.ct = 7;
                    self.last_byte = b;
                }
            } else {
                self.bp += 1;
                self.c +%= @as(u32, b) << 8;
                self.ct = 8;
                self.last_byte = b;
            }
        } else {
            self.c +%= 0xFF00;
            self.ct = 8;
        }
    }

    inline fn renormd(self: *MQDecoder) void {
        while (self.a < 0x8000) {
            if (self.ct == 0) self.bytein();
            self.a <<= 1;
            self.c <<= 1;
            self.ct -= 1;
        }
    }

    pub inline fn decode(self: *MQDecoder, ctx_idx: usize) u1 {
        const ctx = &self.contexts[ctx_idx];
        const qe = MQ_STATES[ctx.state].qe;
        self.a -= qe;

        var d: u1 = 0;
        if ((self.c >> 16) < qe) {
            // LPS sub-interval: [0, Qe)
            if (self.a < qe) {
                // Conditional exchange: MPS
                self.a = qe;
                d = ctx.mps;
                ctx.state = MQ_STATES[ctx.state].nmps;
            } else {
                // LPS
                self.a = qe;
                d = 1 - ctx.mps;
                if (MQ_STATES[ctx.state].switch_flag != 0) {
                    ctx.mps = 1 - ctx.mps;
                }
                ctx.state = MQ_STATES[ctx.state].nlps;
            }
            self.renormd();
        } else {
            // MPS sub-interval: [Qe, A + Qe)
            self.c -= @as(u32, qe) << 16;
            if ((self.a & 0x8000) == 0) {
                if (self.a < qe) {
                    // Conditional exchange: LPS
                    d = 1 - ctx.mps;
                    if (MQ_STATES[ctx.state].switch_flag != 0) {
                        ctx.mps = 1 - ctx.mps;
                    }
                    ctx.state = MQ_STATES[ctx.state].nlps;
                } else {
                    // MPS
                    d = ctx.mps;
                    ctx.state = MQ_STATES[ctx.state].nmps;
                }
                self.renormd();
            } else {
                d = ctx.mps;
            }
        }
        return d;
    }
};

// --------------------------------------------------------------------------
// Packet Header Bit Reader
// --------------------------------------------------------------------------

pub const BitReader = struct {
    data: []const u8,
    byte_pos: usize = 0,
    bit_pos: u4 = 0,
    cur_byte: u8 = 0,
    at_ff: bool = false,

    pub fn init(data: []const u8) BitReader {
        return BitReader{ .data = data };
    }

    pub fn readBit(self: *BitReader) u1 {
        if (self.bit_pos == 0) {
            if (self.byte_pos >= self.data.len) return 0;
            const b = self.data[self.byte_pos];
            self.byte_pos += 1;
            if (self.at_ff) {
                self.bit_pos = 7;
                self.cur_byte = b;
                self.at_ff = (b == 0xFF);
            } else {
                self.bit_pos = 8;
                self.cur_byte = b;
                self.at_ff = (b == 0xFF);
            }
        }
        self.bit_pos -= 1;
        return @truncate((self.cur_byte >> @as(u3, @truncate(self.bit_pos))) & 1);
    }

    pub fn readBits(self: *BitReader, n: u5) u32 {
        var v: u32 = 0;
        var i: u5 = 0;
        while (i < n) : (i += 1) {
            v = (v << 1) | self.readBit();
        }
        return v;
    }

    pub fn alignByte(self: *BitReader) void {
        // ITU-T T.800 §B.10.1: if last byte consumed was 0xFF, skip the trailing bit-stuffed byte
        if (self.at_ff and self.byte_pos < self.data.len) {
            self.byte_pos += 1;
        }
        self.bit_pos = 0;
        self.at_ff = false;
    }
};

// --------------------------------------------------------------------------
// Tag Tree Structure (ITU-T T.800 Annex B.10.2)
// --------------------------------------------------------------------------

pub const TagTreeNode = struct {
    value: u32 = 0xFFFFFF,
    low: u32 = 0,
};

pub const TagTree = struct {
    width: u32,
    height: u32,
    levels: u32,
    nodes: []TagTreeNode,
    level_offsets: [16]usize,
    level_widths: [16]u32,
    level_heights: [16]u32,

    pub const empty = TagTree{
        .width = 0,
        .height = 0,
        .levels = 0,
        .nodes = &.{},
        .level_offsets = @splat(0),
        .level_widths = @splat(0),
        .level_heights = @splat(0),
    };

    pub fn create(allocator: std.mem.Allocator, w: u32, h: u32) !TagTree {
        if (w == 0 or h == 0) return TagTree.empty;

        var cur_w = w;
        var cur_h = h;
        var total_nodes: usize = 0;
        var num_levels: u32 = 0;
        var offsets: [16]usize = undefined;
        var widths: [16]u32 = undefined;
        var heights: [16]u32 = undefined;

        while (true) {
            offsets[num_levels] = total_nodes;
            widths[num_levels] = cur_w;
            heights[num_levels] = cur_h;
            const level_nodes = std.math.mul(usize, @as(usize, cur_w), @as(usize, cur_h)) catch return JpxError.CorruptedBitstream;
            total_nodes = std.math.add(usize, total_nodes, level_nodes) catch return JpxError.CorruptedBitstream;
            num_levels += 1;
            if (cur_w == 1 and cur_h == 1) break;
            cur_w = @intCast(ceilDivU64(cur_w, 2));
            cur_h = @intCast(ceilDivU64(cur_h, 2));
            if (num_levels >= 16) break;
        }

        const nodes = try allocator.alloc(TagTreeNode, total_nodes);
        @memset(nodes, TagTreeNode{});

        return TagTree{
            .width = w,
            .height = h,
            .levels = num_levels,
            .nodes = nodes,
            .level_offsets = offsets,
            .level_widths = widths,
            .level_heights = heights,
        };
    }

    pub fn deinit(self: *TagTree, allocator: std.mem.Allocator) void {
        if (self.nodes.len > 0) {
            allocator.free(self.nodes);
        }
    }

    pub fn decode(self: *TagTree, x: u32, y: u32, threshold: u32, reader: *BitReader) bool {
        if (self.levels == 0 or x >= self.width or y >= self.height) return false;

        var stack: [16]usize = undefined;
        var cur_x = x;
        var cur_y = y;
        var i: usize = 0;
        while (i < self.levels) : (i += 1) {
            const idx = self.level_offsets[i] + @as(usize, cur_y) * self.level_widths[i] + cur_x;
            stack[i] = idx;
            cur_x >>= 1;
            cur_y >>= 1;
        }

        var low: u32 = 0;
        var k = self.levels;
        while (k > 0) {
            k -= 1;
            const node_idx = stack[k];
            const node = &self.nodes[node_idx];
            if (low > node.low) {
                node.low = low;
            }
            while (node.low < threshold and node.low < node.value) {
                const bit = reader.readBit();
                if (bit == 1) {
                    node.value = node.low;
                } else {
                    node.low += 1;
                }
            }
            low = @min(node.low, node.value);
        }

        return self.nodes[stack[0]].value < threshold;
    }
};

// --------------------------------------------------------------------------
// Subband and Code-Block Definitions
// --------------------------------------------------------------------------

pub const SubbandType = enum(u2) {
    ll = 0,
    hl = 1,
    lh = 2,
    hh = 3,
};

pub const CodeBlock = struct {
    x0: u32 = 0,
    y0: u32 = 0,
    x1: u32 = 0,
    y1: u32 = 0,
    w: u32 = 0,
    h: u32 = 0,

    included: bool = false,
    zero_bp: u32 = 0,
    total_passes: u32 = 0,
    lblock: u32 = 3,
    data: std.ArrayList(u8) = .empty,

    coeffs: []i32 = &.{},

    pub fn deinit(self: *CodeBlock, allocator: std.mem.Allocator) void {
        self.data.deinit(allocator);
        if (self.coeffs.len > 0) allocator.free(self.coeffs);
    }
};

pub const Precinct = struct {
    cbx0: u32 = 0,
    cby0: u32 = 0,
    cbx1: u32 = 0,
    cby1: u32 = 0,
    incl_tree: TagTree = TagTree.empty,
    zero_bp_tree: TagTree = TagTree.empty,

    pub fn deinit(self: *Precinct, allocator: std.mem.Allocator) void {
        self.incl_tree.deinit(allocator);
        self.zero_bp_tree.deinit(allocator);
    }
};

pub const Subband = struct {
    subband_type: SubbandType,
    tbx0: u32 = 0,
    tby0: u32 = 0,
    tbx1: u32 = 0,
    tby1: u32 = 0,
    num_cblks_x: u32 = 0,
    num_cblks_y: u32 = 0,
    cblks: []CodeBlock = &.{},
    step_size: f32 = 1.0,
    k_max: u32 = 8,

    precincts: []Precinct = &.{},

    pub fn deinit(self: *Subband, allocator: std.mem.Allocator) void {
        for (self.cblks) |*cb| {
            cb.deinit(allocator);
        }
        if (self.cblks.len > 0) allocator.free(self.cblks);
        for (self.precincts) |*pr| {
            pr.deinit(allocator);
        }
        if (self.precincts.len > 0) allocator.free(self.precincts);
    }
};

pub const ResolutionLevel = struct {
    trx0: u32 = 0,
    try0: u32 = 0,
    trx1: u32 = 0,
    try1: u32 = 0,
    num_prec_x: u32 = 1,
    num_prec_y: u32 = 1,
    ppx: u8 = 15,
    ppy: u8 = 15,
    subbands: []Subband = &.{},

    pub fn deinit(self: *ResolutionLevel, allocator: std.mem.Allocator) void {
        for (self.subbands) |*sb| {
            sb.deinit(allocator);
        }
        if (self.subbands.len > 0) allocator.free(self.subbands);
    }
};

pub const TileComponent = struct {
    tcx0: u32 = 0,
    tcy0: u32 = 0,
    tcx1: u32 = 0,
    tcy1: u32 = 0,
    tcw: u32 = 0,
    tch: u32 = 0,
    resolutions: []ResolutionLevel = &.{},
    samples: []f32 = &.{},

    pub fn deinit(self: *TileComponent, allocator: std.mem.Allocator) void {
        for (self.resolutions) |*res| {
            res.deinit(allocator);
        }
        if (self.resolutions.len > 0) allocator.free(self.resolutions);
        if (self.samples.len > 0) allocator.free(self.samples);
    }
};

// --------------------------------------------------------------------------
// EBCOT Tier-1 Bit-Plane Decoder
// --------------------------------------------------------------------------

const SIG: u8 = 1;
const VISITED: u8 = 2;
const REFINED: u8 = 4;
const SIGN: u8 = 8;

fn getSigContext(flags: []const u8, stride: usize, x: usize, y: usize, sb_type: SubbandType) usize {
    const r0 = y * stride;
    const r1 = (y + 1) * stride;
    const r2 = (y + 2) * stride;

    const h0 = (flags[r1 + x] & SIG) != 0;
    const h1 = (flags[r1 + x + 2] & SIG) != 0;
    const v0 = (flags[r0 + x + 1] & SIG) != 0;
    const v1 = (flags[r2 + x + 1] & SIG) != 0;

    const d0 = (flags[r0 + x] & SIG) != 0;
    const d1 = (flags[r0 + x + 2] & SIG) != 0;
    const d2 = (flags[r2 + x] & SIG) != 0;
    const d3 = (flags[r2 + x + 2] & SIG) != 0;

    const h: usize = (if (h0) @as(usize, 1) else 0) + (if (h1) @as(usize, 1) else 0);
    const v: usize = (if (v0) @as(usize, 1) else 0) + (if (v1) @as(usize, 1) else 0);
    const d: usize = (if (d0) @as(usize, 1) else 0) + (if (d1) @as(usize, 1) else 0) + (if (d2) @as(usize, 1) else 0) + (if (d3) @as(usize, 1) else 0);

    if (sb_type == .ll or sb_type == .lh) {
        if (h == 2) return 8;
        if (h == 1) {
            if (v >= 1) return 7;
            if (d >= 1) return 6;
            return 5;
        }
        if (v == 2) return 4;
        if (v == 1) return 3;
        if (d >= 2) return 2;
        if (d == 1) return 1;
        return 0;
    } else if (sb_type == .hl) {
        if (v == 2) return 8;
        if (v == 1) {
            if (h >= 1) return 7;
            if (d >= 1) return 6;
            return 5;
        }
        if (h == 2) return 4;
        if (h == 1) return 3;
        if (d >= 2) return 2;
        if (d == 1) return 1;
        return 0;
    } else {
        const hv = h + v;
        if (d >= 3) return 8;
        if (d == 2) {
            if (hv >= 1) return 7;
            return 6;
        }
        if (d == 1) {
            if (hv >= 2) return 5;
            if (hv == 1) return 4;
            return 3;
        }
        if (hv >= 2) return 2;
        if (hv == 1) return 1;
        return 0;
    }
}

const SignContext = struct {
    ctx: usize,
    xor_bit: u1,
};

fn getSignContext(flags: []const u8, stride: usize, x: usize, y: usize) SignContext {
    const r0 = y * stride;
    const r1 = (y + 1) * stride;
    const r2 = (y + 2) * stride;

    const h0_sig = (flags[r1 + x] & SIG) != 0;
    const h1_sig = (flags[r1 + x + 2] & SIG) != 0;
    const h0_sign: i32 = if (h0_sig) (if ((flags[r1 + x] & SIGN) != 0) -1 else 1) else 0;
    const h1_sign: i32 = if (h1_sig) (if ((flags[r1 + x + 2] & SIGN) != 0) -1 else 1) else 0;
    const h = std.math.clamp(h0_sign + h1_sign, -1, 1);

    const v0_sig = (flags[r0 + x + 1] & SIG) != 0;
    const v1_sig = (flags[r2 + x + 1] & SIG) != 0;
    const v0_sign: i32 = if (v0_sig) (if ((flags[r0 + x + 1] & SIGN) != 0) -1 else 1) else 0;
    const v1_sign: i32 = if (v1_sig) (if ((flags[r2 + x + 1] & SIGN) != 0) -1 else 1) else 0;
    const v = std.math.clamp(v0_sign + v1_sign, -1, 1);

    if (h == 1) {
        if (v == 1) return .{ .ctx = 13, .xor_bit = 0 };
        if (v == 0) return .{ .ctx = 12, .xor_bit = 0 };
        return .{ .ctx = 11, .xor_bit = 0 };
    } else if (h == 0) {
        if (v == 1) return .{ .ctx = 10, .xor_bit = 0 };
        if (v == 0) return .{ .ctx = 9, .xor_bit = 0 };
        return .{ .ctx = 10, .xor_bit = 1 };
    } else {
        if (v == 1) return .{ .ctx = 11, .xor_bit = 1 };
        if (v == 0) return .{ .ctx = 12, .xor_bit = 1 };
        return .{ .ctx = 13, .xor_bit = 1 };
    }
}

fn decodeCodeBlock(
    cb: *CodeBlock,
    sb_type: SubbandType,
    k_max: u32,
    is_reversible: bool,
    allocator: std.mem.Allocator,
) !void {
    if (cb.data.items.len == 0 or cb.total_passes == 0 or cb.w == 0 or cb.h == 0) return;

    const cb_w: usize = cb.w;
    const cb_h: usize = cb.h;
    const coeff_count = std.math.mul(usize, cb_w, cb_h) catch return JpxError.CorruptedBitstream;
    if (cb.coeffs.len != coeff_count) {
        if (cb.coeffs.len > 0) allocator.free(cb.coeffs);
        cb.coeffs = try allocator.alloc(i32, coeff_count);
    }
    @memset(cb.coeffs, 0);

    var mq = MQDecoder.init(cb.data.items);
    const fstride: usize = cb_w + 2;
    const fheight: usize = cb_h + 2;
    const flags_len = std.math.mul(usize, fstride, fheight) catch return JpxError.CorruptedBitstream;

    var stack_flags: [66 * 66]u8 = undefined;
    var heap_flags: ?[]u8 = null;
    defer if (heap_flags) |hf| allocator.free(hf);

    const flags: []u8 = if (flags_len <= stack_flags.len)
        stack_flags[0..flags_len]
    else blk: {
        const hf = try allocator.alloc(u8, flags_len);
        heap_flags = hf;
        break :blk hf;
    };
    @memset(flags, 0);

    if (cb.zero_bp >= k_max) return;
    const start_bp: i32 = @intCast(k_max - 1 - cb.zero_bp);

    var passes_left = cb.total_passes;
    var bp: i32 = start_bp;

    var is_first_bp = true;
    while (passes_left > 0 and bp >= 0) {
        const bp_shift: u5 = @intCast(@min(@as(i32, 30), bp));

        // Pass 0: Significance Propagation Pass (skip on first bitplane)
        if (!is_first_bp and passes_left > 0) {
            passes_left -= 1;
            var y0: usize = 0;
            while (y0 < cb_h) : (y0 += 4) {
                var x: usize = 0;
                while (x < cb_w) : (x += 1) {
                    var dy: usize = 0;
                    while (dy < 4 and y0 + dy < cb_h) : (dy += 1) {
                        const y = y0 + dy;
                        const r0 = y * fstride;
                        const r1 = (y + 1) * fstride;
                        const r2 = (y + 2) * fstride;
                        if ((flags[r1 + x + 1] & SIG) == 0) {
                            const has_sig_neighbor = (flags[r0 + x] | flags[r0 + x + 1] | flags[r0 + x + 2] |
                                flags[r1 + x] | flags[r1 + x + 2] |
                                flags[r2 + x] | flags[r2 + x + 1] | flags[r2 + x + 2]) & SIG != 0;

                            if (has_sig_neighbor) {
                                const ctx = getSigContext(flags, fstride, x, y, sb_type);
                                const d = mq.decode(ctx);
                                flags[r1 + x + 1] |= VISITED;
                                if (d == 1) {
                                    flags[r1 + x + 1] |= SIG;
                                    const s_info = getSignContext(flags, fstride, x, y);
                                    const sign_bit = mq.decode(s_info.ctx) ^ s_info.xor_bit;
                                    flags[r1 + x + 1] |= (@as(u8, sign_bit) << 3);
                                    cb.coeffs[y * cb_w + x] = @as(i32, 1) << bp_shift;
                                }
                            }
                        }
                    }
                }
            }
        }

        // Pass 1: Magnitude Refinement Pass (skip on first bitplane)
        if (!is_first_bp and passes_left > 0) {
            passes_left -= 1;
            var y0: usize = 0;
            while (y0 < cb_h) : (y0 += 4) {
                var x: usize = 0;
                while (x < cb_w) : (x += 1) {
                    var dy: usize = 0;
                    while (dy < 4 and y0 + dy < cb_h) : (dy += 1) {
                        const y = y0 + dy;
                        const r0 = y * fstride;
                        const r1 = (y + 1) * fstride;
                        const r2 = (y + 2) * fstride;
                        if ((flags[r1 + x + 1] & SIG) != 0 and (flags[r1 + x + 1] & VISITED) == 0) {
                            const is_first_refine = (flags[r1 + x + 1] & REFINED) == 0;
                            var ctx: usize = 16;
                            if (is_first_refine) {
                                const has_sig_neighbor = (flags[r0 + x] | flags[r0 + x + 1] | flags[r0 + x + 2] |
                                    flags[r1 + x] | flags[r1 + x + 2] |
                                    flags[r2 + x] | flags[r2 + x + 1] | flags[r2 + x + 2]) & SIG != 0;
                                ctx = if (has_sig_neighbor) 15 else 14;
                                flags[r1 + x + 1] |= REFINED;
                            }
                            const bit = mq.decode(ctx);
                            if (bit == 1) {
                                cb.coeffs[y * cb_w + x] |= @as(i32, 1) << bp_shift;
                            }
                        }
                    }
                }
            }
        }

        // Pass 2: Cleanup Pass
        if (passes_left > 0) {
            passes_left -= 1;
            var y0: usize = 0;
            while (y0 < cb_h) : (y0 += 4) {
                var x: usize = 0;
                while (x < cb_w) : (x += 1) {
                    var start_dy: usize = 0;
                    if (y0 + 4 <= cb_h) {
                        const row0 = y0 * fstride;
                        const row1 = (y0 + 1) * fstride;
                        const row2 = (y0 + 2) * fstride;
                        const row3 = (y0 + 3) * fstride;
                        const row4 = (y0 + 4) * fstride;
                        const row5 = (y0 + 5) * fstride;

                        const can_rl = (flags[row1 + x + 1] | flags[row2 + x + 1] | flags[row3 + x + 1] | flags[row4 + x + 1]) & (SIG | VISITED) == 0 and
                            (flags[row0 + x] | flags[row0 + x + 1] | flags[row0 + x + 2] |
                                flags[row1 + x] | flags[row1 + x + 2] |
                                flags[row2 + x] | flags[row2 + x + 2] |
                                flags[row3 + x] | flags[row3 + x + 2] |
                                flags[row4 + x] | flags[row4 + x + 2] |
                                flags[row5 + x] | flags[row5 + x + 1] | flags[row5 + x + 2]) & SIG == 0;

                        if (can_rl) {
                            const rl_bit = mq.decode(17);
                            if (rl_bit == 0) {
                                continue;
                            } else {
                                const idx_b0 = mq.decode(18);
                                const idx_b1 = mq.decode(18);
                                const first_sig_idx: usize = (@as(usize, idx_b0) << 1) | idx_b1;

                                const y = y0 + first_sig_idx;
                                const f_idx = (y + 1) * fstride + x + 1;
                                flags[f_idx] |= SIG;
                                const s_info = getSignContext(flags, fstride, x, y);
                                const sign_bit = mq.decode(s_info.ctx) ^ s_info.xor_bit;
                                flags[f_idx] |= (@as(u8, sign_bit) << 3);
                                cb.coeffs[y * cb_w + x] = @as(i32, 1) << bp_shift;

                                start_dy = first_sig_idx + 1;
                            }
                        }
                    }

                    var dy = start_dy;
                    while (dy < 4 and y0 + dy < cb_h) : (dy += 1) {
                        const y = y0 + dy;
                        const f_idx = (y + 1) * fstride + x + 1;
                        if ((flags[f_idx] & (SIG | VISITED)) == 0) {
                            const ctx = getSigContext(flags, fstride, x, y, sb_type);
                            const d = mq.decode(ctx);
                            if (d == 1) {
                                flags[f_idx] |= SIG;
                                const s_info = getSignContext(flags, fstride, x, y);
                                const sign_bit = mq.decode(s_info.ctx) ^ s_info.xor_bit;
                                flags[f_idx] |= (@as(u8, sign_bit) << 3);
                                cb.coeffs[y * cb_w + x] = @as(i32, 1) << bp_shift;
                            }
                        }
                    }
                }
            }
        }

        // Clear visited flags
        for (0..cb_h) |y| {
            const row_off = (y + 1) * fstride;
            for (0..cb_w) |x| {
                flags[row_off + x + 1] &= ~VISITED;
            }
        }

        is_first_bp = false;
        bp -= 1;
    }

    // Apply signs and midpoint reconstruction for irreversible wavelet:
    // `bp` now points to the highest undecoded bitplane (0.5 * 2^last_decoded_bp), or -1 if bp 0 was decoded.
    for (0..cb_h) |y| {
        const row_off = (y + 1) * fstride;
        for (0..cb_w) |x| {
            var val = cb.coeffs[y * cb_w + x];
            if (val > 0 and !is_reversible and bp >= 0 and bp <= 30) {
                val |= (@as(i32, 1) << @as(u5, @intCast(bp)));
            }
            if ((flags[row_off + x + 1] & SIGN) != 0) {
                val = -val;
            }
            cb.coeffs[y * cb_w + x] = val;
        }
    }
}

// --------------------------------------------------------------------------
// 2D Inverse Discrete Wavelet Transform (IDWT)
// --------------------------------------------------------------------------

inline fn clampIndex(idx: i64, len: usize) usize {
    if (len == 0) return 0;
    if (idx <= 0) return 0;
    const uidx = @as(usize, @intCast(idx));
    return if (uidx < len) uidx else len - 1;
}

inline fn safeFloatToI64(v: f32) i64 {
    if (!std.math.isFinite(v)) return 0;
    const clamped = std.math.clamp(std.math.round(v), -1.0e15, 1.0e15);
    return @intFromFloat(clamped);
}

fn idwt1D53(out: []f32, low: []const f32, high: []const f32, cas: u1, s_slice: []i64, d_slice: []i64) void {
    const total_len = out.len;
    if (total_len == 0) return;
    if (total_len == 1) {
        if (cas == 0) {
            out[0] = if (low.len > 0) low[0] else 0.0;
        } else {
            out[0] = if (high.len > 0) @floatFromInt(safeFloatToI64(high[0]) >> 1) else 0.0;
        }
        return;
    }

    const n_low = low.len;
    const n_high = high.len;

    for (low, 0..) |v, i| s_slice[i] = safeFloatToI64(v);
    for (high, 0..) |v, i| d_slice[i] = safeFloatToI64(v);

    if (cas == 0) {
        for (0..n_low) |n| {
            const ni: i64 = @intCast(n);
            const d_prev = if (n_high > 0) d_slice[clampIndex(ni - 1, n_high)] else 0;
            const d_curr = if (n_high > 0) d_slice[clampIndex(ni, n_high)] else 0;
            s_slice[n] -|= (d_prev +| d_curr +| 2) >> 2;
        }
        for (0..n_high) |n| {
            const ni: i64 = @intCast(n);
            const s_curr = if (n_low > 0) s_slice[clampIndex(ni, n_low)] else 0;
            const s_next = if (n_low > 0) s_slice[clampIndex(ni + 1, n_low)] else 0;
            d_slice[n] +|= (s_curr +| s_next) >> 1;
        }
        for (0..total_len) |k| {
            out[k] = if ((k & 1) == 0) @floatFromInt(s_slice[k >> 1]) else @floatFromInt(d_slice[k >> 1]);
        }
    } else {
        for (0..n_low) |n| {
            const ni: i64 = @intCast(n);
            const d_curr = if (n_high > 0) d_slice[clampIndex(ni, n_high)] else 0;
            const d_next = if (n_high > 0) d_slice[clampIndex(ni + 1, n_high)] else 0;
            s_slice[n] -|= (d_curr +| d_next +| 2) >> 2;
        }
        for (0..n_high) |n| {
            const ni: i64 = @intCast(n);
            const s_prev = if (n_low > 0) s_slice[clampIndex(ni - 1, n_low)] else 0;
            const s_curr = if (n_low > 0) s_slice[clampIndex(ni, n_low)] else 0;
            d_slice[n] +|= (s_prev +| s_curr) >> 1;
        }
        for (0..total_len) |k| {
            out[k] = if ((k & 1) == 0) @floatFromInt(d_slice[k >> 1]) else @floatFromInt(s_slice[k >> 1]);
        }
    }
}

fn idwt1D97(out: []f32, low: []const f32, high: []const f32, cas: u1, s_slice: []f32, d_slice: []f32) void {
    const total_len = out.len;
    if (total_len == 0) return;
    if (total_len == 1) {
        if (cas == 0) {
            out[0] = if (low.len > 0) low[0] else 0.0;
        } else {
            out[0] = if (high.len > 0) high[0] * 0.5 else 0.0;
        }
        return;
    }

    const n_low = low.len;
    const n_high = high.len;

    const K: f32 = 1.230174104914001;
    const inv_K: f32 = 1.0 / K;
    const delta: f32 = 0.4435068522;
    const gamma: f32 = 0.8829110762;
    const beta: f32 = -0.05298011854;
    const alpha: f32 = -1.586134342;

    for (low, 0..) |v, i| s_slice[i] = v * K;
    for (high, 0..) |v, i| d_slice[i] = v * inv_K;

    if (cas == 0) {
        for (0..n_low) |n| {
            const ni: i64 = @intCast(n);
            const d_prev = if (n_high > 0) d_slice[clampIndex(ni - 1, n_high)] else 0.0;
            const d_curr = if (n_high > 0) d_slice[clampIndex(ni, n_high)] else 0.0;
            s_slice[n] -= delta * (d_prev + d_curr);
        }
        for (0..n_high) |n| {
            const ni: i64 = @intCast(n);
            const s_curr = if (n_low > 0) s_slice[clampIndex(ni, n_low)] else 0.0;
            const s_next = if (n_low > 0) s_slice[clampIndex(ni + 1, n_low)] else 0.0;
            d_slice[n] -= gamma * (s_curr + s_next);
        }
        for (0..n_low) |n| {
            const ni: i64 = @intCast(n);
            const d_prev = if (n_high > 0) d_slice[clampIndex(ni - 1, n_high)] else 0.0;
            const d_curr = if (n_high > 0) d_slice[clampIndex(ni, n_high)] else 0.0;
            s_slice[n] -= beta * (d_prev + d_curr);
        }
        for (0..n_high) |n| {
            const ni: i64 = @intCast(n);
            const s_curr = if (n_low > 0) s_slice[clampIndex(ni, n_low)] else 0.0;
            const s_next = if (n_low > 0) s_slice[clampIndex(ni + 1, n_low)] else 0.0;
            d_slice[n] -= alpha * (s_curr + s_next);
        }
        for (0..total_len) |k| {
            out[k] = if ((k & 1) == 0) s_slice[k >> 1] else d_slice[k >> 1];
        }
    } else {
        for (0..n_low) |n| {
            const ni: i64 = @intCast(n);
            const d_curr = if (n_high > 0) d_slice[clampIndex(ni, n_high)] else 0.0;
            const d_next = if (n_high > 0) d_slice[clampIndex(ni + 1, n_high)] else 0.0;
            s_slice[n] -= delta * (d_curr + d_next);
        }
        for (0..n_high) |n| {
            const ni: i64 = @intCast(n);
            const s_prev = if (n_low > 0) s_slice[clampIndex(ni - 1, n_low)] else 0.0;
            const s_curr = if (n_low > 0) s_slice[clampIndex(ni, n_low)] else 0.0;
            d_slice[n] -= gamma * (s_prev + s_curr);
        }
        for (0..n_low) |n| {
            const ni: i64 = @intCast(n);
            const d_curr = if (n_high > 0) d_slice[clampIndex(ni, n_high)] else 0.0;
            const d_next = if (n_high > 0) d_slice[clampIndex(ni + 1, n_high)] else 0.0;
            s_slice[n] -= beta * (d_curr + d_next);
        }
        for (0..n_high) |n| {
            const ni: i64 = @intCast(n);
            const s_prev = if (n_low > 0) s_slice[clampIndex(ni - 1, n_low)] else 0.0;
            const s_curr = if (n_low > 0) s_slice[clampIndex(ni, n_low)] else 0.0;
            d_slice[n] -= alpha * (s_prev + s_curr);
        }
        for (0..total_len) |k| {
            out[k] = if ((k & 1) == 0) d_slice[k >> 1] else s_slice[k >> 1];
        }
    }
}

// --------------------------------------------------------------------------
// Full Codestream Parser and Multi-Tile Decoder
// --------------------------------------------------------------------------

pub const TilePart = struct {
    isot: u16,
    tpsot: u8,
    data: []const u8,
};

fn parsePacket(
    rlevel: *ResolutionLevel,
    layer_idx: usize,
    prec_idx: usize,
    scod: u8,
    bit_reader: *BitReader,
    pkt_cblks: *std.ArrayList(*CodeBlock),
    pkt_lens: *std.ArrayList(u32),
    allocator: std.mem.Allocator,
) !void {
    // Optional SOP marker (ITU-T T.800 §A.8.1): FF 91 00 04 <Nsop:u16>
    if ((scod & 0x02) != 0 and bit_reader.byte_pos + 6 <= bit_reader.data.len and
        bit_reader.data[bit_reader.byte_pos] == 0xFF and
        bit_reader.data[bit_reader.byte_pos + 1] == 0x91 and
        bit_reader.data[bit_reader.byte_pos + 2] == 0x00 and
        bit_reader.data[bit_reader.byte_pos + 3] == 0x04)
    {
        bit_reader.byte_pos += 6;
    }

    const is_present = bit_reader.readBit();
    if (is_present == 0) {
        bit_reader.alignByte();
        // EPH marker (ITU-T T.800 §A.8.2): FF 92 follows EVERY packet header when Scod & 0x04
        if ((scod & 0x04) != 0 and bit_reader.byte_pos + 2 <= bit_reader.data.len and
            bit_reader.data[bit_reader.byte_pos] == 0xFF and
            bit_reader.data[bit_reader.byte_pos + 1] == 0x92)
        {
            bit_reader.byte_pos += 2;
        }
        return;
    }

    pkt_cblks.clearRetainingCapacity();
    pkt_lens.clearRetainingCapacity();

    for (rlevel.subbands) |*sb| {
        if (prec_idx >= sb.precincts.len) continue;
        const pr = &sb.precincts[prec_idx];
        var cby = pr.cby0;
        while (cby < pr.cby1) : (cby += 1) {
            var cbx = pr.cbx0;
            while (cbx < pr.cbx1) : (cbx += 1) {
                const cb = &sb.cblks[@as(usize, cby) * sb.num_cblks_x + cbx];
                const lx = cbx - pr.cbx0;
                const ly = cby - pr.cby0;

                if (!cb.included) {
                    const is_incl = pr.incl_tree.decode(lx, ly, @as(u32, @intCast(layer_idx)) + 1, bit_reader);
                    if (!is_incl) continue;

                    cb.included = true;
                    var z_val: u32 = 0;
                    while (z_val < 64) : (z_val += 1) {
                        if (pr.zero_bp_tree.decode(lx, ly, z_val + 1, bit_reader)) break;
                    }
                    cb.zero_bp = z_val;
                } else {
                    if (bit_reader.readBit() == 0) continue;
                }

                // ITU-T T.800 Table B.4: Number of coding passes
                var passes: u32 = 1;
                if (bit_reader.readBit() == 0) {
                    passes = 1;
                } else if (bit_reader.readBit() == 0) {
                    passes = 2;
                } else {
                    const next2 = bit_reader.readBits(2);
                    if (next2 < 3) {
                        passes = 3 + next2;
                    } else {
                        const next5 = bit_reader.readBits(5);
                        if (next5 < 31) {
                            passes = 6 + next5;
                        } else {
                            passes = 37 + bit_reader.readBits(7);
                        }
                    }
                }
                cb.total_passes +|= passes;

                while (bit_reader.readBit() == 1) {
                    cb.lblock += 1;
                    if (cb.lblock > 31) return JpxError.CorruptedBitstream;
                }

                const floor_log2: u32 = if (passes <= 1) 0 else @as(u32, 31 - @clz(passes));
                const len_bits_u32 = cb.lblock + floor_log2;
                if (len_bits_u32 > 31) return JpxError.CorruptedBitstream;
                const data_len = bit_reader.readBits(@intCast(len_bits_u32));

                if (data_len > 0) {
                    try pkt_cblks.append(allocator, cb);
                    try pkt_lens.append(allocator, data_len);
                }
            }
        }
    }

    bit_reader.alignByte();
    if ((scod & 0x04) != 0 and bit_reader.byte_pos + 2 <= bit_reader.data.len and
        bit_reader.data[bit_reader.byte_pos] == 0xFF and
        bit_reader.data[bit_reader.byte_pos + 1] == 0x92)
    {
        bit_reader.byte_pos += 2;
    }

    // Read packet body bytes
    for (pkt_cblks.items, pkt_lens.items) |cb, dlen| {
        const rem = bit_reader.data.len - bit_reader.byte_pos;
        if (dlen <= rem) {
            const chunk = bit_reader.data[bit_reader.byte_pos .. bit_reader.byte_pos + dlen];
            try cb.data.appendSlice(allocator, chunk);
            bit_reader.byte_pos += dlen;
        } else {
            if (rem > 0) {
                try cb.data.appendSlice(allocator, bit_reader.data[bit_reader.byte_pos..]);
                bit_reader.byte_pos = bit_reader.data.len;
            }
            break;
        }
    }
}

pub fn decode(allocator: std.mem.Allocator, data: []const u8) !Image {
    var codestream = data;
    var has_alpha = false;

    // 1. Box unwrap if JP2 (and inspect cdef for explicit opacity channel)
    if (data.len >= 12 and std.mem.startsWith(u8, data, "\x00\x00\x00\x0c\x6a\x50\x20\x20\x0d\x0a\x87\x0a")) {
        var pos: usize = 12;
        while (pos + 8 <= data.len) {
            const blen = readU32BE(data[pos .. pos + 4]);
            const btype = data[pos + 4 .. pos + 8];
            const rem = data.len - pos;
            const actual_len: usize = if (blen == 1 and pos + 16 <= data.len) blk: {
                const len64 = (@as(u64, readU32BE(data[pos + 8 .. pos + 12])) << 32) | readU32BE(data[pos + 12 .. pos + 16]);
                break :blk std.math.cast(usize, @min(len64, @as(u64, rem))) orelse rem;
            } else if (blen == 0)
                rem
            else
                blen;

            const hdr_len: usize = if (blen == 1) 16 else 8;
            if (actual_len < hdr_len or actual_len > rem) break;

            if (std.mem.eql(u8, btype, "jp2h")) {
                const end_jp2h = pos + actual_len;
                var sub_pos = pos + hdr_len;
                while (sub_pos + 8 <= end_jp2h) {
                    const slen_raw = readU32BE(data[sub_pos .. sub_pos + 4]);
                    const stype = data[sub_pos + 4 .. sub_pos + 8];
                    const srem = end_jp2h - sub_pos;
                    const slen: usize = if (slen_raw == 1 and sub_pos + 16 <= end_jp2h) blk: {
                        const len64 = (@as(u64, readU32BE(data[sub_pos + 8 .. sub_pos + 12])) << 32) | readU32BE(data[sub_pos + 12 .. sub_pos + 16]);
                        break :blk std.math.cast(usize, @min(len64, @as(u64, srem))) orelse srem;
                    } else if (slen_raw == 0)
                        srem
                    else
                        slen_raw;
                    const shdr_len: usize = if (slen_raw == 1) 16 else 8;
                    if (slen < shdr_len or slen > srem) break;
                    if (std.mem.eql(u8, stype, "cdef") and slen >= shdr_len + 2) {
                        const n_defs = readU16BE(data[sub_pos + shdr_len .. sub_pos + shdr_len + 2]);
                        var d_off = sub_pos + shdr_len + 2;
                        for (0..n_defs) |_| {
                            if (d_off + 6 > sub_pos + slen) break;
                            const ch_type = readU16BE(data[d_off + 2 .. d_off + 4]);
                            if (ch_type == 1 or ch_type == 2) has_alpha = true;
                            d_off += 6;
                        }
                    }
                    sub_pos += slen;
                }
            } else if (std.mem.eql(u8, btype, "jp2c")) {
                const end = pos + actual_len;
                codestream = data[pos + hdr_len .. end];
                break;
            }
            pos += actual_len;
        }
    }

    if (codestream.len < 2 or codestream[0] != 0xFF or codestream[1] != 0x4F) {
        return JpxError.InvalidMarker;
    }

    // 2. Parse main header (until first SOT)
    var xsiz: u32 = 0;
    var ysiz: u32 = 0;
    var xosiz: u32 = 0;
    var yosiz: u32 = 0;
    var tile_w: u32 = 0;
    var tile_h: u32 = 0;
    var xto: u32 = 0;
    var yto: u32 = 0;
    var num_comps: u16 = 0;
    var comp_bpc: [16]u8 = @splat(8);
    var comp_signed: [16]bool = @splat(false);
    var comp_xr: [16]u8 = @splat(1);
    var comp_yr: [16]u8 = @splat(1);

    var scod: u8 = 0;
    var num_layers: u16 = 1;
    var prog_order: u8 = 0;
    var mct: u8 = 0;
    var num_levels: u8 = 5;
    var cblk_w_exp: u8 = 3;
    var cblk_h_exp: u8 = 3;
    var wavelet: u8 = 0;
    var prec_ppx: [21]u8 = @splat(15);
    var prec_ppy: [21]u8 = @splat(15);

    var quant_style: u8 = 0;
    var guard_bits: u8 = 2;
    var qcd_eps_raw: [64]u8 = @splat(8);
    var qcd_mu_raw: [64]u16 = @splat(0);
    var qcd_count: usize = 0;

    var tile_parts: std.ArrayList(TilePart) = .empty;
    defer tile_parts.deinit(allocator);

    var p: usize = 2;
    var first_sot_found = false;

    while (p + 2 <= codestream.len) {
        if (codestream[p] != 0xFF) {
            p += 1;
            continue;
        }
        const m = codestream[p + 1];
        if (m == 0xD9) break; // EOC

        if (m == 0x90) { // SOT
            first_sot_found = true;
            if (p + 12 > codestream.len) break;
            const psot = readU32BE(codestream[p + 6 .. p + 10]);
            const isot = readU16BE(codestream[p + 4 .. p + 6]);
            const tpsot = codestream[p + 10];

            const sot_end: usize = if (psot > 0) blk: {
                if (psot < 12) return JpxError.CorruptedBitstream;
                break :blk p + @min(codestream.len - p, @as(usize, psot));
            } else codestream.len;

            // Locate SOD marker by walking tile-part header marker segments cleanly
            var sp = p + 12;
            var sod_found = false;
            while (sp + 2 <= sot_end) {
                if (codestream[sp] != 0xFF) {
                    sp += 1;
                    continue;
                }
                const tm = codestream[sp + 1];
                if (tm == 0x93) { // SOD
                    sp += 2;
                    sod_found = true;
                    break;
                }
                if (tm == 0xD9) break; // EOC
                if (sp + 4 > sot_end) break;
                const tmlen = @as(usize, readU16BE(codestream[sp + 2 .. sp + 4]));
                if (tmlen < 2 or sp + 2 + tmlen > sot_end) break;
                sp += 2 + tmlen;
            }

            if (sod_found and sp <= sot_end) {
                try tile_parts.append(allocator, .{
                    .isot = isot,
                    .tpsot = tpsot,
                    .data = codestream[sp..sot_end],
                });
            }

            if (psot > 0) {
                p = sot_end;
                continue;
            } else {
                break;
            }
        }

        if (!first_sot_found) {
            if (p + 4 > codestream.len) break;
            const mlen = @as(usize, readU16BE(codestream[p + 2 .. p + 4]));
            if (mlen < 2) return JpxError.CorruptedBitstream;
            const seg_end = p + @min(codestream.len - p, 2 + mlen);
            const payload = codestream[p + 4 .. seg_end];

            if (m == 0x51) { // SIZ
                if (payload.len >= 36) {
                    xsiz = readU32BE(payload[2..6]);
                    ysiz = readU32BE(payload[6..10]);
                    xosiz = readU32BE(payload[10..14]);
                    yosiz = readU32BE(payload[14..18]);
                    tile_w = readU32BE(payload[18..22]);
                    tile_h = readU32BE(payload[22..26]);
                    xto = readU32BE(payload[26..30]);
                    yto = readU32BE(payload[30..34]);
                    num_comps = readU16BE(payload[34..36]);
                    if (num_comps > 16) return JpxError.UnsupportedComponents;
                    for (0..num_comps) |ci| {
                        const off = 36 + ci * 3;
                        if (off + 3 > payload.len) return JpxError.CorruptedBitstream;
                        const ssiz = payload[off];
                        const bpc = (ssiz & 0x7F) + 1;
                        if (bpc > 38) return JpxError.CorruptedBitstream;
                        comp_bpc[ci] = bpc;
                        comp_signed[ci] = (ssiz & 0x80) != 0;
                        comp_xr[ci] = payload[off + 1];
                        comp_yr[ci] = payload[off + 2];
                        if (comp_xr[ci] == 0 or comp_yr[ci] == 0) return JpxError.CorruptedBitstream;
                    }
                }
            } else if (m == 0x52) { // COD
                if (payload.len >= 10) {
                    scod = payload[0];
                    prog_order = payload[1];
                    num_layers = readU16BE(payload[2..4]);
                    mct = payload[4];
                    num_levels = payload[5];
                    cblk_w_exp = payload[6];
                    cblk_h_exp = payload[7];
                    wavelet = payload[9];
                    @memset(&prec_ppx, 15);
                    @memset(&prec_ppy, 15);
                    if ((scod & 0x01) != 0) {
                        var r_i: usize = 0;
                        while (r_i <= num_levels and r_i < prec_ppx.len and 10 + r_i < payload.len) : (r_i += 1) {
                            const pbyte = payload[10 + r_i];
                            prec_ppx[r_i] = pbyte & 0x0F;
                            prec_ppy[r_i] = pbyte >> 4;
                        }
                    }
                }
            } else if (m == 0x5C) { // QCD
                if (payload.len >= 1) {
                    const sqcd = payload[0];
                    quant_style = sqcd & 0x1F;
                    guard_bits = @truncate(sqcd >> 5);
                    if (quant_style > 2) return JpxError.CorruptedBitstream;
                    const sub_entries = if (quant_style == 0) payload.len - 1 else (payload.len - 1) / 2;
                    qcd_count = @min(sub_entries, 64);
                    for (0..qcd_count) |b_idx| {
                        if (quant_style == 0) {
                            qcd_eps_raw[b_idx] = @truncate(payload[1 + b_idx] >> 3);
                            qcd_mu_raw[b_idx] = 0;
                        } else {
                            const val = readU16BE(payload[1 + b_idx * 2 .. 3 + b_idx * 2]);
                            qcd_eps_raw[b_idx] = @truncate(val >> 11);
                            qcd_mu_raw[b_idx] = val & 0x7FF;
                        }
                    }
                }
            }
            p = seg_end;
        } else {
            p += 1;
        }
    }

    if (xsiz <= xosiz or ysiz <= yosiz or num_comps == 0) {
        return JpxError.CorruptedBitstream;
    }
    if (num_comps > 16) {
        return JpxError.UnsupportedComponents;
    }
    if (prog_order > 4) {
        return JpxError.UnsupportedProgressionOrder;
    }
    if (num_layers == 0 or num_levels > 20 or wavelet > 1 or cblk_w_exp > 8 or cblk_h_exp > 8 or (@as(u16, cblk_w_exp) + @as(u16, cblk_h_exp)) > 8) {
        return JpxError.CorruptedBitstream;
    }

    const img_w: u32 = xsiz - xosiz;
    const img_h: u32 = ysiz - yosiz;
    if (tile_w == 0) {
        tile_w = img_w;
        xto = xosiz;
    }
    if (tile_h == 0) {
        tile_h = img_h;
        yto = yosiz;
    }
    if (xto > xosiz or yto > yosiz) return JpxError.CorruptedBitstream;
    if (@as(u64, xto) + @as(u64, tile_w) <= @as(u64, xosiz) or
        @as(u64, yto) + @as(u64, tile_h) <= @as(u64, yosiz))
    {
        return JpxError.CorruptedBitstream;
    }

    const num_tiles_x_u64 = ceilDivU64(@as(u64, xsiz) - @as(u64, xto), @as(u64, tile_w));
    const num_tiles_y_u64 = ceilDivU64(@as(u64, ysiz) - @as(u64, yto), @as(u64, tile_h));
    const num_tiles_x = std.math.cast(u32, num_tiles_x_u64) orelse return JpxError.CorruptedBitstream;
    const num_tiles_y = std.math.cast(u32, num_tiles_y_u64) orelse return JpxError.CorruptedBitstream;
    const total_tiles = std.math.mul(usize, num_tiles_x, num_tiles_y) catch return JpxError.CorruptedBitstream;
    if (total_tiles == 0 or total_tiles > 65535) return JpxError.CorruptedBitstream;

    const is_reversible = (wavelet == 1);

    // Output buffer
    const out_comps: u8 = @intCast(num_comps);
    const total_pixels = std.math.mul(usize, img_w, img_h) catch return JpxError.CorruptedBitstream;
    const out_bytes = std.math.mul(usize, total_pixels, out_comps) catch return JpxError.CorruptedBitstream;
    const out_data = try allocator.alloc(u8, out_bytes);
    errdefer allocator.free(out_data);
    @memset(out_data, 0);

    // Group tile-parts per tile
    const tile_part_lists = try allocator.alloc(std.ArrayList(TilePart), total_tiles);
    defer {
        for (tile_part_lists) |*list| list.deinit(allocator);
        allocator.free(tile_part_lists);
    }
    for (tile_part_lists) |*list| list.* = .empty;

    for (tile_parts.items) |part| {
        if (part.isot < total_tiles) {
            try tile_part_lists[part.isot].append(allocator, part);
        }
    }

    // Decode each tile
    var t_idx: usize = 0;
    while (t_idx < total_tiles) : (t_idx += 1) {
        const parts = tile_part_lists[t_idx].items;
        if (parts.len == 0) continue;

        // Sort parts by tpsot
        const sorted_parts = try allocator.dupe(TilePart, parts);
        defer allocator.free(sorted_parts);
        std.mem.sort(TilePart, sorted_parts, {}, struct {
            fn lessThan(_: void, a: TilePart, b: TilePart) bool {
                return a.tpsot < b.tpsot;
            }
        }.lessThan);

        // Concatenate tile-part streams into a single contiguous tile buffer
        var total_tile_bytes: usize = 0;
        for (sorted_parts) |sp| {
            total_tile_bytes = std.math.add(usize, total_tile_bytes, sp.data.len) catch return JpxError.CorruptedBitstream;
        }
        const tile_stream = try allocator.alloc(u8, total_tile_bytes);
        defer allocator.free(tile_stream);

        var cur_off: usize = 0;
        for (sorted_parts) |sp| {
            @memcpy(tile_stream[cur_off .. cur_off + sp.data.len], sp.data);
            cur_off += sp.data.len;
        }

        const tile_gx: u64 = t_idx % num_tiles_x;
        const tile_gy: u64 = t_idx / num_tiles_x;
        const tx0_u64 = @max(@as(u64, xosiz), @as(u64, xto) + tile_gx * @as(u64, tile_w));
        const ty0_u64 = @max(@as(u64, yosiz), @as(u64, yto) + tile_gy * @as(u64, tile_h));
        const tx1_u64 = @min(@as(u64, xsiz), @as(u64, xto) + (tile_gx + 1) * @as(u64, tile_w));
        const ty1_u64 = @min(@as(u64, ysiz), @as(u64, yto) + (tile_gy + 1) * @as(u64, tile_h));
        if (tx1_u64 <= tx0_u64 or ty1_u64 <= ty0_u64) continue;

        // Allocate components for this tile
        const t_comps = try allocator.alloc(TileComponent, num_comps);
        for (t_comps) |*tc| tc.* = .{};
        defer {
            for (t_comps) |*tc| tc.deinit(allocator);
            allocator.free(t_comps);
        }

        var max_tc_dim: usize = 1;

        for (t_comps, 0..) |*tc, comp_i| {
            const xr: u64 = comp_xr[comp_i];
            const yr: u64 = comp_yr[comp_i];
            const tcx0_u64 = ceilDivU64(tx0_u64, xr);
            const tcy0_u64 = ceilDivU64(ty0_u64, yr);
            const tcx1_u64 = ceilDivU64(tx1_u64, xr);
            const tcy1_u64 = ceilDivU64(ty1_u64, yr);
            const tcw_u64 = if (tcx1_u64 > tcx0_u64) tcx1_u64 - tcx0_u64 else 0;
            const tch_u64 = if (tcy1_u64 > tcy0_u64) tcy1_u64 - tcy0_u64 else 0;

            tc.tcx0 = std.math.cast(u32, tcx0_u64) orelse return JpxError.CorruptedBitstream;
            tc.tcy0 = std.math.cast(u32, tcy0_u64) orelse return JpxError.CorruptedBitstream;
            tc.tcx1 = std.math.cast(u32, tcx1_u64) orelse return JpxError.CorruptedBitstream;
            tc.tcy1 = std.math.cast(u32, tcy1_u64) orelse return JpxError.CorruptedBitstream;
            tc.tcw = std.math.cast(u32, tcw_u64) orelse return JpxError.CorruptedBitstream;
            tc.tch = std.math.cast(u32, tch_u64) orelse return JpxError.CorruptedBitstream;
            max_tc_dim = @max(max_tc_dim, @max(@as(usize, tc.tcw), @as(usize, tc.tch)));

            tc.resolutions = try allocator.alloc(ResolutionLevel, num_levels + 1);
            for (tc.resolutions) |*r| r.* = ResolutionLevel{};
            const tc_samples_len = std.math.mul(usize, tc.tcw, tc.tch) catch return JpxError.CorruptedBitstream;
            tc.samples = try allocator.alloc(f32, tc_samples_len);
            @memset(tc.samples, 0.0);

            var sb_linear_idx: usize = 0;

            for (0..num_levels + 1) |r_idx| {
                const r = @as(u32, @intCast(r_idx));
                const rlevel = &tc.resolutions[r];

                const shift: u6 = @intCast(num_levels - r);
                const r_div: u64 = @as(u64, 1) << shift;
                const trx0_u64 = ceilDivU64(tcx0_u64, r_div);
                const try0_u64 = ceilDivU64(tcy0_u64, r_div);
                const trx1_u64 = ceilDivU64(tcx1_u64, r_div);
                const try1_u64 = ceilDivU64(tcy1_u64, r_div);

                rlevel.trx0 = std.math.cast(u32, trx0_u64) orelse return JpxError.CorruptedBitstream;
                rlevel.try0 = std.math.cast(u32, try0_u64) orelse return JpxError.CorruptedBitstream;
                rlevel.trx1 = std.math.cast(u32, trx1_u64) orelse return JpxError.CorruptedBitstream;
                rlevel.try1 = std.math.cast(u32, try1_u64) orelse return JpxError.CorruptedBitstream;

                const ppx: u8 = prec_ppx[r_idx];
                const ppy: u8 = prec_ppy[r_idx];
                // ITU-T T.800 Table A.21: PPx=0 or PPy=0 is only valid at r == 0.
                if (r > 0 and (ppx == 0 or ppy == 0)) return JpxError.CorruptedBitstream;
                rlevel.ppx = ppx;
                rlevel.ppy = ppy;
                const prec_w_u64: u64 = @as(u64, 1) << @intCast(ppx);
                const prec_h_u64: u64 = @as(u64, 1) << @intCast(ppy);
                const prec_gx0: u64 = trx0_u64 >> @intCast(ppx);
                const prec_gy0: u64 = try0_u64 >> @intCast(ppy);
                const num_px_u64: u64 = if (trx1_u64 > trx0_u64) ceilDivU64(trx1_u64, prec_w_u64) - prec_gx0 else 0;
                const num_py_u64: u64 = if (try1_u64 > try0_u64) ceilDivU64(try1_u64, prec_h_u64) - prec_gy0 else 0;
                rlevel.num_prec_x = std.math.cast(u32, num_px_u64) orelse return JpxError.CorruptedBitstream;
                rlevel.num_prec_y = std.math.cast(u32, num_py_u64) orelse return JpxError.CorruptedBitstream;
                const total_precs = std.math.mul(usize, rlevel.num_prec_x, rlevel.num_prec_y) catch return JpxError.CorruptedBitstream;

                // ITU-T T.800 §B.7: effective code-block exponent bounded by precinct size
                const prec_sb_shift_x: u6 = if (r == 0) @intCast(ppx) else @intCast(if (ppx > 0) ppx - 1 else 0);
                const prec_sb_shift_y: u6 = if (r == 0) @intCast(ppy) else @intCast(if (ppy > 0) ppy - 1 else 0);
                const eff_cb_exp_x: u6 = @min(@as(u6, @intCast(cblk_w_exp)) + 2, prec_sb_shift_x);
                const eff_cb_exp_y: u6 = @min(@as(u6, @intCast(cblk_h_exp)) + 2, prec_sb_shift_y);
                const sb_cblk_w: u64 = @as(u64, 1) << eff_cb_exp_x;
                const sb_cblk_h: u64 = @as(u64, 1) << eff_cb_exp_y;
                const prec_sb_w: u64 = @as(u64, 1) << prec_sb_shift_x;
                const prec_sb_h: u64 = @as(u64, 1) << prec_sb_shift_y;

                const num_sb: usize = if (r == 0) 1 else 3;
                rlevel.subbands = try allocator.alloc(Subband, num_sb);
                for (rlevel.subbands) |*sb| sb.* = Subband{ .subband_type = .ll };

                for (0..num_sb) |sb_i| {
                    const sb = &rlevel.subbands[sb_i];
                    const sb_type: SubbandType = if (r == 0) .ll else switch (sb_i) {
                        0 => .hl,
                        1 => .lh,
                        else => .hh,
                    };
                    sb.subband_type = sb_type;

                    const sub_x: u64 = if (sb_type == .hl or sb_type == .hh) 1 else 0;
                    const sub_y: u64 = if (sb_type == .lh or sb_type == .hh) 1 else 0;

                    const n_b: u32 = if (r == 0) num_levels else num_levels - r + 1;
                    const div_b: u64 = @as(u64, 1) << @intCast(n_b);
                    const off_x: u64 = if (r == 0) 0 else sub_x * (@as(u64, 1) << @intCast(n_b - 1));
                    const off_y: u64 = if (r == 0) 0 else sub_y * (@as(u64, 1) << @intCast(n_b - 1));

                    const tbx0_u64: u64 = if (tcx0_u64 > off_x) ceilDivU64(tcx0_u64 - off_x, div_b) else 0;
                    const tby0_u64: u64 = if (tcy0_u64 > off_y) ceilDivU64(tcy0_u64 - off_y, div_b) else 0;
                    const tbx1_u64: u64 = if (tcx1_u64 > off_x) ceilDivU64(tcx1_u64 - off_x, div_b) else 0;
                    const tby1_u64: u64 = if (tcy1_u64 > off_y) ceilDivU64(tcy1_u64 - off_y, div_b) else 0;

                    sb.tbx0 = std.math.cast(u32, tbx0_u64) orelse return JpxError.CorruptedBitstream;
                    sb.tby0 = std.math.cast(u32, tby0_u64) orelse return JpxError.CorruptedBitstream;
                    sb.tbx1 = std.math.cast(u32, tbx1_u64) orelse return JpxError.CorruptedBitstream;
                    sb.tby1 = std.math.cast(u32, tby1_u64) orelse return JpxError.CorruptedBitstream;

                    const cb_gx0: u64 = tbx0_u64 / sb_cblk_w;
                    const cb_gy0: u64 = tby0_u64 / sb_cblk_h;
                    const num_cb_x_u64: u64 = if (tbx1_u64 > tbx0_u64) ceilDivU64(tbx1_u64, sb_cblk_w) - cb_gx0 else 0;
                    const num_cb_y_u64: u64 = if (tby1_u64 > tby0_u64) ceilDivU64(tby1_u64, sb_cblk_h) - cb_gy0 else 0;

                    sb.num_cblks_x = std.math.cast(u32, num_cb_x_u64) orelse return JpxError.CorruptedBitstream;
                    sb.num_cblks_y = std.math.cast(u32, num_cb_y_u64) orelse return JpxError.CorruptedBitstream;

                    const total_cblks = std.math.mul(usize, sb.num_cblks_x, sb.num_cblks_y) catch return JpxError.CorruptedBitstream;
                    sb.cblks = try allocator.alloc(CodeBlock, total_cblks);
                    for (sb.cblks) |*cb| cb.* = CodeBlock{};

                    for (0..sb.num_cblks_y) |cby| {
                        for (0..sb.num_cblks_x) |cbx| {
                            const cb = &sb.cblks[cby * sb.num_cblks_x + cbx];
                            const abs_x0 = @max(tbx0_u64, (cb_gx0 + cbx) * sb_cblk_w);
                            const abs_y0 = @max(tby0_u64, (cb_gy0 + cby) * sb_cblk_h);
                            const abs_x1 = @min(tbx1_u64, (cb_gx0 + cbx + 1) * sb_cblk_w);
                            const abs_y1 = @min(tby1_u64, (cb_gy0 + cby + 1) * sb_cblk_h);
                            cb.x0 = @intCast(abs_x0 - tbx0_u64);
                            cb.y0 = @intCast(abs_y0 - tby0_u64);
                            cb.x1 = @intCast(abs_x1 - tbx0_u64);
                            cb.y1 = @intCast(abs_y1 - tby0_u64);
                            cb.w = cb.x1 - cb.x0;
                            cb.h = cb.y1 - cb.y0;
                        }
                    }

                    // Quantization step size & k_max using per-component SIZ bit depth + ITU-T T.800 Eq. E-3/E-5
                    const comp_depth: i32 = comp_bpc[comp_i];
                    const gain: i32 = switch (sb_type) {
                        .ll => 0,
                        .hl, .lh => 1,
                        .hh => 2,
                    };
                    if (quant_style == 0) {
                        const eps: u8 = if (sb_linear_idx < qcd_count) qcd_eps_raw[sb_linear_idx] else @intCast(comp_bpc[comp_i]);
                        sb.step_size = 1.0;
                        sb.k_max = (@as(u32, eps) + @as(u32, guard_bits)) -| 1;
                    } else if (quant_style == 1) {
                        // Scalar derived: derive all subbands from LL_NL (eps_0, mu_0)
                        const eps_0: i32 = if (qcd_count > 0) qcd_eps_raw[0] else comp_depth;
                        const mu_0: u16 = if (qcd_count > 0) qcd_mu_raw[0] else 0;
                        const eps_b_i32: i32 = eps_0 - @as(i32, num_levels) + @as(i32, @intCast(n_b));
                        const factor: f32 = 1.0 + @as(f32, @floatFromInt(mu_0)) / 2048.0;
                        const exp_diff = comp_depth + gain - eps_b_i32;
                        sb.step_size = factor * std.math.pow(f32, 2.0, @as(f32, @floatFromInt(exp_diff)));
                        const eps_clamped: u32 = if (eps_b_i32 > 0) @intCast(eps_b_i32) else 0;
                        sb.k_max = (eps_clamped + @as(u32, guard_bits)) -| 1;
                    } else {
                        // Scalar expounded (quant_style == 2)
                        const eps: u8 = if (sb_linear_idx < qcd_count) qcd_eps_raw[sb_linear_idx] else comp_bpc[comp_i];
                        const mu: u16 = if (sb_linear_idx < qcd_count) qcd_mu_raw[sb_linear_idx] else 0;
                        const factor: f32 = 1.0 + @as(f32, @floatFromInt(mu)) / 2048.0;
                        const exp_diff = comp_depth + gain - @as(i32, eps);
                        sb.step_size = factor * std.math.pow(f32, 2.0, @as(f32, @floatFromInt(exp_diff)));
                        sb.k_max = (@as(u32, eps) + @as(u32, guard_bits)) -| 1;
                    }
                    sb_linear_idx += 1;

                    // Build per-precinct code-block slices and tag trees
                    sb.precincts = try allocator.alloc(Precinct, total_precs);
                    for (sb.precincts) |*pr| pr.* = .{};
                    for (0..rlevel.num_prec_y) |py| {
                        for (0..rlevel.num_prec_x) |px| {
                            const pr = &sb.precincts[py * rlevel.num_prec_x + px];
                            const p_x0 = (prec_gx0 + px) * prec_sb_w;
                            const p_y0 = (prec_gy0 + py) * prec_sb_h;
                            const p_x1 = p_x0 + prec_sb_w;
                            const p_y1 = p_y0 + prec_sb_h;
                            const ix0 = @max(tbx0_u64, p_x0);
                            const iy0 = @max(tby0_u64, p_y0);
                            const ix1 = @min(tbx1_u64, p_x1);
                            const iy1 = @min(tby1_u64, p_y1);
                            if (ix1 > ix0 and iy1 > iy0 and sb.num_cblks_x > 0 and sb.num_cblks_y > 0) {
                                const c0x = (ix0 / sb_cblk_w) - cb_gx0;
                                const c1x = @min(num_cb_x_u64, ceilDivU64(ix1, sb_cblk_w) - cb_gx0);
                                const c0y = (iy0 / sb_cblk_h) - cb_gy0;
                                const c1y = @min(num_cb_y_u64, ceilDivU64(iy1, sb_cblk_h) - cb_gy0);
                                pr.cbx0 = @intCast(c0x);
                                pr.cbx1 = @intCast(c1x);
                                pr.cby0 = @intCast(c0y);
                                pr.cby1 = @intCast(c1y);
                                const pw = pr.cbx1 - pr.cbx0;
                                const ph = pr.cby1 - pr.cby0;
                                pr.incl_tree = try TagTree.create(allocator, pw, ph);
                                pr.zero_bp_tree = try TagTree.create(allocator, pw, ph);
                            }
                        }
                    }
                }
            }
        }

        // Parse packets for this tile in exact progression order (ITU-T T.800 §B.12)
        var bit_reader = BitReader.init(tile_stream);
        var pkt_cblks: std.ArrayList(*CodeBlock) = .empty;
        defer pkt_cblks.deinit(allocator);
        var pkt_lens: std.ArrayList(u32) = .empty;
        defer pkt_lens.deinit(allocator);

        const num_res: usize = @as(usize, num_levels) + 1;
        switch (prog_order) {
            0 => lrcp: { // LRCP: Layer -> Resolution -> Component -> Precinct
                for (0..num_layers) |l| {
                    for (0..num_res) |r| {
                        for (0..num_comps) |c| {
                            const rlevel = &t_comps[c].resolutions[r];
                            const np = @as(usize, rlevel.num_prec_x) * rlevel.num_prec_y;
                            for (0..np) |pi| {
                                if (bit_reader.byte_pos >= bit_reader.data.len and bit_reader.bit_pos == 0) break :lrcp;
                                try parsePacket(rlevel, l, pi, scod, &bit_reader, &pkt_cblks, &pkt_lens, allocator);
                            }
                        }
                    }
                }
            },
            1 => rlcp: { // RLCP: Resolution -> Layer -> Component -> Precinct
                for (0..num_res) |r| {
                    for (0..num_layers) |l| {
                        for (0..num_comps) |c| {
                            const rlevel = &t_comps[c].resolutions[r];
                            const np = @as(usize, rlevel.num_prec_x) * rlevel.num_prec_y;
                            for (0..np) |pi| {
                                if (bit_reader.byte_pos >= bit_reader.data.len and bit_reader.bit_pos == 0) break :rlcp;
                                try parsePacket(rlevel, l, pi, scod, &bit_reader, &pkt_cblks, &pkt_lens, allocator);
                            }
                        }
                    }
                }
            },
            2 => rpcl: { // RPCL: Resolution -> Position(precinct) -> Component -> Layer (ITU-T T.800 §B.12.1.3)
                for (0..num_res) |r| {
                    const r_shift: u6 = @intCast(num_levels - @as(u32, @intCast(r)));
                    var y: u64 = ty0_u64;
                    while (y < ty1_u64) {
                        var next_y: u64 = ty1_u64;
                        for (0..num_comps) |c| {
                            const rl = &t_comps[c].resolutions[r];
                            if (rl.num_prec_x == 0 or rl.num_prec_y == 0) continue;
                            const csy = @as(u64, comp_yr[c]) << @intCast(@min(@as(u32, 55), @as(u32, rl.ppy) + r_shift));
                            next_y = @min(next_y, nextCoordMultiple(y, csy, ty1_u64));
                        }

                        var x: u64 = tx0_u64;
                        while (x < tx1_u64) {
                            var next_x: u64 = tx1_u64;
                            for (0..num_comps) |c| {
                                const rl = &t_comps[c].resolutions[r];
                                if (rl.num_prec_x == 0 or rl.num_prec_y == 0) continue;
                                const csx = @as(u64, comp_xr[c]) << @intCast(@min(@as(u32, 55), @as(u32, rl.ppx) + r_shift));
                                const csy = @as(u64, comp_yr[c]) << @intCast(@min(@as(u32, 55), @as(u32, rl.ppy) + r_shift));
                                next_x = @min(next_x, nextCoordMultiple(x, csx, tx1_u64));
                                if (coordTriggersPrecinct(y, ty0_u64, rl.try0, rl.ppy, csy) and
                                    coordTriggersPrecinct(x, tx0_u64, rl.trx0, rl.ppx, csx))
                                {
                                    const px = (ceilDivU64(x, @as(u64, comp_xr[c]) << r_shift) >> @intCast(rl.ppx)) - (@as(u64, rl.trx0) >> @intCast(rl.ppx));
                                    const py = (ceilDivU64(y, @as(u64, comp_yr[c]) << r_shift) >> @intCast(rl.ppy)) - (@as(u64, rl.try0) >> @intCast(rl.ppy));
                                    if (px < rl.num_prec_x and py < rl.num_prec_y) {
                                        const pi: usize = @intCast(py * rl.num_prec_x + px);
                                        for (0..num_layers) |l| {
                                            if (bit_reader.byte_pos >= bit_reader.data.len and bit_reader.bit_pos == 0) break :rpcl;
                                            try parsePacket(rl, l, pi, scod, &bit_reader, &pkt_cblks, &pkt_lens, allocator);
                                        }
                                    }
                                }
                            }
                            x = next_x;
                        }
                        y = next_y;
                    }
                }
            },
            3 => pcrl: { // PCRL: Position(precinct) -> Component -> Resolution -> Layer (ITU-T T.800 §B.12.1.4)
                var y: u64 = ty0_u64;
                while (y < ty1_u64) {
                    var next_y: u64 = ty1_u64;
                    for (0..num_comps) |c| {
                        for (0..num_res) |r| {
                            const rl = &t_comps[c].resolutions[r];
                            if (rl.num_prec_x == 0 or rl.num_prec_y == 0) continue;
                            const r_shift: u6 = @intCast(num_levels - @as(u32, @intCast(r)));
                            const csy = @as(u64, comp_yr[c]) << @intCast(@min(@as(u32, 55), @as(u32, rl.ppy) + r_shift));
                            next_y = @min(next_y, nextCoordMultiple(y, csy, ty1_u64));
                        }
                    }

                    var x: u64 = tx0_u64;
                    while (x < tx1_u64) {
                        var next_x: u64 = tx1_u64;
                        for (0..num_comps) |c| {
                            for (0..num_res) |r| {
                                const rl = &t_comps[c].resolutions[r];
                                if (rl.num_prec_x == 0 or rl.num_prec_y == 0) continue;
                                const r_shift: u6 = @intCast(num_levels - @as(u32, @intCast(r)));
                                const csx = @as(u64, comp_xr[c]) << @intCast(@min(@as(u32, 55), @as(u32, rl.ppx) + r_shift));
                                const csy = @as(u64, comp_yr[c]) << @intCast(@min(@as(u32, 55), @as(u32, rl.ppy) + r_shift));
                                next_x = @min(next_x, nextCoordMultiple(x, csx, tx1_u64));
                                if (coordTriggersPrecinct(y, ty0_u64, rl.try0, rl.ppy, csy) and
                                    coordTriggersPrecinct(x, tx0_u64, rl.trx0, rl.ppx, csx))
                                {
                                    const px = (ceilDivU64(x, @as(u64, comp_xr[c]) << r_shift) >> @intCast(rl.ppx)) - (@as(u64, rl.trx0) >> @intCast(rl.ppx));
                                    const py = (ceilDivU64(y, @as(u64, comp_yr[c]) << r_shift) >> @intCast(rl.ppy)) - (@as(u64, rl.try0) >> @intCast(rl.ppy));
                                    if (px < rl.num_prec_x and py < rl.num_prec_y) {
                                        const pi: usize = @intCast(py * rl.num_prec_x + px);
                                        for (0..num_layers) |l| {
                                            if (bit_reader.byte_pos >= bit_reader.data.len and bit_reader.bit_pos == 0) break :pcrl;
                                            try parsePacket(rl, l, pi, scod, &bit_reader, &pkt_cblks, &pkt_lens, allocator);
                                        }
                                    }
                                }
                            }
                        }
                        x = next_x;
                    }
                    y = next_y;
                }
            },
            4 => cprl: { // CPRL: Component -> Position(precinct) -> Resolution -> Layer (ITU-T T.800 §B.12.1.5)
                for (0..num_comps) |c| {
                    var y: u64 = ty0_u64;
                    while (y < ty1_u64) {
                        var next_y: u64 = ty1_u64;
                        for (0..num_res) |r| {
                            const rl = &t_comps[c].resolutions[r];
                            if (rl.num_prec_x == 0 or rl.num_prec_y == 0) continue;
                            const r_shift: u6 = @intCast(num_levels - @as(u32, @intCast(r)));
                            const csy = @as(u64, comp_yr[c]) << @intCast(@min(@as(u32, 55), @as(u32, rl.ppy) + r_shift));
                            next_y = @min(next_y, nextCoordMultiple(y, csy, ty1_u64));
                        }

                        var x: u64 = tx0_u64;
                        while (x < tx1_u64) {
                            var next_x: u64 = tx1_u64;
                            for (0..num_res) |r| {
                                const rl = &t_comps[c].resolutions[r];
                                if (rl.num_prec_x == 0 or rl.num_prec_y == 0) continue;
                                const r_shift: u6 = @intCast(num_levels - @as(u32, @intCast(r)));
                                const csx = @as(u64, comp_xr[c]) << @intCast(@min(@as(u32, 55), @as(u32, rl.ppx) + r_shift));
                                const csy = @as(u64, comp_yr[c]) << @intCast(@min(@as(u32, 55), @as(u32, rl.ppy) + r_shift));
                                next_x = @min(next_x, nextCoordMultiple(x, csx, tx1_u64));
                                if (coordTriggersPrecinct(y, ty0_u64, rl.try0, rl.ppy, csy) and
                                    coordTriggersPrecinct(x, tx0_u64, rl.trx0, rl.ppx, csx))
                                {
                                    const px = (ceilDivU64(x, @as(u64, comp_xr[c]) << r_shift) >> @intCast(rl.ppx)) - (@as(u64, rl.trx0) >> @intCast(rl.ppx));
                                    const py = (ceilDivU64(y, @as(u64, comp_yr[c]) << r_shift) >> @intCast(rl.ppy)) - (@as(u64, rl.try0) >> @intCast(rl.ppy));
                                    if (px < rl.num_prec_x and py < rl.num_prec_y) {
                                        const pi: usize = @intCast(py * rl.num_prec_x + px);
                                        for (0..num_layers) |l| {
                                            if (bit_reader.byte_pos >= bit_reader.data.len and bit_reader.bit_pos == 0) break :cprl;
                                            try parsePacket(rl, l, pi, scod, &bit_reader, &pkt_cblks, &pkt_lens, allocator);
                                        }
                                    }
                                }
                            }
                            x = next_x;
                        }
                        y = next_y;
                    }
                }
            },
            else => return JpxError.UnsupportedProgressionOrder,
        }

        // Decode code-blocks in this tile
        for (t_comps) |*tc| {
            for (tc.resolutions) |*rlevel| {
                for (rlevel.subbands) |*sb| {
                    for (sb.cblks) |*cb| {
                        try decodeCodeBlock(cb, sb.subband_type, sb.k_max, is_reversible, allocator);
                    }
                }
            }
        }

        // Dynamic IDWT scratch buffers sized for arbitrary tile dimensions
        const half_dim: usize = (max_tc_dim + 1) / 2 + 1;
        const line_low = try allocator.alloc(f32, half_dim);
        defer allocator.free(line_low);
        const line_high = try allocator.alloc(f32, half_dim);
        defer allocator.free(line_high);
        const line_out = try allocator.alloc(f32, max_tc_dim);
        defer allocator.free(line_out);
        const scratch_i64: []i64 = if (is_reversible) try allocator.alloc(i64, half_dim * 2) else &.{};
        defer if (is_reversible) allocator.free(scratch_i64);
        const scratch_f32: []f32 = if (!is_reversible) try allocator.alloc(f32, half_dim * 2) else &.{};
        defer if (!is_reversible) allocator.free(scratch_f32);

        // IDWT Wavelet synthesis (honoring exact odd/even origin parity per ITU-T T.800 Annex F)
        for (t_comps) |*tc| {
            if (tc.tcw == 0 or tc.tch == 0) continue;
            const tcw_usize: usize = tc.tcw;
            const r0 = &tc.resolutions[0];
            const sb_ll = &r0.subbands[0];
            const w0 = r0.trx1 - r0.trx0;
            const h0 = r0.try1 - r0.try0;

            for (sb_ll.cblks) |*cb| {
                if (cb.coeffs.len == 0) continue;
                for (0..cb.h) |y| {
                    for (0..cb.w) |x| {
                        const gx = cb.x0 + @as(u32, @intCast(x));
                        const gy = cb.y0 + @as(u32, @intCast(y));
                        if (gx < w0 and gy < h0) {
                            const val = @as(f32, @floatFromInt(cb.coeffs[y * cb.w + x])) * sb_ll.step_size;
                            tc.samples[@as(usize, gy) * tcw_usize + gx] = val;
                        }
                    }
                }
            }

            var r: usize = 1;
            while (r <= num_levels) : (r += 1) {
                const rlevel = &tc.resolutions[r];
                const prev_r = &tc.resolutions[r - 1];
                const w_r = rlevel.trx1 - rlevel.trx0;
                const h_r = rlevel.try1 - rlevel.try0;
                if (w_r == 0 or h_r == 0) continue;

                const sb_hl = &rlevel.subbands[0];
                const sb_lh = &rlevel.subbands[1];
                const sb_hh = &rlevel.subbands[2];

                const w_low = prev_r.trx1 - prev_r.trx0;
                const h_low = prev_r.try1 - prev_r.try0;
                const cas_x: u1 = @truncate(rlevel.trx0 & 1);
                const cas_y: u1 = @truncate(rlevel.try0 & 1);

                const synth_len = std.math.mul(usize, w_r, h_r) catch return JpxError.CorruptedBitstream;
                var synth_buf = try allocator.alloc(f32, synth_len);
                defer allocator.free(synth_buf);
                @memset(synth_buf, 0.0);

                for (sb_hl.cblks) |*cb| {
                    if (cb.coeffs.len == 0) continue;
                    for (0..cb.h) |y| {
                        for (0..cb.w) |x| {
                            const gx = w_low + cb.x0 + @as(u32, @intCast(x));
                            const gy = cb.y0 + @as(u32, @intCast(y));
                            if (gx < w_r and gy < h_low) {
                                synth_buf[@as(usize, gy) * w_r + gx] = @as(f32, @floatFromInt(cb.coeffs[y * cb.w + x])) * sb_hl.step_size;
                            }
                        }
                    }
                }
                for (sb_lh.cblks) |*cb| {
                    if (cb.coeffs.len == 0) continue;
                    for (0..cb.h) |y| {
                        for (0..cb.w) |x| {
                            const gx = cb.x0 + @as(u32, @intCast(x));
                            const gy = h_low + cb.y0 + @as(u32, @intCast(y));
                            if (gx < w_low and gy < h_r) {
                                synth_buf[@as(usize, gy) * w_r + gx] = @as(f32, @floatFromInt(cb.coeffs[y * cb.w + x])) * sb_lh.step_size;
                            }
                        }
                    }
                }
                for (sb_hh.cblks) |*cb| {
                    if (cb.coeffs.len == 0) continue;
                    for (0..cb.h) |y| {
                        for (0..cb.w) |x| {
                            const gx = w_low + cb.x0 + @as(u32, @intCast(x));
                            const gy = h_low + cb.y0 + @as(u32, @intCast(y));
                            if (gx < w_r and gy < h_r) {
                                synth_buf[@as(usize, gy) * w_r + gx] = @as(f32, @floatFromInt(cb.coeffs[y * cb.w + x])) * sb_hh.step_size;
                            }
                        }
                    }
                }

                for (0..h_low) |y| {
                    for (0..w_low) |x| {
                        synth_buf[y * w_r + x] = tc.samples[y * tcw_usize + x];
                    }
                }

                const h_high = h_r - h_low;
                for (0..w_r) |x| {
                    for (0..h_low) |y| line_low[y] = synth_buf[y * w_r + x];
                    for (0..h_high) |y| line_high[y] = synth_buf[(h_low + y) * w_r + x];
                    if (is_reversible) {
                        idwt1D53(line_out[0..h_r], line_low[0..h_low], line_high[0..h_high], cas_y, scratch_i64[0..h_low], scratch_i64[half_dim .. half_dim + h_high]);
                    } else {
                        idwt1D97(line_out[0..h_r], line_low[0..h_low], line_high[0..h_high], cas_y, scratch_f32[0..h_low], scratch_f32[half_dim .. half_dim + h_high]);
                    }
                    for (0..h_r) |y| synth_buf[y * w_r + x] = line_out[y];
                }

                const w_high = w_r - w_low;
                for (0..h_r) |y| {
                    for (0..w_low) |x| line_low[x] = synth_buf[y * w_r + x];
                    for (0..w_high) |x| line_high[x] = synth_buf[y * w_r + w_low + x];
                    if (is_reversible) {
                        idwt1D53(line_out[0..w_r], line_low[0..w_low], line_high[0..w_high], cas_x, scratch_i64[0..w_low], scratch_i64[half_dim .. half_dim + w_high]);
                    } else {
                        idwt1D97(line_out[0..w_r], line_low[0..w_low], line_high[0..w_high], cas_x, scratch_f32[0..w_low], scratch_f32[half_dim .. half_dim + w_high]);
                    }
                    for (0..w_r) |x| tc.samples[y * tcw_usize + x] = line_out[x];
                }
            }
        }

        // MCT (requires matching dimensions across components 0, 1, 2)
        if (mct == 1 and num_comps >= 3 and
            t_comps[0].samples.len == t_comps[1].samples.len and
            t_comps[0].samples.len == t_comps[2].samples.len)
        {
            const tile_pixel_count = t_comps[0].samples.len;
            const y0 = t_comps[0].samples;
            const y1 = t_comps[1].samples;
            const y2 = t_comps[2].samples;

            if (is_reversible) {
                for (0..tile_pixel_count) |i| {
                    const y = y0[i];
                    const u = y1[i];
                    const v = y2[i];
                    const ui = safeFloatToI64(u);
                    const vi = safeFloatToI64(v);
                    const g = y - @as(f32, @floatFromInt((ui +| vi) >> 2));
                    y0[i] = v + g;
                    y1[i] = g;
                    y2[i] = u + g;
                }
            } else {
                for (0..tile_pixel_count) |i| {
                    const y = y0[i];
                    const cb = y1[i];
                    const cr = y2[i];
                    y0[i] = y + 1.402 * cr;
                    y1[i] = y - 0.34413 * cb - 0.71414 * cr;
                    y2[i] = y + 1.772 * cb;
                }
            }
        }

        // Copy tile samples into destination image buffer honoring XOsiz/YOsiz, XRsiz/YRsiz, and Ssiz bit depth + signedness
        var comp_shift: [16]f64 = undefined;
        var comp_scale: [16]f64 = undefined;
        for (0..out_comps) |c| {
            const bpc = comp_bpc[c];
            comp_shift[c] = if (comp_signed[c]) 0.0 else std.math.ldexp(@as(f64, 1.0), @as(i32, bpc) - 1);
            const max_sample = std.math.ldexp(@as(f64, 1.0), @as(i32, bpc)) - 1.0;
            comp_scale[c] = if (max_sample > 0.0) 255.0 / max_sample else 1.0;
        }

        const tw_ref: usize = @intCast(tx1_u64 - tx0_u64);
        const th_ref: usize = @intCast(ty1_u64 - ty0_u64);
        for (0..th_ref) |ty| {
            const gy = ty0_u64 + ty;
            const dest_y: usize = @intCast(gy - yosiz);
            for (0..tw_ref) |tx| {
                const gx = tx0_u64 + tx;
                const dest_x: usize = @intCast(gx - xosiz);
                const dest_p = dest_y * @as(usize, img_w) + dest_x;

                for (0..out_comps) |c| {
                    const tc = &t_comps[c];
                    if (tc.tcw == 0 or tc.tch == 0) continue;
                    const cx = gx / comp_xr[c];
                    const cy = gy / comp_yr[c];
                    const sx: usize = @intCast(if (cx >= tc.tcx0) @min(cx - tc.tcx0, tc.tcw - 1) else 0);
                    const sy: usize = @intCast(if (cy >= tc.tcy0) @min(cy - tc.tcy0, tc.tch - 1) else 0);
                    const raw_f: f64 = tc.samples[sy * @as(usize, tc.tcw) + sx];
                    const val = (raw_f + comp_shift[c]) * comp_scale[c];
                    const clamped: u8 = if (!std.math.isFinite(val))
                        0
                    else
                        @intFromFloat(std.math.clamp(std.math.round(val), 0.0, 255.0));
                    out_data[dest_p * @as(usize, out_comps) + c] = clamped;
                }
            }
        }
    }

    return Image{
        .width = img_w,
        .height = img_h,
        .channels = out_comps,
        .bpc = comp_bpc[0],
        .has_alpha = has_alpha,
        .data = out_data,
    };
}

test "jpx self-contained synthetic codestream decode, 64x64 code-blocks, and malformed COD guard" {
    const alloc = std.testing.allocator;

    // 1. Minimal valid 64x64 1-component J2K codestream with 64x64 code-blocks (exp=4 -> 1<<(4+2)=64)
    //    and 1 empty packet (zero-present bit 0x00) -> flat gray 128 image without OOB!
    const j2k_64x64 = [_]u8{
        0xFF, 0x4F, // SOC
        // SIZ: Lsiz=41 (0x0029), Rsiz=0, Xsiz=64, Ysiz=64, XOsiz=0, YOsiz=0, XTsiz=64, YTsiz=64, XTOsiz=0, YTOsiz=0, Csiz=1, Ssiz=7(8b), XRsiz=1, YRsiz=1
        0xFF, 0x51,
        0x00, 0x29,
        0x00, 0x00,
        0x00, 0x00, 0x00, 0x40, // Xsiz=64
        0x00, 0x00, 0x00, 0x40, // Ysiz=64
        0x00, 0x00, 0x00, 0x00, // XOsiz=0
        0x00, 0x00, 0x00, 0x00, // YOsiz=0
        0x00, 0x00, 0x00, 0x40, // XTsiz=64
        0x00, 0x00, 0x00, 0x40, // YTsiz=64
        0x00, 0x00, 0x00, 0x00, // XTOsiz=0
        0x00, 0x00, 0x00, 0x00, // YTOsiz=0
        0x00, 0x01, // Csiz=1
        0x07, 0x01, 0x01, // 8-bit unsigned, 1x1
        // COD: Lcod=12 (payload=10): Scod=0, LRCP=0, layers=1, mct=0, levels=0, cblk_w_exp=4 (64), cblk_h_exp=4 (64), style=0, wavelet=1 (5/3)
        0xFF, 0x52, 0x00,
        0x0C, 0x00, 0x00,
        0x00, 0x01, 0x00,
        0x00, 0x04, 0x04,
        0x00, 0x01,
        // QCD: Lqcd=4 (payload=2): Sqcd=0x40 (guard=2, style=0), SPqcd=0x40 (eps=8)
        0xFF,
        0x5C, 0x00, 0x04,
        0x40, 0x40,
        // SOT: Lsot=10, Isot=0, Psot=15 (12 SOT + 2 SOD + 1 packet byte), TPsot=0, TNsot=1
        0xFF,
        0x90, 0x00, 0x0A,
        0x00, 0x00, 0x00,
        0x00, 0x00, 0x0F,
        0x00, 0x01,
        // SOD + 1 empty packet byte (0x00)
        0xFF,
        0x93, 0x00,
        // EOC
        0xFF,
        0xD9,
    };

    const hdr = parseJpxHeader(&j2k_64x64) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u32, 64), hdr.width);
    try std.testing.expectEqual(@as(u32, 64), hdr.height);
    try std.testing.expectEqual(@as(u16, 1), hdr.channels);

    var img = try decode(alloc, &j2k_64x64);
    defer img.deinit(alloc);
    try std.testing.expectEqual(@as(u32, 64), img.width);
    try std.testing.expectEqual(@as(u32, 64), img.height);
    try std.testing.expectEqual(@as(u8, 1), img.channels);
    try std.testing.expectEqual(@as(usize, 64 * 64), img.data.len);
    for (img.data) |px| try std.testing.expectEqual(@as(u8, 128), px);

    // 2. Direct decodeCodeBlock test on a 64x64 code-block with non-empty MQ data (verifies no 32x32 OOB)
    var cb64 = CodeBlock{ .w = 64, .h = 64, .total_passes = 4, .zero_bp = 0 };
    defer cb64.deinit(alloc);
    try cb64.data.appendSlice(alloc, &[_]u8{ 0xA5, 0x5A, 0x3C, 0xC3, 0xFF, 0x00, 0x12, 0x34 });
    try decodeCodeBlock(&cb64, .ll, 8, false, alloc);
    try std.testing.expectEqual(@as(usize, 64 * 64), cb64.coeffs.len);

    // 3. Truncated COD payload (len=9, previously OOB reading payload[9]) must not panic
    const short_cod = [_]u8{
        0xFF, 0x4F,
        0xFF, 0x52, 0x00, 0x0B, // Lcod=11 => payload.len=9
        0x00, 0x00, 0x00, 0x01,
        0x00, 0x00, 0x03, 0x03,
        0x00, 0xFF, 0xD9,
    };
    try std.testing.expectError(JpxError.CorruptedBitstream, decode(alloc, &short_cod));

    // 4. IDWT 5/3 and 9/7 roundtrip sanity on constant signal (DC preservation) + extreme value overflow guard
    var out53: [16]f32 = undefined;
    var low53 = @as([8]f32, @splat(10.0));
    var high53 = @as([8]f32, @splat(0.0));
    var si: [8]i64 = undefined;
    var di: [8]i64 = undefined;
    idwt1D53(&out53, &low53, &high53, 0, &si, &di);
    for (out53) |v| try std.testing.expectApproxEqAbs(@as(f32, 10.0), v, 1e-4);
    // Odd-origin (cas=1) DC preservation
    idwt1D53(&out53, &low53, &high53, 1, &si, &di);
    for (out53) |v| try std.testing.expectApproxEqAbs(@as(f32, 10.0), v, 1e-4);

    // Extreme values (2^30 + NaN/Inf) must not trigger i32/float overflow panic
    var extreme_low = [_]f32{ 1.0737418e9, -1.0737418e9, std.math.inf(f32), std.math.nan(f32), 1.0e20, -1.0e20, 0.0, 0.0 };
    var extreme_high = [_]f32{ 1.0737418e9, 1.0737418e9, -1.0737418e9, 0.0, 1.0e20, -1.0e20, 0.0, 0.0 };
    idwt1D53(&out53, &extreme_low, &extreme_high, 0, &si, &di);

    var out97: [16]f32 = undefined;
    var sf: [8]f32 = undefined;
    var df: [8]f32 = undefined;
    idwt1D97(&out97, &low53, &high53, 0, &sf, &df);
    // CDF 9/7 inverse lifting preserves constant DC signal exactly (both even and odd origin)
    for (out97) |v| try std.testing.expectApproxEqAbs(@as(f32, 10.0), v, 1e-3);
    idwt1D97(&out97, &low53, &high53, 1, &sf, &df);
    for (out97) |v| try std.testing.expectApproxEqAbs(@as(f32, 10.0), v, 1e-3);
}

test "jpx spec fixes: MQ marker bytein, BitReader alignByte after 0xFF, tile overflow, XOsiz/Ssiz/XRsiz, QCD style 1, RPCL/PCRL" {
    const alloc = std.testing.allocator;

    // 1. MQDecoder.bytein must NOT advance bp past a marker (0xFF followed by > 0x8F)
    {
        const mq_bytes = [_]u8{ 0xFF, 0x91, 0x00, 0x12 };
        var mq = MQDecoder.init(&mq_bytes);
        // init() read buf[0]=0xFF (bp=1) and called bytein() which saw buf[1]=0x91 > 0x8F -> bp MUST stay 1!
        try std.testing.expectEqual(@as(usize, 1), mq.bp);
        // Further decodes triggering bytein() must STILL keep bp parked at 1
        for (0..32) |_| _ = mq.decode(18);
        try std.testing.expectEqual(@as(usize, 1), mq.bp);
    }

    // 2. BitReader.alignByte must skip bit-stuffed byte following 0xFF
    {
        const pkt = [_]u8{ 0xFF, 0x00, 0xAB };
        var br = BitReader.init(&pkt);
        try std.testing.expectEqual(@as(u32, 0xFF), br.readBits(8));
        try std.testing.expectEqual(@as(usize, 1), br.byte_pos);
        br.alignByte();
        // Stuffed byte 0x00 at index 1 must have been skipped, leaving byte_pos at 2 (0xAB)!
        try std.testing.expectEqual(@as(usize, 2), br.byte_pos);
        try std.testing.expectEqual(@as(u8, 0xAB), pkt[br.byte_pos]);
    }

    // 3. u32 overflow in (img_w + tile_w - 1) / tile_w must not SIGABRT
    {
        // Xsiz=4, Ysiz=4, XTsiz=0xFFFFFFFF, YTsiz=0xFFFFFFFF (img_w + tile_w overflows u32!)
        const huge_tile_j2k = [_]u8{
            0xFF, 0x4F,
            0xFF, 0x51,
            0x00, 0x29,
            0x00, 0x00,
            0x00, 0x00, 0x00, 0x04, // Xsiz=4
            0x00, 0x00, 0x00, 0x04, // Ysiz=4
            0x00, 0x00, 0x00, 0x00, // XOsiz=0
            0x00, 0x00, 0x00, 0x00, // YOsiz=0
            0xFF, 0xFF, 0xFF, 0xFF, // XTsiz=maxInt(u32)
            0xFF, 0xFF, 0xFF, 0xFF, // YTsiz=maxInt(u32)
            0x00, 0x00, 0x00, 0x00, // XTOsiz=0
            0x00, 0x00, 0x00, 0x00, // YTOsiz=0
            0x00, 0x01, 0x07, 0x01,
            0x01, 0xFF, 0x52, 0x00,
            0x0C, 0x00, 0x00, 0x00,
            0x01, 0x00, 0x00, 0x03,
            0x03, 0x00, 0x01, 0xFF,
            0x5C, 0x00, 0x04, 0x40,
            0x40, 0xFF, 0x90, 0x00,
            0x0A, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x0F, 0x00,
            0x01, 0xFF, 0x93, 0x00,
            0xFF, 0xD9,
        };
        var img = try decode(alloc, &huge_tile_j2k);
        defer img.deinit(alloc);
        try std.testing.expectEqual(@as(u32, 4), img.width);
        try std.testing.expectEqual(@as(u32, 4), img.height);
        for (img.data) |px| try std.testing.expectEqual(@as(u8, 128), px);
    }

    // 4. Non-zero XOsiz/YOsiz + signed 8-bit component (Ssiz=0x87 -> no +128 DC shift -> 0) + subsampled 2x2 component + QCD style 1 + RPCL/PCRL
    {
        // Xsiz=12, Ysiz=12, XOsiz=4, YOsiz=4 -> img is 8x8; XTsiz=12, YTsiz=12, XTOsiz=0, YTOsiz=0
        // 2 comps: comp 0 unsigned 12-bit (Ssiz=11 -> 12-bit unsigned, XRsiz=1, YRsiz=1 -> zero coeffs => 128);
        //          comp 1 signed 8-bit (Ssiz=0x87, XRsiz=2, YRsiz=2 -> zero coeffs => 0, NO +128 shift!)
        // QCD style 1 (Scalar Derived): Sqcd=0x41 (guard=2, style=1), single 2-byte SPqcd=0x4000 (eps0=8, mu0=0) with num_levels=1
        // prog_order=2 (RPCL) and prog_order=3 (PCRL) with 2 layers, 2 comps, 2 resolutions
        for ([_]u8{ 2, 3 }) |po| {
            const j2k_spec = [_]u8{
                0xFF, 0x4F,
                0xFF, 0x51, 0x00, 0x2C, // Lsiz = 38 + 2*3 = 44 (0x2C)
                0x00, 0x00,
                0x00, 0x00, 0x00, 0x0C, // Xsiz=12
                0x00, 0x00, 0x00, 0x0C, // Ysiz=12
                0x00, 0x00, 0x00, 0x04, // XOsiz=4
                0x00, 0x00, 0x00, 0x04, // YOsiz=4
                0x00, 0x00, 0x00, 0x0C, // XTsiz=12
                0x00, 0x00, 0x00, 0x0C, // YTsiz=12
                0x00, 0x00, 0x00, 0x00, // XTOsiz=0
                0x00, 0x00, 0x00, 0x00, // YTOsiz=0
                0x00, 0x02, // Csiz=2
                0x0B, 0x01, 0x01, // comp 0: 12-bit unsigned, 1x1
                0x87, 0x02, 0x02, // comp 1: 8-bit signed, 2x2 subsampled
                // COD: prog_order=po, layers=2, mct=0, levels=1, cblk=16x16, wavelet=0 (9/7)
                0xFF, 0x52, 0x00,
                0x0C, 0x00, po,
                0x00, 0x02, 0x00,
                0x01, 0x02, 0x02,
                0x00, 0x00,
                // QCD: style=1 (Scalar Derived), 1 entry (LL only -> HL/LH/HH derived)
                0xFF,
                0x5C, 0x00, 0x05,
                0x41, 0x40, 0x00,
                // SOT: 8 empty packet bytes (2 res * 2 comps * 2 layers)
                0xFF, 0x90, 0x00,
                0x0A, 0x00, 0x00,
                0x00, 0x00, 0x00,
                0x16, 0x00, 0x01,
                0xFF, 0x93, 0x00,
                0x00, 0x00, 0x00,
                0x00, 0x00, 0x00,
                0x00, 0xFF, 0xD9,
            };
            var img = try decode(alloc, &j2k_spec);
            defer img.deinit(alloc);
            try std.testing.expectEqual(@as(u32, 8), img.width);
            try std.testing.expectEqual(@as(u32, 8), img.height);
            try std.testing.expectEqual(@as(u8, 2), img.channels);
            // Comp 0 (12-bit unsigned zero): round(2048 * 255 / 4095) = 128; Comp 1 (8-bit signed zero): 0!
            try std.testing.expectEqual(@as(u8, 128), img.data[0]);
            try std.testing.expectEqual(@as(u8, 0), img.data[1]);
        }
    }

    // 5. Verify coding passes 37 decoding via parsePacket (ITU-T T.800 Table B.4: 11 11 11111 0000000 => 37)
    {
        var cb = CodeBlock{ .w = 4, .h = 4, .included = true, .lblock = 3 };
        defer cb.deinit(alloc);
        var sb = Subband{
            .subband_type = .ll,
            .num_cblks_x = 1,
            .num_cblks_y = 1,
            .cblks = (&cb)[0..1],
        };
        var pr = Precinct{ .cbx0 = 0, .cby0 = 0, .cbx1 = 1, .cby1 = 1 };
        sb.precincts = (&pr)[0..1];
        var rl = ResolutionLevel{ .subbands = (&sb)[0..1] };

        // Packet bits:
        // present=1, cb_included_in_layer=1,
        // passes=37: 11 (2b) + 11 (2b) + 11111 (5b) + 0000000 (7b) = 16 bits
        // lblock_inc=0 (1b), len_bits = 3 + floor(log2(37))=3+5=8 bits -> data_len=0 (8 zero bits)
        // Bit stream (MSB first):
        // Byte 0: 1 1 1 1 1 1 1 1 = 0xFF! (NOTE: triggers 0xFF bit-stuffing!)
        // Byte 1: 0 (stuffed!) 1 1 1 0 0 0 0 = 0x70 (bits: 3 more 1s of the 9-bit prefix -> total 1+1+9=11 ones, then 4 zeros of the 7-bit 0000000)
        // Byte 2: 0 0 0 (remaining 3 zeros of 7-bit) + 0 (lblock) + 0000 (top 4 bits of data_len) = 0x00
        // Byte 3: 0000 (bottom 4 bits of data_len) + 0000 pad = 0x00
        const pkt_bytes = [_]u8{ 0xFF, 0x70, 0x00, 0x00 };
        var br = BitReader.init(&pkt_bytes);
        var pkt_cblks: std.ArrayList(*CodeBlock) = .empty;
        defer pkt_cblks.deinit(alloc);
        var pkt_lens: std.ArrayList(u32) = .empty;
        defer pkt_lens.deinit(alloc);
        try parsePacket(&rl, 1, 0, 0, &br, &pkt_cblks, &pkt_lens, alloc);
        try std.testing.expectEqual(@as(u32, 37), cb.total_passes);
    }

    // 6. Prove LRCP (0) != RPCL (2) != PCRL (3) on real non-empty packets AND QCD style 1 derives non-zero HL step size!
    //    2x2, 2-comp, 1-level (2 res), 2-layer, 9/7 wavelet, QCD style 1 (Scalar Derived).
    //    Total packets = 8.
    //    (a) Put a 1-codeblock non-empty LL packet (0xE2, 0x00, 0x00) at packet index 1:
    //        - LRCP (0): pkt 1 = (l=0, r=0, c=1) => comp 1 changes from 128, comp 0 stays 128!
    //        - RPCL (2): pkt 1 = (r=0, c=0, l=1) => comp 0 changes from 128, comp 1 stays 128!
    //    (b) Put a 3-subband non-empty HL packet (0xE2, 0x00, 0x00, 0x00) at packet index 2:
    //        - PCRL (3): pkt 2 = (c=0, r=1, l=0) => comp 0 gets non-flat HL contrast (col0 != col1),
    //          proving BOTH PCRL packet routing AND QCD style 1 derived non-zero step_size for HL!
    {
        const buildProgTest = struct {
            fn call(a: std.mem.Allocator, po: u8, tile_bytes: []const u8) ![]u8 {
                var out: std.ArrayList(u8) = .empty;
                errdefer out.deinit(a);
                try out.appendSlice(a, &.{
                    0xFF, 0x4F,
                    0xFF, 0x51,
                    0x00, 0x2C,
                    0x00, 0x00,
                    0x00, 0x00, 0x00, 0x02, // Xsiz=2
                    0x00, 0x00, 0x00, 0x02, // Ysiz=2
                    0x00, 0x00, 0x00, 0x00, // XOsiz=0
                    0x00, 0x00, 0x00, 0x00, // YOsiz=0
                    0x00, 0x00, 0x00, 0x02, // XTsiz=2
                    0x00, 0x00, 0x00, 0x02, // YTsiz=2
                    0x00, 0x00, 0x00, 0x00, // XTOsiz=0
                    0x00, 0x00, 0x00, 0x00, // YTOsiz=0
                    0x00, 0x02, // Csiz=2
                    0x07, 0x01, 0x01, // comp 0: 8-bit unsigned
                    0x07, 0x01, 0x01, // comp 1: 8-bit unsigned
                    // COD: prog_order=po, layers=2, mct=0, levels=1, cblk=16x16, wavelet=0 (9/7)
                    0xFF, 0x52, 0x00,
                    0x0C, 0x00, po,
                    0x00, 0x02, 0x00,
                    0x01, 0x02, 0x02,
                    0x00, 0x00,
                    // QCD: style=1 (Scalar Derived), 1 entry (LL only -> HL/LH/HH derived)
                    0xFF,
                    0x5C, 0x00, 0x05,
                    0x41, 0x40, 0x00,
                });
                const psot: u32 = @intCast(12 + 2 + tile_bytes.len);
                try out.appendSlice(a, &.{
                    0xFF,                          0x90,                          0x00,                         0x0A,                  0x00, 0x00,
                    @intCast((psot >> 24) & 0xFF), @intCast((psot >> 16) & 0xFF), @intCast((psot >> 8) & 0xFF), @intCast(psot & 0xFF), 0x00, 0x01,
                    0xFF,                          0x93,
                });
                try out.appendSlice(a, tile_bytes);
                try out.appendSlice(a, &.{ 0xFF, 0xD9 });
                return out.toOwnedSlice(a);
            }
        }.call;

        // (a) Non-empty LL packet at index 1
        const pkt1_stream = [_]u8{ 0x00, 0xE2, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 };
        const lrcp_bytes = try buildProgTest(alloc, 0, &pkt1_stream);
        defer alloc.free(lrcp_bytes);
        var lrcp_img = try decode(alloc, lrcp_bytes);
        defer lrcp_img.deinit(alloc);
        // LRCP: comp 0 = 128, comp 1 != 128
        try std.testing.expectEqual(@as(u8, 128), lrcp_img.data[0]);
        try std.testing.expect(lrcp_img.data[1] != 128);

        const rpcl_bytes = try buildProgTest(alloc, 2, &pkt1_stream);
        defer alloc.free(rpcl_bytes);
        var rpcl_img = try decode(alloc, rpcl_bytes);
        defer rpcl_img.deinit(alloc);
        // RPCL: comp 0 != 128, comp 1 = 128
        try std.testing.expect(rpcl_img.data[0] != 128);
        try std.testing.expectEqual(@as(u8, 128), rpcl_img.data[1]);

        // (b) Non-empty 3-subband (HL active) packet at index 2 -> PCRL routes to (c=0, r=1, l=0)
        const pkt2_hl_stream = [_]u8{ 0x00, 0x00, 0xE2, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 };
        const pcrl_bytes = try buildProgTest(alloc, 3, &pkt2_hl_stream);
        defer alloc.free(pcrl_bytes);
        var pcrl_img = try decode(alloc, pcrl_bytes);
        defer pcrl_img.deinit(alloc);
        // Comp 0 has horizontal contrast (col 0 != col 1) proving BOTH PCRL routing AND QCD style 1 derived HL step_size > 0!
        try std.testing.expect(pcrl_img.data[0] != pcrl_img.data[2]);
        // Comp 1 untouched (flat 128)
        try std.testing.expectEqual(@as(u8, 128), pcrl_img.data[1]);
        try std.testing.expectEqual(@as(u8, 128), pcrl_img.data[3]);
    }
}

test "jpx multi-precinct RPCL/PCRL non-zero origin, coprime subsampling, and SOP/EPH markers" {
    const alloc = std.testing.allocator;

    // 1. Multi-precinct RPCL with XOsiz=7 (trx0=4 aligned to 2^ppx=2): must NOT duplicate precinct 0 at x=7 and x=8!
    //    r=0 has 2 precincts: px=0 (gx=8..11 -> dest_x=1..4) and px=1 (gx=12..15 -> dest_x=5..8).
    //    Put empty pkt at idx 0 (r=0,px=0), non-empty LL pkt at idx 1 (r=0,px=1), empty pkt at idx 2 (r=1).
    {
        const tile_bytes = [_]u8{ 0x00, 0xE2, 0x00, 0x00 };
        const psot: u32 = 12 + 2 + tile_bytes.len;
        const j2k_nonzero_orig = [_]u8{
            0xFF, 0x4F,
            0xFF, 0x51,
            0x00, 0x29,
            0x00, 0x00,
            0x00, 0x00, 0x00, 0x10, // Xsiz=16
            0x00, 0x00, 0x00, 0x02, // Ysiz=2
            0x00, 0x00, 0x00, 0x07, // XOsiz=7
            0x00, 0x00, 0x00, 0x00, // YOsiz=0
            0x00, 0x00, 0x00, 0x10, // XTsiz=16
            0x00, 0x00, 0x00, 0x02, // YTsiz=2
            0x00, 0x00, 0x00, 0x00, // XTOsiz=0
            0x00, 0x00, 0x00, 0x00, // YTOsiz=0
            0x00, 0x01, // Csiz=1
            0x07, 0x01,           0x01, // 8-bit unsigned, 1x1
            // COD: Scod=0x01 (custom precincts), RPCL=2, layers=1, mct=0, levels=1, cblk=4x4 (exp 0), style=0, wavelet=1 (5/3)
            // Precincts: r=0 => ppx=1,ppy=1 (0x11); r=1 => ppx=4,ppy=4 (0x44)
            0xFF, 0x52,           0x00,
            0x0E, 0x01,           0x02,
            0x00, 0x01,           0x00,
            0x01, 0x00,           0x00,
            0x00, 0x01,           0x11,
            0x44,
            // QCD: reversible 5/3, guard=2, 4 subbands
            0xFF,           0x5C,
            0x00, 0x07,           0x40,
            0x40, 0x48,           0x48,
            0x50,
            // SOT + SOD
            0xFF,           0x90,
            0x00, 0x0A,           0x00,
            0x00, 0x00,           0x00,
            0x00, @intCast(psot), 0x00,
            0x01, 0xFF,           0x93,
        } ++ tile_bytes ++ [_]u8{ 0xFF, 0xD9 };

        var img = try decode(alloc, &j2k_nonzero_orig);
        defer img.deinit(alloc);
        try std.testing.expectEqual(@as(u32, 9), img.width);
        try std.testing.expectEqual(@as(u32, 2), img.height);
        // px=0 region (dest_x=1 -> gx=8) must stay flat 128; px=1 region (dest_x=5 -> gx=12) must be modified!
        try std.testing.expectEqual(@as(u8, 128), img.data[1]);
        try std.testing.expect(img.data[5] != 128);
    }

    // 2. Coprime component subsampling (xr0=2 => csx=8, xr1=3 => csx=12) in multi-precinct RPCL & PCRL:
    //    Event-driven stepping MUST hit x=12 for comp 1's second precinct (pkt 3), NOT skip it via step_x=min(8,12)=8!
    for ([_]u8{ 2, 3 }) |po| {
        // Order: (x=0,c=0,px=0), (x=0,c=1,px=0), (x=8,c=0,px=1), (x=12,c=1,px=1) [NON-EMPTY!], (x=16,c=0,px=2)
        const tile_bytes = [_]u8{ 0x00, 0x00, 0x00, 0xE2, 0x00, 0x00 };
        const psot: u32 = 12 + 2 + tile_bytes.len;
        const j2k_coprime = [_]u8{
            0xFF, 0x4F,
            0xFF, 0x51,
            0x00, 0x2C,
            0x00, 0x00,
            0x00, 0x00, 0x00, 0x18, // Xsiz=24
            0x00, 0x00, 0x00, 0x02, // Ysiz=2
            0x00, 0x00, 0x00, 0x00, // XOsiz=0
            0x00, 0x00, 0x00, 0x00, // YOsiz=0
            0x00, 0x00, 0x00, 0x18, // XTsiz=24
            0x00, 0x00, 0x00, 0x02, // YTsiz=2
            0x00, 0x00, 0x00, 0x00, // XTOsiz=0
            0x00, 0x00, 0x00, 0x00, // YTOsiz=0
            0x00, 0x02, // Csiz=2
            0x07, 0x02, 0x01, // comp 0: xr=2, yr=1 -> csx = 2 * 4 = 8
            0x07,           0x03, 0x01, // comp 1: xr=3, yr=1 -> csx = 3 * 4 = 12
            // COD: Scod=0x01, prog=po, layers=1, mct=0, levels=0, cblk=4x4, style=0, wavelet=1, prec r=0 => ppx=2,ppy=2 (0x22)
            0xFF,           0x52, 0x00,
            0x0D,           0x01, po,
            0x00,           0x01, 0x00,
            0x00,           0x00, 0x00,
            0x00,           0x01, 0x22,
            0xFF,           0x5C, 0x00,
            0x04,           0x40, 0x40,
            0xFF,           0x90, 0x00,
            0x0A,           0x00, 0x00,
            0x00,           0x00, 0x00,
            @intCast(psot), 0x00, 0x01,
            0xFF,           0x93,
        } ++ tile_bytes ++ [_]u8{ 0xFF, 0xD9 };

        var img = try decode(alloc, &j2k_coprime);
        defer img.deinit(alloc);
        try std.testing.expectEqual(@as(u32, 24), img.width);
        // Comp 0 must stay flat 128 everywhere (including x=16)
        try std.testing.expectEqual(@as(u8, 128), img.data[0 * 2 + 0]);
        try std.testing.expectEqual(@as(u8, 128), img.data[16 * 2 + 0]);
        // Comp 1 left half (x=0..11) stays 128, right half (x=12..23) gets the non-empty packet!
        try std.testing.expectEqual(@as(u8, 128), img.data[0 * 2 + 1]);
        try std.testing.expect(img.data[12 * 2 + 1] != 128);
    }

    // 3. SOP (Scod & 0x02) + EPH (Scod & 0x04) markers must be skipped cleanly around packet headers
    {
        const tile_bytes = [_]u8{
            0xFF, 0x91, 0x00, 0x04, 0x00, 0x00, // SOP #0
            0xE2, // 1-cb non-empty packet header (1 body byte)
            0xFF, 0x92, // EPH
            0x00, // 1-byte MQ body
        };
        const psot: u32 = 12 + 2 + tile_bytes.len;
        const j2k_sop_eph = [_]u8{
            0xFF, 0x4F,
            0xFF, 0x51,
            0x00, 0x29,
            0x00, 0x00,
            0x00, 0x00, 0x00, 0x02, // Xsiz=2
            0x00, 0x00, 0x00,           0x02, // Ysiz=2
            0x00, 0x00, 0x00,           0x00,
            0x00, 0x00, 0x00,           0x00,
            0x00, 0x00, 0x00,           0x02,
            0x00, 0x00, 0x00,           0x02,
            0x00, 0x00, 0x00,           0x00,
            0x00, 0x00, 0x00,           0x00,
            0x00, 0x01, 0x07,           0x01,
            0x01,
            // COD: Scod=0x06 (SOP + EPH), LRCP, layers=1, mct=0, levels=0, cblk=16x16, wavelet=1
            0xFF, 0x52,           0x00,
            0x0C, 0x06, 0x00,           0x00,
            0x01, 0x00, 0x00,           0x02,
            0x02, 0x00, 0x01,           0xFF,
            0x5C, 0x00, 0x04,           0x40,
            0x40, 0xFF, 0x90,           0x00,
            0x0A, 0x00, 0x00,           0x00,
            0x00, 0x00, @intCast(psot), 0x00,
            0x01, 0xFF, 0x93,
        } ++ tile_bytes ++ [_]u8{ 0xFF, 0xD9 };

        var img = try decode(alloc, &j2k_sop_eph);
        defer img.deinit(alloc);
        try std.testing.expectEqual(@as(u8, 8), img.bpc);
        try std.testing.expect(img.data[0] != 128);
    }

    // 4. Huge num_layers=65535 on truncated 1-byte tile stream must exit immediately at EOF without hanging
    {
        const j2k_huge_layers = [_]u8{
            0xFF, 0x4F,
            0xFF, 0x51,
            0x00, 0x29,
            0x00, 0x00,
            0x00, 0x00, 0x00, 0x04, // Xsiz=4
            0x00, 0x00, 0x00, 0x04, // Ysiz=4
            0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x04,
            0x00, 0x00, 0x00, 0x04,
            0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00,
            0x00, 0x01, 0x07, 0x01,
            0x01,
            // COD: layers=65535 (0xFFFF), levels=5
            0xFF, 0x52, 0x00,
            0x0C, 0x00, 0x00, 0xFF,
            0xFF, 0x00, 0x05, 0x02,
            0x02, 0x00, 0x01, 0xFF,
            0x5C, 0x00, 0x04, 0x40,
            0x40, 0xFF, 0x90, 0x00,
            0x0A, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x0F, 0x00,
            0x01, 0xFF, 0x93, 0x00,
            0xFF, 0xD9,
        };
        var img = try decode(alloc, &j2k_huge_layers);
        defer img.deinit(alloc);
        try std.testing.expectEqual(@as(u32, 4), img.width);
    }

    // 5. Reject PPx=0 or PPy=0 at r > 0 (ITU-T T.800 Table A.21) and invalid wavelet transform (> 1)
    {
        const j2k_bad_prec = [_]u8{
            0xFF, 0x4F,
            0xFF, 0x51,
            0x00, 0x29,
            0x00, 0x00,
            0x00, 0x00,
            0x00, 0x04,
            0x00, 0x00,
            0x00, 0x04,
            0x00, 0x00,
            0x00, 0x00,
            0x00, 0x00,
            0x00, 0x00,
            0x00, 0x00,
            0x00, 0x04,
            0x00, 0x00,
            0x00, 0x04,
            0x00, 0x00,
            0x00, 0x00,
            0x00, 0x00,
            0x00, 0x00,
            0x00, 0x01,
            0x07, 0x01,
            0x01,
            // COD: Scod=0x01, levels=1, prec r=0 => 0x22, prec r=1 => 0x20 (ppx=0 at r=1 invalid!)
            0xFF,
            0x52, 0x00,
            0x0E, 0x01,
            0x00, 0x00,
            0x01, 0x00,
            0x01, 0x00,
            0x00, 0x00,
            0x01, 0x22,
            0x20, 0xFF,
            0x5C, 0x00,
            0x07, 0x40,
            0x40, 0x48,
            0x48, 0x50,
            0xFF, 0x90,
            0x00, 0x0A,
            0x00, 0x00,
            0x00, 0x00,
            0x00, 0x0F,
            0x00, 0x01,
            0xFF, 0x93,
            0x00, 0xFF,
            0xD9,
        };
        try std.testing.expectError(JpxError.CorruptedBitstream, decode(alloc, &j2k_bad_prec));

        var j2k_bad_wavelet = j2k_bad_prec;
        j2k_bad_wavelet[60] = 0x22; // valid prec r=1
        j2k_bad_wavelet[58] = 0x02; // invalid wavelet = 2
        try std.testing.expectError(JpxError.CorruptedBitstream, decode(alloc, &j2k_bad_wavelet));
    }

    // 6. parseJpxHeader rejects xsiz <= xosiz and handles sub-box length 0 in jp2h
    {
        const bad_j2k_hdr = [_]u8{
            0xFF, 0x4F,
            0xFF, 0x51,
            0x00, 0x29,
            0x00, 0x00,
            0x00, 0x00, 0x00, 0x04, // xsiz=4
            0x00, 0x00, 0x00, 0x04, // ysiz=4
            0x00, 0x00, 0x00, 0x08, // xosiz=8 > xsiz!
            0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x04,
            0x00, 0x00, 0x00, 0x04,
            0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00,
            0x00, 0x01, 0x07, 0x01,
            0x01,
        };
        try std.testing.expect(parseJpxHeader(&bad_j2k_hdr) == null);

        // JP2 with ihdr sub-box length 0 (extends to end of jp2h)
        const jp2_zero_sublen = [_]u8{
            0x00, 0x00, 0x00, 0x0C, 0x6A, 0x50, 0x20, 0x20, 0x0D, 0x0A, 0x87, 0x0A,
            0x00, 0x00, 0x00, 0x1E, 'j',  'p',  '2',  'h',
            0x00, 0x00, 0x00, 0x00, 'i', 'h', 'd', 'r', // slen = 0
            0x00, 0x00, 0x00, 0x10, // height = 16
            0x00, 0x00, 0x00, 0x20, // width = 32
            0x00, 0x03, // nc = 3
            0x07, 0x07,
            0x00, 0x00,
        };
        const hdr = parseJpxHeader(&jp2_zero_sublen) orelse return error.TestUnexpectedResult;
        try std.testing.expectEqual(@as(u32, 32), hdr.width);
        try std.testing.expectEqual(@as(u32, 16), hdr.height);
        try std.testing.expectEqual(@as(u16, 3), hdr.channels);
    }

    // 7. decodeCodeBlock with cb.zero_bp >= k_max leaves coefficients zeroed (no corruption into bitplane 0)
    {
        var cb = CodeBlock{
            .w = 2,
            .h = 2,
            .zero_bp = 12,
            .total_passes = 3,
        };
        cb.coeffs = try alloc.alloc(i32, 4);
        defer alloc.free(cb.coeffs);
        @memset(cb.coeffs, 99);
        try cb.data.appendSlice(alloc, &[_]u8{ 0xFF, 0x00, 0xAA, 0x55 });
        defer cb.data.deinit(alloc);

        try decodeCodeBlock(&cb, .ll, 8, true, alloc);
        for (cb.coeffs) |v| try std.testing.expectEqual(@as(i32, 0), v);
    }
}
