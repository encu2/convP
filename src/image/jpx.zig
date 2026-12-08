const std = @import("std");

pub const JpxError = error{
    InvalidSignature,
    InvalidBox,
    InvalidMarker,
    UnsupportedComponents,
    UnsupportedWavelet,
    UnsupportedProgressionOrder,
    CorruptedBitstream,
    OutOfMemory,
};

pub const JpxHeader = struct {
    width: u32 = 0,
    height: u32 = 0,
    channels: u16 = 0,
    bpc: u8 = 8,
};

pub const Image = struct {
    width: u32,
    height: u32,
    channels: u8,
    data: []u8,

    pub fn deinit(self: *Image, allocator: std.mem.Allocator) void {
        allocator.free(self.data);
    }
};

pub fn parseJpxHeader(data: []const u8) ?JpxHeader {
    if (data.len < 16) return null;

    // 1. JP2 signature box: 00 00 00 0C 6A 50 20 20 0D 0A 87 0A
    if (std.mem.startsWith(u8, data, "\x00\x00\x00\x0c\x6a\x50\x20\x20\x0d\x0a\x87\x0a")) {
        var pos: usize = 12;
        while (pos + 8 <= data.len) {
            const box_len = (@as(u32, data[pos]) << 24) | (@as(u32, data[pos + 1]) << 16) | (@as(u32, data[pos + 2]) << 8) | data[pos + 3];
            const box_type = data[pos + 4 .. pos + 8];
            const actual_len: usize = if (box_len == 1 and pos + 16 <= data.len)
                @truncate((@as(u64, data[pos + 8]) << 56) | (@as(u64, data[pos + 9]) << 48) | (@as(u64, data[pos + 10]) << 40) | (@as(u64, data[pos + 11]) << 32) |
                    (@as(u64, data[pos + 12]) << 24) | (@as(u64, data[pos + 13]) << 16) | (@as(u64, data[pos + 14]) << 8) | data[pos + 15])
            else if (box_len == 0)
                data.len - pos
            else
                box_len;

            if (std.mem.eql(u8, box_type, "jp2h")) {
                const end_jp2h = @min(data.len, pos + actual_len);
                var sub_pos = pos + 8;
                while (sub_pos + 8 <= end_jp2h) {
                    const sub_len = (@as(u32, data[sub_pos]) << 24) | (@as(u32, data[sub_pos + 1]) << 16) | (@as(u32, data[sub_pos + 2]) << 8) | data[sub_pos + 3];
                    const sub_type = data[sub_pos + 4 .. sub_pos + 8];
                    if (std.mem.eql(u8, sub_type, "ihdr") and sub_pos + 22 <= end_jp2h) {
                        const h = (@as(u32, data[sub_pos + 8]) << 24) | (@as(u32, data[sub_pos + 9]) << 16) | (@as(u32, data[sub_pos + 10]) << 8) | data[sub_pos + 11];
                        const w = (@as(u32, data[sub_pos + 12]) << 24) | (@as(u32, data[sub_pos + 13]) << 16) | (@as(u32, data[sub_pos + 14]) << 8) | data[sub_pos + 15];
                        const nc = (@as(u16, data[sub_pos + 16]) << 8) | data[sub_pos + 17];
                        const bpc = (data[sub_pos + 18] & 0x7F) + 1;
                        return JpxHeader{
                            .width = w,
                            .height = h,
                            .channels = nc,
                            .bpc = bpc,
                        };
                    }
                    if (sub_len == 0 or sub_len > end_jp2h - sub_pos) break;
                    sub_pos += sub_len;
                }
            }
            if (actual_len == 0 or actual_len > data.len - pos) break;
            pos += actual_len;
        }
    }

    // 2. Raw J2K codestream starting with SOC marker: 0xFF 0x4F
    if (data.len >= 4 and data[0] == 0xFF and data[1] == 0x4F) {
        var pos: usize = 2;
        while (pos + 4 <= data.len) {
            if (data[pos] == 0xFF and data[pos + 1] == 0x51) { // SIZ marker
                const siz_len = (@as(u16, data[pos + 2]) << 8) | data[pos + 3];
                if (pos + 4 + siz_len <= data.len and siz_len >= 38) {
                    const xsiz = (@as(u32, data[pos + 8]) << 24) | (@as(u32, data[pos + 9]) << 16) | (@as(u32, data[pos + 10]) << 8) | data[pos + 11];
                    const ysiz = (@as(u32, data[pos + 12]) << 24) | (@as(u32, data[pos + 13]) << 16) | (@as(u32, data[pos + 14]) << 8) | data[pos + 15];
                    const xosiz = (@as(u32, data[pos + 16]) << 24) | (@as(u32, data[pos + 17]) << 16) | (@as(u32, data[pos + 18]) << 8) | data[pos + 19];
                    const yosiz = (@as(u32, data[pos + 20]) << 24) | (@as(u32, data[pos + 21]) << 16) | (@as(u32, data[pos + 22]) << 8) | data[pos + 23];
                    const csiz = (@as(u16, data[pos + 36]) << 8) | data[pos + 37];
                    const w = if (xsiz > xosiz) xsiz - xosiz else xsiz;
                    const h = if (ysiz > yosiz) ysiz - yosiz else ysiz;
                    const bpc = if (pos + 38 < data.len) (data[pos + 38] & 0x7F) + 1 else 8;
                    return JpxHeader{
                        .width = w,
                        .height = h,
                        .channels = csiz,
                        .bpc = bpc,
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
    contexts: [19]Context = [_]Context{.{}} ** 19,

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
        if (self.bp < self.buf.len) {
            const b = self.buf[self.bp];
            self.bp += 1;
            if (self.last_byte == 0xFF) {
                if (b > 0x8F) {
                    self.c += 0xFF00;
                    self.ct = 8;
                } else {
                    self.c += @as(u32, b) << 9;
                    self.ct = 7;
                    self.last_byte = b;
                }
            } else {
                self.c += @as(u32, b) << 8;
                self.ct = 8;
                self.last_byte = b;
            }
        } else {
            self.c += 0xFF00;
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

    pub fn create(allocator: std.mem.Allocator, w: u32, h: u32) !TagTree {
        if (w == 0 or h == 0) return TagTree{
            .width = 0,
            .height = 0,
            .levels = 0,
            .nodes = &.{},
            .level_offsets = undefined,
            .level_widths = undefined,
            .level_heights = undefined,
        };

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
            total_nodes += @as(usize, cur_w) * @as(usize, cur_h);
            num_levels += 1;
            if (cur_w == 1 and cur_h == 1) break;
            cur_w = (cur_w + 1) >> 1;
            cur_h = (cur_h + 1) >> 1;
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
    data: std.ArrayListUnmanaged(u8) = .{},

    coeffs: [32][32]i32 = [_][32]i32{[_]i32{0} ** 32} ** 32,

    pub fn deinit(self: *CodeBlock, allocator: std.mem.Allocator) void {
        self.data.deinit(allocator);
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

    incl_tree: TagTree = undefined,
    zero_bp_tree: TagTree = undefined,

    pub fn deinit(self: *Subband, allocator: std.mem.Allocator) void {
        for (self.cblks) |*cb| {
            cb.deinit(allocator);
        }
        if (self.cblks.len > 0) allocator.free(self.cblks);
        self.incl_tree.deinit(allocator);
        self.zero_bp_tree.deinit(allocator);
    }
};

pub const ResolutionLevel = struct {
    trx0: u32 = 0,
    try0: u32 = 0,
    trx1: u32 = 0,
    try1: u32 = 0,
    subbands: []Subband = &.{},

    pub fn deinit(self: *ResolutionLevel, allocator: std.mem.Allocator) void {
        for (self.subbands) |*sb| {
            sb.deinit(allocator);
        }
        if (self.subbands.len > 0) allocator.free(self.subbands);
    }
};

pub const TileComponent = struct {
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

fn getSigContext(flags: *const [34][34]u8, x: usize, y: usize, sb_type: SubbandType) usize {
    const h0 = (flags[y + 1][x] & SIG) != 0;
    const h1 = (flags[y + 1][x + 2] & SIG) != 0;
    const v0 = (flags[y][x + 1] & SIG) != 0;
    const v1 = (flags[y + 2][x + 1] & SIG) != 0;

    const d0 = (flags[y][x] & SIG) != 0;
    const d1 = (flags[y][x + 2] & SIG) != 0;
    const d2 = (flags[y + 2][x] & SIG) != 0;
    const d3 = (flags[y + 2][x + 2] & SIG) != 0;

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

fn getSignContext(flags: *const [34][34]u8, x: usize, y: usize) SignContext {
    const h0_sig = (flags[y + 1][x] & SIG) != 0;
    const h1_sig = (flags[y + 1][x + 2] & SIG) != 0;
    const h0_sign: i32 = if (h0_sig) (if ((flags[y + 1][x] & SIGN) != 0) -1 else 1) else 0;
    const h1_sign: i32 = if (h1_sig) (if ((flags[y + 1][x + 2] & SIGN) != 0) -1 else 1) else 0;
    const h = std.math.clamp(h0_sign + h1_sign, -1, 1);

    const v0_sig = (flags[y][x + 1] & SIG) != 0;
    const v1_sig = (flags[y + 2][x + 1] & SIG) != 0;
    const v0_sign: i32 = if (v0_sig) (if ((flags[y][x + 1] & SIGN) != 0) -1 else 1) else 0;
    const v1_sign: i32 = if (v1_sig) (if ((flags[y + 2][x + 1] & SIGN) != 0) -1 else 1) else 0;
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

fn decodeCodeBlock(cb: *CodeBlock, sb_type: SubbandType, k_max: u32, is_reversible: bool) void {
    if (cb.data.items.len == 0 or cb.total_passes == 0 or cb.w == 0 or cb.h == 0) return;

    var mq = MQDecoder.init(cb.data.items);
    var flags: [34][34]u8 = [_][34]u8{[_]u8{0} ** 34} ** 34;

    const start_bp = if (k_max > cb.zero_bp) k_max - 1 - cb.zero_bp else 0;

    var passes_left = cb.total_passes;
    var bp = start_bp;

    var is_first_bp = true;
    while (passes_left > 0) {
        const bp_shift = @as(u5, @truncate(@min(30, bp)));

        // Pass 0: Significance Propagation Pass (skip on first bitplane)
        if (!is_first_bp and passes_left > 0) {
            passes_left -= 1;
            var y0: usize = 0;
            while (y0 < cb.h) : (y0 += 4) {
                var x: usize = 0;
                while (x < cb.w) : (x += 1) {
                    var dy: usize = 0;
                    while (dy < 4 and y0 + dy < cb.h) : (dy += 1) {
                        const y = y0 + dy;
                        if ((flags[y + 1][x + 1] & SIG) == 0) {
                            const has_sig_neighbor = (flags[y][x] | flags[y][x + 1] | flags[y][x + 2] |
                                flags[y + 1][x] | flags[y + 1][x + 2] |
                                flags[y + 2][x] | flags[y + 2][x + 1] | flags[y + 2][x + 2]) & SIG != 0;

                            if (has_sig_neighbor) {
                                const ctx = getSigContext(&flags, x, y, sb_type);
                                const d = mq.decode(ctx);
                                flags[y + 1][x + 1] |= VISITED;
                                if (d == 1) {
                                    flags[y + 1][x + 1] |= SIG;
                                    const s_info = getSignContext(&flags, x, y);
                                    const sign_bit = mq.decode(s_info.ctx) ^ s_info.xor_bit;
                                    flags[y + 1][x + 1] |= (@as(u8, sign_bit) << 3);
                                    cb.coeffs[y][x] = @as(i32, 1) << bp_shift;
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
            while (y0 < cb.h) : (y0 += 4) {
                var x: usize = 0;
                while (x < cb.w) : (x += 1) {
                    var dy: usize = 0;
                    while (dy < 4 and y0 + dy < cb.h) : (dy += 1) {
                        const y = y0 + dy;
                        if ((flags[y + 1][x + 1] & SIG) != 0 and (flags[y + 1][x + 1] & VISITED) == 0) {
                            const is_first_refine = (flags[y + 1][x + 1] & REFINED) == 0;
                            var ctx: usize = 16;
                            if (is_first_refine) {
                                const has_sig_neighbor = (flags[y][x] | flags[y][x + 1] | flags[y][x + 2] |
                                    flags[y + 1][x] | flags[y + 1][x + 2] |
                                    flags[y + 2][x] | flags[y + 2][x + 1] | flags[y + 2][x + 2]) & SIG != 0;
                                ctx = if (has_sig_neighbor) 15 else 14;
                                flags[y + 1][x + 1] |= REFINED;
                            }
                            const bit = mq.decode(ctx);
                            if (bit == 1) {
                                cb.coeffs[y][x] |= @as(i32, 1) << bp_shift;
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
            while (y0 < cb.h) : (y0 += 4) {
                var x: usize = 0;
                while (x < cb.w) : (x += 1) {
                    var start_dy: usize = 0;
                    if (y0 + 4 <= cb.h) {
                        const can_rl = (flags[y0 + 1][x + 1] | flags[y0 + 2][x + 1] | flags[y0 + 3][x + 1] | flags[y0 + 4][x + 1]) & (SIG | VISITED) == 0 and
                            (flags[y0][x] | flags[y0][x + 1] | flags[y0][x + 2] |
                            flags[y0 + 1][x] | flags[y0 + 1][x + 2] |
                            flags[y0 + 2][x] | flags[y0 + 2][x + 2] |
                            flags[y0 + 3][x] | flags[y0 + 3][x + 2] |
                            flags[y0 + 4][x] | flags[y0 + 4][x + 2] |
                            flags[y0 + 5][x] | flags[y0 + 5][x + 1] | flags[y0 + 5][x + 2]) & SIG == 0;

                        if (can_rl) {
                            const rl_bit = mq.decode(17);
                            if (rl_bit == 0) {
                                continue;
                            } else {
                                const idx_b0 = mq.decode(18);
                                const idx_b1 = mq.decode(18);
                                const first_sig_idx: usize = (@as(usize, idx_b0) << 1) | idx_b1;

                                const y = y0 + first_sig_idx;
                                flags[y + 1][x + 1] |= SIG;
                                const s_info = getSignContext(&flags, x, y);
                                const sign_bit = mq.decode(s_info.ctx) ^ s_info.xor_bit;
                                flags[y + 1][x + 1] |= (@as(u8, sign_bit) << 3);
                                cb.coeffs[y][x] = @as(i32, 1) << bp_shift;

                                start_dy = first_sig_idx + 1;
                            }
                        }
                    }

                    var dy = start_dy;
                    while (dy < 4 and y0 + dy < cb.h) : (dy += 1) {
                        const y = y0 + dy;
                        if ((flags[y + 1][x + 1] & (SIG | VISITED)) == 0) {
                            const ctx = getSigContext(&flags, x, y, sb_type);
                            const d = mq.decode(ctx);
                            if (d == 1) {
                                flags[y + 1][x + 1] |= SIG;
                                const s_info = getSignContext(&flags, x, y);
                                const sign_bit = mq.decode(s_info.ctx) ^ s_info.xor_bit;
                                flags[y + 1][x + 1] |= (@as(u8, sign_bit) << 3);
                                cb.coeffs[y][x] = @as(i32, 1) << bp_shift;
                            }
                        }
                    }
                }
            }
        }

        // Clear visited flags
        for (0..cb.h) |y| {
            for (0..cb.w) |x| {
                flags[y + 1][x + 1] &= ~VISITED;
            }
        }

        is_first_bp = false;
        if (bp == 0) break;
        bp -= 1;
    }

    // Apply signs and midpoint reconstruction for irreversible
    for (0..cb.h) |y| {
        for (0..cb.w) |x| {
            var val = cb.coeffs[y][x];
            if (val > 0 and !is_reversible and bp > 0) {
                val |= (@as(i32, 1) << @as(u5, @truncate(bp - 1)));
            }
            if ((flags[y + 1][x + 1] & SIGN) != 0) {
                val = -val;
            }
            cb.coeffs[y][x] = val;
        }
    }
}

// --------------------------------------------------------------------------
// 2D Inverse Discrete Wavelet Transform (IDWT)
// --------------------------------------------------------------------------

inline fn clampIndex(idx: i32, len: usize) usize {
    if (len == 0) return 0;
    if (idx <= 0) return 0;
    const uidx = @as(usize, @intCast(idx));
    return if (uidx < len) uidx else len - 1;
}

fn idwt1D53(out: []f32, low: []const f32, high: []const f32) void {
    const total_len = out.len;
    if (total_len == 0) return;
    if (total_len == 1) {
        out[0] = low[0];
        return;
    }

    const n_low = low.len;
    const n_high = high.len;

    var s: [4096]i32 = undefined;
    var d: [4096]i32 = undefined;
    const s_slice = s[0..n_low];
    const d_slice = d[0..n_high];

    for (low, 0..) |v, i| s_slice[i] = @intFromFloat(std.math.round(v));
    for (high, 0..) |v, i| d_slice[i] = @intFromFloat(std.math.round(v));

    for (0..n_low) |n| {
        const d_prev = d_slice[clampIndex(@as(i32, @intCast(n)) - 1, n_high)];
        const d_curr = d_slice[clampIndex(@as(i32, @intCast(n)), n_high)];
        s_slice[n] -= (d_prev + d_curr + 2) >> 2;
    }

    for (0..n_high) |n| {
        const s_curr = s_slice[clampIndex(@as(i32, @intCast(n)), n_low)];
        const s_next = s_slice[clampIndex(@as(i32, @intCast(n)) + 1, n_low)];
        d_slice[n] += (s_curr + s_next) >> 1;
    }

    for (0..total_len) |k| {
        if ((k & 1) == 0) {
            out[k] = @floatFromInt(s_slice[k >> 1]);
        } else {
            out[k] = @floatFromInt(d_slice[k >> 1]);
        }
    }
}

fn idwt1D97(out: []f32, low: []const f32, high: []const f32) void {
    const total_len = out.len;
    if (total_len == 0) return;
    if (total_len == 1) {
        out[0] = low[0];
        return;
    }

    const n_low = low.len;
    const n_high = high.len;

    var s: [4096]f32 = undefined;
    var d: [4096]f32 = undefined;
    const s_slice = s[0..n_low];
    const d_slice = d[0..n_high];

    const K: f32 = 1.230174104914001;
    const inv_K: f32 = 1.0 / K;
    const delta: f32 = 0.4435068522;
    const gamma: f32 = 0.8829110762;
    const beta: f32 = -0.05298011854;
    const alpha: f32 = -1.586134342;

    for (low, 0..) |v, i| s_slice[i] = v * K;
    for (high, 0..) |v, i| d_slice[i] = v * inv_K;

    for (0..n_low) |n| {
        const d_prev = d_slice[clampIndex(@as(i32, @intCast(n)) - 1, n_high)];
        const d_curr = d_slice[clampIndex(@as(i32, @intCast(n)), n_high)];
        s_slice[n] -= delta * (d_prev + d_curr);
    }

    for (0..n_high) |n| {
        const s_curr = s_slice[clampIndex(@as(i32, @intCast(n)), n_low)];
        const s_next = s_slice[clampIndex(@as(i32, @intCast(n)) + 1, n_low)];
        d_slice[n] -= gamma * (s_curr + s_next);
    }

    for (0..n_low) |n| {
        const d_prev = d_slice[clampIndex(@as(i32, @intCast(n)) - 1, n_high)];
        const d_curr = d_slice[clampIndex(@as(i32, @intCast(n)), n_high)];
        s_slice[n] -= beta * (d_prev + d_curr);
    }

    for (0..n_high) |n| {
        const s_curr = s_slice[clampIndex(@as(i32, @intCast(n)), n_low)];
        const s_next = s_slice[clampIndex(@as(i32, @intCast(n)) + 1, n_low)];
        d_slice[n] -= alpha * (s_curr + s_next);
    }

    for (0..total_len) |k| {
        if ((k & 1) == 0) {
            out[k] = s_slice[k >> 1];
        } else {
            out[k] = d_slice[k >> 1];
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

pub fn decode(allocator: std.mem.Allocator, data: []const u8) !Image {
    var codestream = data;

    // 1. Box unwrap if JP2
    if (data.len >= 12 and std.mem.startsWith(u8, data, "\x00\x00\x00\x0c\x6a\x50\x20\x20\x0d\x0a\x87\x0a")) {
        var pos: usize = 12;
        while (pos + 8 <= data.len) {
            const blen = (@as(u32, data[pos]) << 24) | (@as(u32, data[pos + 1]) << 16) | (@as(u32, data[pos + 2]) << 8) | data[pos + 3];
            const btype = data[pos + 4 .. pos + 8];
            const actual_len: usize = if (blen == 1 and pos + 16 <= data.len)
                @truncate((@as(u64, data[pos + 8]) << 56) | (@as(u64, data[pos + 9]) << 48) | (@as(u64, data[pos + 10]) << 40) | (@as(u64, data[pos + 11]) << 32) |
                    (@as(u64, data[pos + 12]) << 24) | (@as(u64, data[pos + 13]) << 16) | (@as(u64, data[pos + 14]) << 8) | data[pos + 15])
            else if (blen == 0)
                data.len - pos
            else
                blen;

            const hdr_len: usize = if (blen == 1) 16 else 8;
            if (std.mem.eql(u8, btype, "jp2c")) {
                const end = @min(data.len, pos + actual_len);
                if (pos + hdr_len <= end) {
                    codestream = data[pos + hdr_len .. end];
                    break;
                }
            }
            if (actual_len == 0 or actual_len > data.len - pos) break;
            pos += actual_len;
        }
    }

    if (codestream.len < 2 or codestream[0] != 0xFF or codestream[1] != 0x4F) {
        return JpxError.InvalidMarker;
    }

    // 2. Parse main header (until first SOT)
    var img_w: u32 = 0;
    var img_h: u32 = 0;
    var tile_w: u32 = 0;
    var tile_h: u32 = 0;
    var num_comps: u16 = 0;

    var num_layers: u16 = 1;
    var prog_order: u8 = 0;
    var mct: u8 = 0;
    var num_levels: u8 = 5;
    var cblk_w_exp: u8 = 3;
    var cblk_h_exp: u8 = 3;
    var wavelet: u8 = 0;

    var quant_style: u8 = 0;
    var guard_bits: u8 = 2;
    var qcd_subbands: [64]f32 = [_]f32{1.0} ** 64;
    var qcd_eps: [64]u8 = [_]u8{8} ** 64;

    var tile_parts: std.ArrayListUnmanaged(TilePart) = .{};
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
            const psot = (@as(u32, codestream[p + 6]) << 24) | (@as(u32, codestream[p + 7]) << 16) | (@as(u32, codestream[p + 8]) << 8) | codestream[p + 9];
            const isot = (@as(u16, codestream[p + 4]) << 8) | codestream[p + 5];
            const tpsot = codestream[p + 10];

            // Locate SOD marker
            var sp = p + 12;
            var sod_found = false;
            while (sp + 2 <= codestream.len and (psot == 0 or sp < p + psot)) : (sp += 1) {
                if (codestream[sp] == 0xFF and codestream[sp + 1] == 0x93) {
                    sp += 2;
                    sod_found = true;
                    break;
                }
            }

            if (sod_found) {
                const part_end = if (psot > 0) @min(codestream.len, p + psot) else codestream.len;
                if (sp <= part_end) {
                    try tile_parts.append(allocator, .{
                        .isot = isot,
                        .tpsot = tpsot,
                        .data = codestream[sp..part_end],
                    });
                }
            }

            if (psot > 0) {
                p += psot;
                continue;
            } else {
                break;
            }
        }

        if (!first_sot_found) {
            if (p + 4 > codestream.len) break;
            const mlen = (@as(usize, codestream[p + 2]) << 8) | codestream[p + 3];
            const payload = codestream[p + 4 .. @min(codestream.len, p + 2 + mlen)];

            if (m == 0x51) { // SIZ
                if (payload.len >= 36) {
                    img_w = (@as(u32, payload[2]) << 24) | (@as(u32, payload[3]) << 16) | (@as(u32, payload[4]) << 8) | payload[5];
                    img_h = (@as(u32, payload[6]) << 24) | (@as(u32, payload[7]) << 16) | (@as(u32, payload[8]) << 8) | payload[9];
                    tile_w = (@as(u32, payload[18]) << 24) | (@as(u32, payload[19]) << 16) | (@as(u32, payload[20]) << 8) | payload[21];
                    tile_h = (@as(u32, payload[22]) << 24) | (@as(u32, payload[23]) << 16) | (@as(u32, payload[24]) << 8) | payload[25];
                    num_comps = (@as(u16, payload[34]) << 8) | payload[35];
                }
            } else if (m == 0x52) { // COD
                if (payload.len >= 9) {
                    prog_order = payload[1];
                    num_layers = (@as(u16, payload[2]) << 8) | payload[3];
                    mct = payload[4];
                    num_levels = payload[5];
                    cblk_w_exp = payload[6];
                    cblk_h_exp = payload[7];
                    wavelet = payload[9];
                }
            } else if (m == 0x5C) { // QCD
                if (payload.len >= 1) {
                    const sqcd = payload[0];
                    quant_style = sqcd & 0x1F;
                    guard_bits = @truncate(sqcd >> 5);
                    const sub_entries = if (quant_style == 0) payload.len - 1 else (payload.len - 1) / 2;
                    var b_idx: usize = 0;
                    while (b_idx < sub_entries and b_idx < 64) : (b_idx += 1) {
                        if (quant_style == 0) {
                            const spqcd = payload[1 + b_idx];
                            qcd_eps[b_idx] = @truncate(spqcd >> 3);
                            qcd_subbands[b_idx] = 1.0;
                        } else {
                            const val = (@as(u16, payload[1 + b_idx * 2]) << 8) | payload[2 + b_idx * 2];
                            const eps = @as(u8, @truncate(val >> 11));
                            const mu = val & 0x7FF;
                            qcd_eps[b_idx] = eps;
                            const factor: f32 = 1.0 + @as(f32, @floatFromInt(mu)) / 2048.0;
                            const gain: i32 = if (b_idx == 0) 0 else if ((b_idx - 1) % 3 == 2) 2 else 1;
                            const exp_diff = @as(f32, @floatFromInt(@as(i32, 8) + gain - @as(i32, eps)));
                            qcd_subbands[b_idx] = factor * std.math.pow(f32, 2.0, exp_diff);
                        }
                    }
                }
            }
            p += 2 + mlen;
        } else {
            p += 1;
        }
    }

    if (img_w == 0 or img_h == 0 or num_comps == 0) {
        return JpxError.CorruptedBitstream;
    }
    if (tile_w == 0) tile_w = img_w;
    if (tile_h == 0) tile_h = img_h;

    const num_tiles_x = (img_w + tile_w - 1) / tile_w;
    const num_tiles_y = (img_h + tile_h - 1) / tile_h;
    const total_tiles = num_tiles_x * num_tiles_y;

    const cblk_size_x: u32 = @as(u32, 1) << @as(u5, @truncate(cblk_w_exp + 2));
    const cblk_size_y: u32 = @as(u32, 1) << @as(u5, @truncate(cblk_h_exp + 2));
    const is_reversible = (wavelet == 1);

    // Output buffer
    const out_comps: u8 = @intCast(num_comps);
    const total_pixels = @as(usize, img_w) * @as(usize, img_h);
    const out_data = try allocator.alloc(u8, total_pixels * @as(usize, out_comps));
    @memset(out_data, 0);

    // Group tile-parts per tile
    const tile_part_lists = try allocator.alloc(std.ArrayListUnmanaged(TilePart), total_tiles);
    defer {
        for (tile_part_lists) |*list| list.deinit(allocator);
        allocator.free(tile_part_lists);
    }
    for (tile_part_lists) |*list| list.* = .{};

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
        for (sorted_parts) |sp| total_tile_bytes += sp.data.len;
        const tile_stream = try allocator.alloc(u8, total_tile_bytes);
        defer allocator.free(tile_stream);

        var cur_off: usize = 0;
        for (sorted_parts) |sp| {
            @memcpy(tile_stream[cur_off .. cur_off + sp.data.len], sp.data);
            cur_off += sp.data.len;
        }

        const tile_gx: u32 = @intCast(t_idx % num_tiles_x);
        const tile_gy: u32 = @intCast(t_idx / num_tiles_x);
        const tx0 = tile_gx * tile_w;
        const ty0 = tile_gy * tile_h;
        const tx1 = @min(img_w, tx0 + tile_w);
        const ty1 = @min(img_h, ty0 + tile_h);
        const tw = tx1 - tx0;
        const th = ty1 - ty0;

        // Allocate components for this tile
        const t_comps = try allocator.alloc(TileComponent, num_comps);
        defer {
            for (t_comps) |*tc| tc.deinit(allocator);
            allocator.free(t_comps);
        }

        for (t_comps) |*tc| {
            tc.resolutions = try allocator.alloc(ResolutionLevel, num_levels + 1);
            for (tc.resolutions) |*r| r.* = ResolutionLevel{};
            tc.samples = try allocator.alloc(f32, @as(usize, tw) * @as(usize, th));
            @memset(tc.samples, 0.0);

            var sb_linear_idx: usize = 0;

            for (0..num_levels + 1) |r_idx| {
                const r = @as(u32, @intCast(r_idx));
                const rlevel = &tc.resolutions[r];

                const shift = num_levels - r;
                rlevel.trx0 = 0;
                rlevel.try0 = 0;
                rlevel.trx1 = (tw + ((@as(u32, 1) << @as(u5, @truncate(shift))) - 1)) >> @as(u5, @truncate(shift));
                rlevel.try1 = (th + ((@as(u32, 1) << @as(u5, @truncate(shift))) - 1)) >> @as(u5, @truncate(shift));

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

                    const sub_x: u32 = if (sb_type == .hl or sb_type == .hh) 1 else 0;
                    const sub_y: u32 = if (sb_type == .lh or sb_type == .hh) 1 else 0;

                    const s_shift = if (r == 0) num_levels else num_levels - r + 1;
                    const div = @as(u32, 1) << @as(u5, @truncate(s_shift));
                    const off_x = if (r == 0) 0 else sub_x * (@as(u32, 1) << @as(u5, @truncate(num_levels - r)));
                    const off_y = if (r == 0) 0 else sub_y * (@as(u32, 1) << @as(u5, @truncate(num_levels - r)));

                    sb.tbx0 = 0;
                    sb.tby0 = 0;
                    sb.tbx1 = if (tw > off_x) (tw - off_x + div - 1) / div else 0;
                    sb.tby1 = if (th > off_y) (th - off_y + div - 1) / div else 0;

                    sb.num_cblks_x = (sb.tbx1 + cblk_size_x - 1) / cblk_size_x;
                    sb.num_cblks_y = (sb.tby1 + cblk_size_y - 1) / cblk_size_y;

                    const total_cblks = @as(usize, sb.num_cblks_x) * @as(usize, sb.num_cblks_y);
                    sb.cblks = try allocator.alloc(CodeBlock, total_cblks);
                    for (sb.cblks) |*cb| cb.* = CodeBlock{};

                    for (0..sb.num_cblks_y) |cby| {
                        for (0..sb.num_cblks_x) |cbx| {
                            const cb = &sb.cblks[cby * sb.num_cblks_x + cbx];
                            cb.x0 = @as(u32, @intCast(cbx)) * cblk_size_x;
                            cb.y0 = @as(u32, @intCast(cby)) * cblk_size_y;
                            cb.x1 = @min(sb.tbx1, cb.x0 + cblk_size_x);
                            cb.y1 = @min(sb.tby1, cb.y0 + cblk_size_y);
                            cb.w = cb.x1 - cb.x0;
                            cb.h = cb.y1 - cb.y0;
                        }
                    }

                    sb.step_size = qcd_subbands[sb_linear_idx];
                    const eps = qcd_eps[sb_linear_idx];
                    sb.k_max = eps + guard_bits - 1;
                    sb_linear_idx += 1;

                    sb.incl_tree = try TagTree.create(allocator, sb.num_cblks_x, sb.num_cblks_y);
                    sb.zero_bp_tree = try TagTree.create(allocator, sb.num_cblks_x, sb.num_cblks_y);
                }
            }
        }

        // Parse packets for this tile
        var bit_reader = BitReader.init(tile_stream);

        // Progression dispatcher
        const is_rlcp = (prog_order == 1);
        const is_cprl = (prog_order == 4);

        const loop_outer = if (is_rlcp) num_levels + 1 else if (is_cprl) num_comps else num_layers;
        const loop_mid = if (is_rlcp) num_layers else if (is_cprl) num_levels + 1 else num_levels + 1;
        const loop_inner = if (is_rlcp) num_comps else if (is_cprl) num_layers else num_comps;

        for (0..loop_outer) |o_val| {
            for (0..loop_mid) |m_val| {
                for (0..loop_inner) |i_val| {
                    const r = if (is_rlcp) o_val else if (is_cprl) m_val else m_val;
                    const l = if (is_rlcp) m_val else if (is_cprl) i_val else o_val;
                    const c = if (is_rlcp) i_val else if (is_cprl) o_val else i_val;

                    const tc = &t_comps[c];
                    const rlevel = &tc.resolutions[r];

                    const is_present = bit_reader.readBit();
                    if (is_present == 0) {
                        bit_reader.alignByte();
                        continue;
                    }

                    var pkt_cblks: [4096]*CodeBlock = undefined;
                    var pkt_lens: [4096]u32 = undefined;
                    var num_cblks_in_pkt: usize = 0;

                    for (rlevel.subbands) |*sb| {
                        for (0..sb.num_cblks_y) |cby| {
                            for (0..sb.num_cblks_x) |cbx| {
                                const cb = &sb.cblks[cby * sb.num_cblks_x + cbx];

                                if (!cb.included) {
                                    const is_incl = sb.incl_tree.decode(@intCast(cbx), @intCast(cby), @as(u32, @intCast(l)) + 1, &bit_reader);
                                    if (!is_incl) continue;

                                    cb.included = true;
                                    var z_val: u32 = 0;
                                    while (z_val < 32) : (z_val += 1) {
                                        if (sb.zero_bp_tree.decode(@intCast(cbx), @intCast(cby), z_val + 1, &bit_reader)) break;
                                    }
                                    cb.zero_bp = z_val;
                                } else {
                                    if (bit_reader.readBit() == 0) continue;
                                }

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
                                            passes = 38 + bit_reader.readBits(7);
                                        }
                                    }
                                }
                                cb.total_passes += passes;

                                while (bit_reader.readBit() == 1) {
                                    cb.lblock += 1;
                                }

                                const floor_log2: u5 = if (passes <= 1) 0 else @as(u5, @truncate(31 - @clz(passes)));
                                const len_bits = @as(u5, @truncate(cb.lblock)) + floor_log2;
                                const data_len = bit_reader.readBits(len_bits);

                                if (data_len > 0 and num_cblks_in_pkt < 4096) {
                                    pkt_cblks[num_cblks_in_pkt] = cb;
                                    pkt_lens[num_cblks_in_pkt] = data_len;
                                    num_cblks_in_pkt += 1;
                                }
                            }
                        }
                    }


                    bit_reader.alignByte();

                    // Read packet body bytes
                    var k: usize = 0;
                    while (k < num_cblks_in_pkt) : (k += 1) {
                        const cb = pkt_cblks[k];
                        const dlen = pkt_lens[k];
                        if (bit_reader.byte_pos + dlen <= bit_reader.data.len) {
                            const chunk = bit_reader.data[bit_reader.byte_pos .. bit_reader.byte_pos + dlen];
                            try cb.data.appendSlice(allocator, chunk);
                            bit_reader.byte_pos += dlen;
                        }
                    }
                    if (num_cblks_in_pkt > 0) {
                        // std.debug.print("[DEBUG PKT] r={} l={} c={} num_cblks={}\n", .{ r, l, c, num_cblks_in_pkt });
                    }
                }
            }
        }
        // Decode code-blocks in this tile
        for (t_comps) |*tc| {
            for (tc.resolutions) |*rlevel| {
                for (rlevel.subbands) |*sb| {
                    for (sb.cblks) |*cb| {
                        decodeCodeBlock(cb, sb.subband_type, sb.k_max, is_reversible);
                    }
                }
            }
        }





        // IDWT Wavelet synthesis
        for (t_comps) |*tc| {
            const r0 = &tc.resolutions[0];
            const sb_ll = &r0.subbands[0];
            const w0 = r0.trx1 - r0.trx0;
            const h0 = r0.try1 - r0.try0;


            for (sb_ll.cblks) |*cb| {
                for (0..cb.h) |y| {
                    for (0..cb.w) |x| {
                        const gx = cb.x0 + @as(u32, @intCast(x));
                        const gy = cb.y0 + @as(u32, @intCast(y));
                        if (gx < w0 and gy < h0) {
                            const val = @as(f32, @floatFromInt(cb.coeffs[y][x])) * sb_ll.step_size;
                            tc.samples[gy * tw + gx] = val;
                        }
                    }
                }
            }

            var r: usize = 1;
            while (r <= num_levels) : (r += 1) {
                const rlevel = &tc.resolutions[r];
                const w_r = rlevel.trx1 - rlevel.trx0;
                const h_r = rlevel.try1 - rlevel.try0;

                const sb_hl = &rlevel.subbands[0];
                const sb_lh = &rlevel.subbands[1];
                const sb_hh = &rlevel.subbands[2];

                const w_low = (w_r + 1) >> 1;
                const h_low = (h_r + 1) >> 1;

                var synth_buf = try allocator.alloc(f32, @as(usize, w_r) * @as(usize, h_r));
                defer allocator.free(synth_buf);
                @memset(synth_buf, 0.0);

                for (sb_hl.cblks) |*cb| {
                    for (0..cb.h) |y| {
                        for (0..cb.w) |x| {
                            const gx = w_low + cb.x0 + @as(u32, @intCast(x));
                            const gy = cb.y0 + @as(u32, @intCast(y));
                            if (gx < w_r and gy < h_low) {
                                synth_buf[gy * w_r + gx] = @as(f32, @floatFromInt(cb.coeffs[y][x])) * sb_hl.step_size;
                            }
                        }
                    }
                }
                for (sb_lh.cblks) |*cb| {
                    for (0..cb.h) |y| {
                        for (0..cb.w) |x| {
                            const gx = cb.x0 + @as(u32, @intCast(x));
                            const gy = h_low + cb.y0 + @as(u32, @intCast(y));
                            if (gx < w_low and gy < h_r) {
                                synth_buf[gy * w_r + gx] = @as(f32, @floatFromInt(cb.coeffs[y][x])) * sb_lh.step_size;
                            }
                        }
                    }
                }
                for (sb_hh.cblks) |*cb| {
                    for (0..cb.h) |y| {
                        for (0..cb.w) |x| {
                            const gx = w_low + cb.x0 + @as(u32, @intCast(x));
                            const gy = h_low + cb.y0 + @as(u32, @intCast(y));
                            if (gx < w_r and gy < h_r) {
                                synth_buf[gy * w_r + gx] = @as(f32, @floatFromInt(cb.coeffs[y][x])) * sb_hh.step_size;
                            }
                        }
                    }
                }

                for (0..h_low) |y| {
                    for (0..w_low) |x| {
                        synth_buf[y * w_r + x] = tc.samples[y * tw + x];
                    }
                }

                var col_low: [4096]f32 = undefined;
                var col_high: [4096]f32 = undefined;
                var col_out: [4096]f32 = undefined;
                const h_high = h_r - h_low;

                for (0..w_r) |x| {
                    for (0..h_low) |y| col_low[y] = synth_buf[y * w_r + x];
                    for (0..h_high) |y| col_high[y] = synth_buf[(h_low + y) * w_r + x];
                    if (is_reversible) {
                        idwt1D53(col_out[0..h_r], col_low[0..h_low], col_high[0..h_high]);
                    } else {
                        idwt1D97(col_out[0..h_r], col_low[0..h_low], col_high[0..h_high]);
                    }
                    for (0..h_r) |y| synth_buf[y * w_r + x] = col_out[y];
                }

                var row_low: [4096]f32 = undefined;
                var row_high: [4096]f32 = undefined;
                var row_out: [4096]f32 = undefined;
                const w_high = w_r - w_low;

                for (0..h_r) |y| {
                    for (0..w_low) |x| row_low[x] = synth_buf[y * w_r + x];
                    for (0..w_high) |x| row_high[x] = synth_buf[y * w_r + w_low + x];
                    if (is_reversible) {
                        idwt1D53(row_out[0..w_r], row_low[0..w_low], row_high[0..w_high]);
                    } else {
                        idwt1D97(row_out[0..w_r], row_low[0..w_low], row_high[0..w_high]);
                    }
                    for (0..w_r) |x| tc.samples[y * tw + x] = row_out[x];
                }
            }
        }

        // MCT
        if (mct == 1 and num_comps >= 3) {
            const tile_pixel_count = @as(usize, tw) * @as(usize, th);
            const y0 = t_comps[0].samples;
            const y1 = t_comps[1].samples;
            const y2 = t_comps[2].samples;

            if (is_reversible) {
                for (0..tile_pixel_count) |i| {
                    const y = y0[i];
                    const u = y1[i];
                    const v = y2[i];
                    const g = y - @as(f32, @floatFromInt((@as(i32, @intFromFloat(u)) + @as(i32, @intFromFloat(v))) >> 2));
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

        // Copy tile samples into destination image buffer at (tx0, ty0)
        for (0..th) |ty| {
            const dest_y = ty0 + @as(u32, @intCast(ty));
            for (0..tw) |tx| {
                const dest_x = tx0 + @as(u32, @intCast(tx));
                const dest_p = @as(usize, dest_y) * @as(usize, img_w) + dest_x;
                const src_p = ty * @as(usize, tw) + tx;

                for (0..out_comps) |c| {
                    const raw_f = t_comps[c].samples[src_p];
                    const shifted = raw_f + 128.0;
                    const clamped: u8 = @intCast(std.math.clamp(@as(i32, @intFromFloat(std.math.round(shifted))), 0, 255));
                    out_data[dest_p * @as(usize, out_comps) + c] = clamped;
                }
            }
        }
    }

    return Image{
        .width = img_w,
        .height = img_h,
        .channels = out_comps,
        .data = out_data,
    };
}

test "decode extracted JPX objects" {
    const testing_allocator = std.testing.allocator;
    const obj_ids = [_]u32{ 86, 87, 119 };
    for (obj_ids) |id| {
        var path_buf: [64]u8 = undefined;
        const path = try std.fmt.bufPrint(&path_buf, "/tmp/jpx_test/obj_{}.j2k", .{id});
        const file = std.fs.cwd().openFile(path, .{}) catch continue;
        defer file.close();
        const content = try file.readToEndAlloc(testing_allocator, 10 * 1024 * 1024);
        defer testing_allocator.free(content);

        var img = decode(testing_allocator, content) catch |err| {
            return err;
        };
        defer img.deinit(testing_allocator);

        try std.testing.expect(img.width > 0 and img.height > 0);
        try std.testing.expect(img.channels > 0);
        try std.testing.expectEqual(@as(usize, img.width) * img.height * img.channels, img.data.len);
    }
}



