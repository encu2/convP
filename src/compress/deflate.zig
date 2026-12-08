const std = @import("std");
const Adler32 = @import("adler32.zig").Adler32;

/// Streaming BitWriter for Deflate (LSB-first)
pub const BitWriter = struct {
    bit_buf: u64 = 0,
    bits_in_buf: u8 = 0,
    out_buf: []u8,
    pos: usize = 0,

    pub fn init(out_buf: []u8) BitWriter {
        return .{ .out_buf = out_buf };
    }

    pub inline fn writeBits(self: *BitWriter, bits: u32, count: u8) void {
        if (count == 0) return;
        self.bit_buf |= (@as(u64, bits) & ((@as(u64, 1) << @intCast(count)) - 1)) << @intCast(self.bits_in_buf);
        self.bits_in_buf += count;
        if (self.bits_in_buf >= 32) {
            std.mem.writeInt(u32, self.out_buf[self.pos..][0..4], @truncate(self.bit_buf), .little);
            self.pos += 4;
            self.bit_buf >>= 32;
            self.bits_in_buf -= 32;
        }
    }

    pub inline fn flushBytes(self: *BitWriter) void {
        while (self.bits_in_buf >= 8) {
            self.out_buf[self.pos] = @truncate(self.bit_buf);
            self.pos += 1;
            self.bit_buf >>= 8;
            self.bits_in_buf -= 8;
        }
        if (self.bits_in_buf > 0) {
            self.out_buf[self.pos] = @truncate(self.bit_buf);
            self.pos += 1;
            self.bit_buf = 0;
            self.bits_in_buf = 0;
        }
    }
};

inline fn reverseBits(val: u16, len: u8) u16 {
    if (len == 0) return 0;
    return @bitReverse(val) >> @intCast(16 - len);
}

/// Fixed Huffman precomputed tables (RFC 1951)
pub const FixedTables = struct {
    lit_code: [288]u16,
    lit_len: [288]u8,
    dist_code: [32]u16,
    dist_len: [32]u8,

    pub const instance: FixedTables = blk: {
        @setEvalBranchQuota(50000);
        var fc: [288]u16 = undefined;
        var fl: [288]u8 = undefined;
        var dc: [32]u16 = undefined;
        var dl: [32]u8 = undefined;

        for (0..144) |i| {
            const code: u16 = @intCast(0x30 + i);
            fl[i] = 8;
            fc[i] = reverseBits(code, 8);
        }
        for (144..256) |i| {
            const code: u16 = @intCast(0x190 + (i - 144));
            fl[i] = 9;
            fc[i] = reverseBits(code, 9);
        }
        for (256..280) |i| {
            const code: u16 = @intCast(i - 256);
            fl[i] = 7;
            fc[i] = reverseBits(code, 7);
        }
        for (280..288) |i| {
            const code: u16 = @intCast(0xC0 + (i - 280));
            fl[i] = 8;
            fc[i] = reverseBits(code, 8);
        }
        for (0..32) |i| {
            const code: u16 = @intCast(i);
            dl[i] = 5;
            dc[i] = reverseBits(code, 5);
        }

        break :blk .{
            .lit_code = fc,
            .lit_len = fl,
            .dist_code = dc,
            .dist_len = dl,
        };
    };
};

const LENGTH_CODE_BASE = [29]u16{
    3,  4,  5,  6,  7,  8,  9,  10, 11,  13,  15,  17,  19,  23,  27,
    31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258,
};
const LENGTH_EXTRA_BITS = [29]u8{
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2,
    2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0,
};

const DIST_CODE_BASE = [30]u16{
    1,    2,    3,    4,    5,    7,    9,    13,    17,    25,
    33,   49,   65,   97,   129,  193,  257,  385,   513,   769,
    1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577,
};
const DIST_EXTRA_BITS = [30]u8{
    0, 0, 0, 0, 1, 1, 2,  2,  3,  3,
    4, 4, 5, 5, 6, 6, 7,  7,  8,  8,
    9, 9, 10, 10, 11, 11, 12, 12, 13, 13,
};

const CODE_LENGTH_ORDER = [19]u8{
    16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15,
};

const LengthLutEntry = struct {
    code: u16,
    extra: u16,
    bits: u8,
};

const LENGTH_LUT: [259]LengthLutEntry = blk: {
    @setEvalBranchQuota(20000);
    var lut: [259]LengthLutEntry = [_]LengthLutEntry{.{ .code = 0, .extra = 0, .bits = 0 }} ** 259;
    for (3..259) |len| {
        var i: usize = 0;
        while (i < 28) : (i += 1) {
            if (len < LENGTH_CODE_BASE[i + 1]) break;
        }
        lut[len] = .{
            .code = @intCast(257 + i),
            .extra = @intCast(len - LENGTH_CODE_BASE[i]),
            .bits = LENGTH_EXTRA_BITS[i],
        };
    }
    break :blk lut;
};

/// 512-byte O(1) distance code lookup table (zlib layout: 0..255 for dist 1..256, 256..511 for (dist-1)>>7)
const DIST_CODE_LUT: [512]u8 = blk: {
    @setEvalBranchQuota(20000);
    var lut: [512]u8 = [_]u8{0} ** 512;
    for (1..257) |d| {
        var i: usize = 0;
        while (i < 29 and d >= DIST_CODE_BASE[i + 1]) : (i += 1) {}
        lut[d - 1] = @intCast(i);
    }
    for (2..256) |k| {
        const d = (k << 7) + 1;
        var i: usize = 16;
        while (i < 29 and d >= DIST_CODE_BASE[i + 1]) : (i += 1) {}
        lut[256 + k] = @intCast(i);
    }
    break :blk lut;
};

inline fn getLengthInfo(len: u16) LengthLutEntry {
    return LENGTH_LUT[len];
}

inline fn getDistInfo(dist: u16) struct { code: u8, extra: u16, bits: u8 } {
    const d_minus_1 = dist - 1;
    const code = if (d_minus_1 < 256)
        DIST_CODE_LUT[d_minus_1]
    else
        DIST_CODE_LUT[256 + (d_minus_1 >> 7)];
    return .{
        .code = code,
        .extra = dist - DIST_CODE_BASE[code],
        .bits = DIST_EXTRA_BITS[code],
    };
}

const SymFreq = struct {
    freq: u32,
    sym: u16,

    fn lessThan(_: void, a: SymFreq, b: SymFreq) bool {
        if (a.freq != b.freq) return a.freq < b.freq;
        return a.sym < b.sym;
    }
};

/// Builds Kraft-complete length-limited canonical Huffman code lengths (`<= max_bits`).
/// Guarantees at least 2 non-zero symbols so the resulting binary tree has exact Kraft sum == 1.0
/// for 100% compatibility across all strict PNG/ZLIB decoders.
pub fn buildLimitedCodeLengths(freqs: []const u32, lengths: []u8, comptime max_bits: u8) void {
    std.debug.assert(freqs.len == lengths.len);
    std.debug.assert(freqs.len >= 2 and freqs.len <= 288);
    @memset(lengths, 0);

    var active: [288]SymFreq = undefined;
    var m: usize = 0;
    for (freqs, 0..) |f, s| {
        if (f > 0) {
            active[m] = .{ .freq = f, .sym = @intCast(s) };
            m += 1;
        }
    }

    if (m == 0) {
        lengths[0] = 1;
        lengths[1] = 1;
        return;
    }
    if (m == 1) {
        const s0 = active[0].sym;
        lengths[s0] = 1;
        lengths[if (s0 == 0) 1 else 0] = 1;
        return;
    }
    if (m == 2) {
        lengths[active[0].sym] = 1;
        lengths[active[1].sym] = 1;
        return;
    }

    std.mem.sort(SymFreq, active[0..m], {}, SymFreq.lessThan);

    // Two-queue O(M) binary Huffman tree construction on sorted leaves
    var node_freq: [576]u64 = undefined;
    var node_parent: [576]u16 = undefined;
    for (0..m) |i| {
        node_freq[i] = active[i].freq;
    }

    var leaf_idx: usize = 0;
    var int_idx: usize = m;
    var num_nodes: usize = m;

    while (num_nodes < 2 * m - 1) {
        var a: usize = undefined;
        if (leaf_idx < m and (int_idx >= num_nodes or node_freq[leaf_idx] <= node_freq[int_idx])) {
            a = leaf_idx;
            leaf_idx += 1;
        } else {
            a = int_idx;
            int_idx += 1;
        }

        var b: usize = undefined;
        if (leaf_idx < m and (int_idx >= num_nodes or node_freq[leaf_idx] <= node_freq[int_idx])) {
            b = leaf_idx;
            leaf_idx += 1;
        } else {
            b = int_idx;
            int_idx += 1;
        }

        node_freq[num_nodes] = node_freq[a] + node_freq[b];
        node_parent[a] = @intCast(num_nodes);
        node_parent[b] = @intCast(num_nodes);
        num_nodes += 1;
    }

    var node_depth: [576]u8 = undefined;
    const root = num_nodes - 1;
    node_depth[root] = 0;
    var idx = root;
    var needs_clamp = false;
    while (idx > 0) {
        idx -= 1;
        const d = node_depth[node_parent[idx]] + 1;
        node_depth[idx] = d;
        if (idx < m and d > max_bits) {
            needs_clamp = true;
        }
    }

    var d: [288]u8 = undefined;
    for (0..m) |i| {
        d[i] = if (node_depth[i] > max_bits) max_bits else node_depth[i];
    }

    if (needs_clamp) {
        const target: u32 = @as(u32, 1) << @intCast(max_bits);
        var kraft: u32 = 0;
        for (0..m) |i| {
            kraft += @as(u32, 1) << @intCast(max_bits - d[i]);
        }

        // Step 1: Resolve Kraft overflow by lengthening lowest-frequency symbols with d[i] < max_bits
        while (kraft > target) {
            for (0..m) |i| {
                if (d[i] < max_bits) {
                    d[i] += 1;
                    kraft -= @as(u32, 1) << @intCast(max_bits - d[i]);
                    break;
                }
            }
        }

        // Step 2: Resolve Kraft underflow by shortening highest-frequency symbols where gain fits
        while (kraft < target) {
            var rev = m;
            while (rev > 0) {
                rev -= 1;
                if (d[rev] > 1) {
                    const gain: u32 = @as(u32, 1) << @intCast(max_bits - d[rev]);
                    if (kraft + gain <= target) {
                        d[rev] -= 1;
                        kraft += gain;
                        if (kraft == target) break;
                    }
                }
            }
        }
    }

    for (0..m) |i| {
        lengths[active[i].sym] = d[i];
    }
}

pub fn buildCanonicalCodes(lengths: []const u8, codes: []u16) void {
    std.debug.assert(lengths.len == codes.len);
    var bl_count = [_]u16{0} ** 16;
    for (lengths) |l| {
        bl_count[l] += 1;
    }
    bl_count[0] = 0;

    var next_code = [_]u16{0} ** 16;
    var code: u16 = 0;
    for (1..16) |bits| {
        code = (code + bl_count[bits - 1]) << 1;
        next_code[bits] = code;
    }

    for (lengths, 0..) |l, sym| {
        if (l != 0) {
            const c = next_code[l];
            next_code[l] += 1;
            codes[sym] = reverseBits(c, l);
        } else {
            codes[sym] = 0;
        }
    }
}

const ClToken = struct {
    sym: u8,
    extra: u8,
    extra_bits: u8,
};

fn encodeCodeLengthRle(combined: []const u8, out: []ClToken, cl_freq: *[19]u32) usize {
    @memset(cl_freq, 0);
    var out_len: usize = 0;
    var i: usize = 0;

    while (i < combined.len) {
        const val = combined[i];
        var run: usize = 1;
        while (i + run < combined.len and combined[i + run] == val) : (run += 1) {}
        i += run;

        if (val == 0) {
            while (run >= 11) {
                const chunk = @min(run, 138);
                out[out_len] = .{ .sym = 18, .extra = @intCast(chunk - 11), .extra_bits = 7 };
                out_len += 1;
                cl_freq[18] += 1;
                run -= chunk;
            }
            if (run >= 3) {
                out[out_len] = .{ .sym = 17, .extra = @intCast(run - 3), .extra_bits = 3 };
                out_len += 1;
                cl_freq[17] += 1;
            } else {
                while (run > 0) : (run -= 1) {
                    out[out_len] = .{ .sym = 0, .extra = 0, .extra_bits = 0 };
                    out_len += 1;
                    cl_freq[0] += 1;
                }
            }
        } else {
            // Emit first occurrence literally
            out[out_len] = .{ .sym = val, .extra = 0, .extra_bits = 0 };
            out_len += 1;
            cl_freq[val] += 1;
            run -= 1;

            while (run >= 3) {
                const chunk = @min(run, 6);
                out[out_len] = .{ .sym = 16, .extra = @intCast(chunk - 3), .extra_bits = 2 };
                out_len += 1;
                cl_freq[16] += 1;
                run -= chunk;
            }
            while (run > 0) : (run -= 1) {
                out[out_len] = .{ .sym = val, .extra = 0, .extra_bits = 0 };
                out_len += 1;
                cl_freq[val] += 1;
            }
        }
    }

    return out_len;
}

const LzToken = struct {
    /// Literal byte `0..255` when `dist == 0`, or match length `3..258` when `dist > 0`.
    lc: u16,
    /// `0` for literal, `1..32768` for LZ77 match distance.
    dist: u16,
};

/// High-ratio Streaming Deflate Compressor (RFC 1950 / RFC 1951).
/// Uses contiguous sliding window, u32 absolute stream positions, lazy LZ77 matching,
/// and per-block exact bit-cost selection among Stored, Fixed Huffman, and Dynamic Huffman.
pub const StreamingDeflate = struct {
    pub const MAX_DIST: usize = 32768;
    const WINDOW_MASK: u32 = MAX_DIST - 1;
    const MIN_MATCH: usize = 3;
    const MAX_MATCH: usize = 258;
    const BLOCK_RAW_CAP: usize = 49152; // 48 KB (< 65535 so Stored block LEN never overflows u16)
    const LOOKAHEAD_CAP: usize = 264;
    const BUF_SIZE: usize = 98304; // 96 KB contiguous window + active block + lookahead
    const MAX_TOKENS: usize = BLOCK_RAW_CAP + MAX_MATCH + 8;

    const HASH_BITS: u5 = 15;
    const HASH_SIZE: usize = 1 << HASH_BITS;

    const GOOD_LENGTH: usize = 12;
    const MAX_LAZY: usize = 24;
    const NICE_LENGTH: usize = 160;
    const MAX_CHAIN: usize = 32;
    const TOO_FAR: usize = 4096;

    buf: []u8,
    head: []u32,
    prev: []u32,
    tokens: []LzToken,

    block_start: usize = 0,
    pos: usize = 0,
    fill: usize = 0,
    abs_base: u32 = 1,
    num_tokens: usize = 0,

    lit_freq: [286]u32 = [_]u32{0} ** 286,
    dist_freq: [30]u32 = [_]u32{0} ** 30,

    adler: Adler32 = Adler32.init(),
    writer: BitWriter,
    chunk_buffer: []u8,

    write_fn: *const fn (ctx: *anyopaque, chunk: []const u8) anyerror!void,
    ctx: *anyopaque,

    zlib_wrapper: bool = true,
    started: bool = false,

    pub fn init(
        allocator: std.mem.Allocator,
        chunk_buffer: []u8,
        write_fn: *const fn (ctx: *anyopaque, chunk: []const u8) anyerror!void,
        ctx: *anyopaque,
    ) !*StreamingDeflate {
        return initOptions(allocator, chunk_buffer, write_fn, ctx, true);
    }

    pub fn initOptions(
        allocator: std.mem.Allocator,
        chunk_buffer: []u8,
        write_fn: *const fn (ctx: *anyopaque, chunk: []const u8) anyerror!void,
        ctx: *anyopaque,
        zlib_wrapper: bool,
    ) !*StreamingDeflate {
        std.debug.assert(chunk_buffer.len >= 32);

        const self = try allocator.create(StreamingDeflate);
        errdefer allocator.destroy(self);

        self.buf = try allocator.alloc(u8, BUF_SIZE);
        errdefer allocator.free(self.buf);

        self.head = try allocator.alloc(u32, HASH_SIZE);
        errdefer allocator.free(self.head);

        self.prev = try allocator.alloc(u32, MAX_DIST);
        errdefer allocator.free(self.prev);

        self.tokens = try allocator.alloc(LzToken, MAX_TOKENS);
        errdefer allocator.free(self.tokens);

        @memset(self.head, 0);
        @memset(self.prev, 0);

        self.block_start = 0;
        self.pos = 0;
        self.fill = 0;
        self.abs_base = 1;
        self.num_tokens = 0;
        self.lit_freq = [_]u32{0} ** 286;
        self.dist_freq = [_]u32{0} ** 30;
        self.adler = Adler32.init();
        self.writer = BitWriter.init(chunk_buffer);
        self.chunk_buffer = chunk_buffer;
        self.write_fn = write_fn;
        self.ctx = ctx;
        self.zlib_wrapper = zlib_wrapper;
        self.started = false;

        return self;
    }

    /// Resets encoder state for zero-allocation reuse across parallel chunks/waves.
    pub fn reset(
        self: *StreamingDeflate,
        chunk_buffer: []u8,
        write_fn: *const fn (ctx: *anyopaque, chunk: []const u8) anyerror!void,
        ctx: *anyopaque,
        zlib_wrapper: bool,
    ) void {
        const next_base: u64 = @as(u64, self.abs_base) + self.fill + MAX_DIST + 16;
        if (next_base >= 0x4000_0000) {
            @memset(self.head, 0);
            @memset(self.prev, 0);
            self.abs_base = 1;
        } else {
            self.abs_base = @intCast(next_base);
        }

        self.block_start = 0;
        self.pos = 0;
        self.fill = 0;
        self.num_tokens = 0;
        self.lit_freq = [_]u32{0} ** 286;
        self.dist_freq = [_]u32{0} ** 30;
        self.adler = Adler32.init();
        self.writer = BitWriter.init(chunk_buffer);
        self.chunk_buffer = chunk_buffer;
        self.write_fn = write_fn;
        self.ctx = ctx;
        self.zlib_wrapper = zlib_wrapper;
        self.started = false;
    }

    pub fn deinit(self: *StreamingDeflate, allocator: std.mem.Allocator) void {
        allocator.free(self.tokens);
        allocator.free(self.prev);
        allocator.free(self.head);
        allocator.free(self.buf);
        allocator.destroy(self);
    }

    inline fn ensureOutSpace(self: *StreamingDeflate, needed: usize) !void {
        if (self.writer.pos + needed > self.chunk_buffer.len) {
            if (self.writer.pos > 0) {
                try self.write_fn(self.ctx, self.chunk_buffer[0..self.writer.pos]);
                self.writer.pos = 0;
            }
        }
    }

    inline fn hash3(b0: u8, b1: u8, b2: u8) usize {
        const v: u32 = (@as(u32, b0) << 16) | (@as(u32, b1) << 8) | @as(u32, b2);
        return @intCast((v *% 0x1E35A7BD) >> (32 - @as(u6, HASH_BITS)));
    }

    inline fn insertHash(self: *StreamingDeflate, idx: usize) u32 {
        const h = hash3(self.buf[idx], self.buf[idx + 1], self.buf[idx + 2]);
        const abs_p: u32 = self.abs_base + @as(u32, @intCast(idx));
        const old_head = self.head[h];
        self.prev[abs_p & WINDOW_MASK] = old_head;
        self.head[h] = abs_p;
        return old_head;
    }

    inline fn isLen3Profitable(self: *const StreamingDeflate, idx: usize, dist: usize) bool {
        if (dist > TOO_FAR) return false;
        const b0 = self.buf[idx];
        const b1 = self.buf[idx + 1];
        const b2 = self.buf[idx + 2];
        // Small signed residuals (-4..+4) receive 3..4-bit Dynamic Huffman literal codes,
        // so length-3 matches are only profitable at very short distances (<= 8).
        if ((b0 +% 4) <= 8 and (b1 +% 4) <= 8 and (b2 +% 4) <= 8) {
            return dist <= 8;
        }
        return true;
    }

    fn rebasePositionsIfNeeded(self: *StreamingDeflate) void {
        if (self.abs_base < 0x4000_0000) return;
        const delta: u32 = (self.abs_base - 1) & ~WINDOW_MASK;
        if (delta == 0) return;
        for (self.head) |*entry| {
            entry.* = entry.* -| delta;
        }
        for (self.prev) |*entry| {
            entry.* = entry.* -| delta;
        }
        self.abs_base -= delta;
    }

    fn slideWindow(self: *StreamingDeflate) void {
        if (self.pos <= MAX_DIST) return;
        const drop = self.pos - MAX_DIST;
        // Never drop bytes belonging to an unflushed block
        const safe_drop = @min(drop, self.block_start);
        if (safe_drop == 0) return;

        const rem = self.fill - safe_drop;
        std.mem.copyForwards(u8, self.buf[0..rem], self.buf[safe_drop..self.fill]);
        self.block_start -= safe_drop;
        self.pos -= safe_drop;
        self.fill = rem;
        self.abs_base += @intCast(safe_drop);
        self.rebasePositionsIfNeeded();
    }

    inline fn recordLiteral(self: *StreamingDeflate, byte: u8) void {
        self.tokens[self.num_tokens] = .{ .lc = byte, .dist = 0 };
        self.num_tokens += 1;
        self.lit_freq[byte] += 1;
    }

    inline fn recordMatch(self: *StreamingDeflate, len: u16, dist: u16) void {
        self.tokens[self.num_tokens] = .{ .lc = len, .dist = dist };
        self.num_tokens += 1;
        const linfo = getLengthInfo(len);
        const dinfo = getDistInfo(dist);
        self.lit_freq[linfo.code] += 1;
        self.dist_freq[dinfo.code] += 1;
    }

    fn findMatch(
        self: *const StreamingDeflate,
        cur: usize,
        match_head: u32,
        max_len: usize,
        prev_best: usize,
    ) struct { len: usize, dist: usize } {
        if (max_len < MIN_MATCH) return .{ .len = 0, .dist = 0 };

        const cur_abs: u32 = self.abs_base + @as(u32, @intCast(cur));
        var best_len: usize = @max(MIN_MATCH - 1, prev_best);
        var best_dist: usize = 0;

        // Fast check for distance-1 RLE run (solid fills and zero residuals)
        if (cur > 0) {
            const prev_b = self.buf[cur - 1];
            if (self.buf[cur] == prev_b and self.buf[cur + 1] == prev_b and self.buf[cur + 2] == prev_b) {
                const pat64: u64 = @as(u64, prev_b) * 0x0101010101010101;
                var rlen: usize = 0;
                while (rlen + 8 <= max_len) {
                    const v = std.mem.readInt(u64, self.buf[cur + rlen ..][0..8], .little);
                    const diff = v ^ pat64;
                    if (diff != 0) {
                        rlen += @ctz(diff) >> 3;
                        break;
                    }
                    rlen += 8;
                } else {
                    while (rlen < max_len and self.buf[cur + rlen] == prev_b) : (rlen += 1) {}
                }
                if (rlen > best_len) {
                    best_len = rlen;
                    best_dist = 1;
                    if (rlen >= max_len) return .{ .len = rlen, .dist = 1 };
                }
            }
        }

        if (match_head == 0) {
            if (best_dist == 0) return .{ .len = 0, .dist = 0 };
            return .{ .len = best_len, .dist = best_dist };
        }

        var steps: usize = if (prev_best >= GOOD_LENGTH) (MAX_CHAIN >> 2) else MAX_CHAIN;
        const nice = @min(NICE_LENGTH, max_len);
        var cand_abs = match_head;

        while (steps > 0) : (steps -= 1) {
            if (cand_abs == 0 or cand_abs < self.abs_base) break;
            const dist: usize = @intCast(cur_abs - cand_abs);
            if (dist == 0 or dist > MAX_DIST) break;

            const cand: usize = @intCast(cand_abs - self.abs_base);

            if (best_len < max_len and
                self.buf[cand + best_len] == self.buf[cur + best_len] and
                self.buf[cand + best_len - 1] == self.buf[cur + best_len - 1] and
                self.buf[cand] == self.buf[cur])
            {
                var mlen: usize = 0;
                while (mlen + 8 <= max_len) {
                    const a = std.mem.readInt(u64, self.buf[cand + mlen ..][0..8], .little);
                    const b = std.mem.readInt(u64, self.buf[cur + mlen ..][0..8], .little);
                    const diff = a ^ b;
                    if (diff != 0) {
                        mlen += @ctz(diff) >> 3;
                        break;
                    }
                    mlen += 8;
                } else {
                    while (mlen < max_len and self.buf[cand + mlen] == self.buf[cur + mlen]) : (mlen += 1) {}
                }

                if (mlen > best_len) {
                    best_len = mlen;
                    best_dist = dist;
                    if (mlen >= nice or mlen >= max_len) break;
                }
            }

            const next_abs = self.prev[cand_abs & WINDOW_MASK];
            if (next_abs >= cand_abs) break;
            cand_abs = next_abs;
        }

        if (best_dist == 0) return .{ .len = 0, .dist = 0 };
        return .{ .len = best_len, .dist = best_dist };
    }

    fn processLz77(self: *StreamingDeflate, flush_all: bool) void {
        const limit = if (flush_all) self.fill else @min(self.fill, self.block_start + BLOCK_RAW_CAP);
        const avail_end = self.fill;

        while (self.pos < limit) {
            if (self.pos + MIN_MATCH > avail_end) {
                self.recordLiteral(self.buf[self.pos]);
                self.pos += 1;
                continue;
            }

            const max_m1 = @min(MAX_MATCH, avail_end - self.pos);
            const head1 = self.insertHash(self.pos);
            const m1 = self.findMatch(self.pos, head1, max_m1, 0);

            var len1 = m1.len;
            var dist1 = m1.dist;
            if (len1 == MIN_MATCH and !self.isLen3Profitable(self.pos, dist1)) {
                len1 = 0;
            }

            if (len1 < MIN_MATCH) {
                self.recordLiteral(self.buf[self.pos]);
                self.pos += 1;
                continue;
            }

            // Lazy evaluation at pos + 1
            var inserted_next = false;
            while (len1 < MAX_LAZY and self.pos + 1 < limit and self.pos + 1 + MIN_MATCH <= avail_end) {
                const max_m2 = @min(MAX_MATCH, avail_end - (self.pos + 1));
                const head2 = self.insertHash(self.pos + 1);
                inserted_next = true;
                const m2 = self.findMatch(self.pos + 1, head2, max_m2, len1);

                var len2 = m2.len;
                if (len2 == MIN_MATCH and !self.isLen3Profitable(self.pos + 1, m2.dist)) {
                    len2 = 0;
                }

                if (len2 > len1) {
                    // Emit current byte as literal and adopt better match at pos + 1
                    self.recordLiteral(self.buf[self.pos]);
                    self.pos += 1;
                    len1 = len2;
                    dist1 = m2.dist;
                    inserted_next = false;
                } else {
                    break;
                }
            }

            self.recordMatch(@intCast(len1), @intCast(dist1));

            // Insert interior positions into hash table (skip middle of long solid runs to preserve chain depth)
            const first_uninserted: usize = if (inserted_next) 2 else 1;
            if (len1 <= 48) {
                var k: usize = first_uninserted;
                while (k < len1) : (k += 1) {
                    if (self.pos + k + MIN_MATCH <= avail_end) {
                        _ = self.insertHash(self.pos + k);
                    }
                }
            } else {
                var k: usize = first_uninserted;
                const head_limit = @min(len1, 3);
                while (k < head_limit) : (k += 1) {
                    if (self.pos + k + MIN_MATCH <= avail_end) {
                        _ = self.insertHash(self.pos + k);
                    }
                }
                var tail_k: usize = @max(head_limit, len1 - 2);
                while (tail_k < len1) : (tail_k += 1) {
                    if (self.pos + tail_k + MIN_MATCH <= avail_end) {
                        _ = self.insertHash(self.pos + tail_k);
                    }
                }
            }

            self.pos += len1;
        }
    }

    pub fn writeHeader(self: *StreamingDeflate) !void {
        if (!self.started) {
            self.started = true;
            if (self.zlib_wrapper) {
                try self.ensureOutSpace(8);
                // ZLIB header: CMF = 0x78 (deflate, 32K window), FLG = 0x9C (default/high compression, (0x789C % 31) == 0)
                self.writer.writeBits(0x78, 8);
                self.writer.writeBits(0x9C, 8);
            }
        }
    }

    fn emitBlock(self: *StreamingDeflate, is_final: bool) !void {
        const raw_slice = self.buf[self.block_start..self.pos];
        const raw_len = raw_slice.len;
        const bfinal_bit: u32 = if (is_final) 1 else 0;

        // Include End-of-Block symbol 256
        self.lit_freq[256] = 1;

        // 1. Build Dynamic Huffman trees & compute exact bit cost
        var dyn_lit_len: [286]u8 = undefined;
        var dyn_dist_len: [30]u8 = undefined;
        buildLimitedCodeLengths(&self.lit_freq, &dyn_lit_len, 15);
        buildLimitedCodeLengths(&self.dist_freq, &dyn_dist_len, 15);

        var hlit: usize = 286;
        while (hlit > 257 and dyn_lit_len[hlit - 1] == 0) : (hlit -= 1) {}

        var hdist: usize = 30;
        while (hdist > 1 and dyn_dist_len[hdist - 1] == 0) : (hdist -= 1) {}

        var combined_lens: [316]u8 = undefined;
        @memcpy(combined_lens[0..hlit], dyn_lit_len[0..hlit]);
        @memcpy(combined_lens[hlit .. hlit + hdist], dyn_dist_len[0..hdist]);

        var cl_tokens: [320]ClToken = undefined;
        var cl_freq: [19]u32 = undefined;
        const cl_token_count = encodeCodeLengthRle(combined_lens[0 .. hlit + hdist], &cl_tokens, &cl_freq);

        var cl_len: [19]u8 = undefined;
        buildLimitedCodeLengths(&cl_freq, &cl_len, 7);

        var hclen: usize = 19;
        while (hclen > 4 and cl_len[CODE_LENGTH_ORDER[hclen - 1]] == 0) : (hclen -= 1) {}

        // Compute exact bit costs: Dynamic vs Fixed vs Stored
        var dynamic_bits: u64 = 3 + 5 + 5 + 4 + @as(u64, hclen) * 3;
        for (cl_tokens[0..cl_token_count]) |ct| {
            dynamic_bits += @as(u64, cl_len[ct.sym]) + ct.extra_bits;
        }

        var fixed_bits: u64 = 3;
        for (0..286) |s| {
            const f = self.lit_freq[s];
            if (f == 0) continue;
            const extra: u64 = if (s >= 257) LENGTH_EXTRA_BITS[s - 257] else 0;
            dynamic_bits += @as(u64, f) * (@as(u64, dyn_lit_len[s]) + extra);
            fixed_bits += @as(u64, f) * (@as(u64, FixedTables.instance.lit_len[s]) + extra);
        }
        for (0..30) |d| {
            const f = self.dist_freq[d];
            if (f == 0) continue;
            const extra: u64 = DIST_EXTRA_BITS[d];
            dynamic_bits += @as(u64, f) * (@as(u64, dyn_dist_len[d]) + extra);
            fixed_bits += @as(u64, f) * (5 + extra);
        }

        const stored_bits: u64 = if (raw_len <= 65535) blk: {
            const rem_after_hdr = (self.writer.bits_in_buf + 3) % 8;
            const pad_bits: u64 = if (rem_after_hdr == 0) 0 else (8 - rem_after_hdr);
            break :blk 3 + pad_bits + 32 + @as(u64, raw_len) * 8;
        } else std.math.maxInt(u64);

        if (stored_bits <= fixed_bits and stored_bits <= dynamic_bits) {
            // Emit Stored Block (BTYPE=00)
            try self.ensureOutSpace(8);
            self.writer.writeBits(bfinal_bit | (0b00 << 1), 3);
            self.writer.flushBytes();

            try self.ensureOutSpace(4);
            const len16: u16 = @intCast(raw_len);
            const nlen16: u16 = ~len16;
            self.writer.out_buf[self.writer.pos] = @truncate(len16);
            self.writer.out_buf[self.writer.pos + 1] = @truncate(len16 >> 8);
            self.writer.out_buf[self.writer.pos + 2] = @truncate(nlen16);
            self.writer.out_buf[self.writer.pos + 3] = @truncate(nlen16 >> 8);
            self.writer.pos += 4;

            var copied: usize = 0;
            while (copied < raw_len) {
                if (self.writer.pos == self.chunk_buffer.len) {
                    try self.write_fn(self.ctx, self.chunk_buffer[0..self.writer.pos]);
                    self.writer.pos = 0;
                }
                const avail = self.chunk_buffer.len - self.writer.pos;
                const n = @min(avail, raw_len - copied);
                @memcpy(self.writer.out_buf[self.writer.pos .. self.writer.pos + n], raw_slice[copied .. copied + n]);
                self.writer.pos += n;
                copied += n;
            }
        } else if (fixed_bits <= dynamic_bits) {
            // Emit Fixed Huffman Block (BTYPE=01)
            try self.ensureOutSpace(16);
            self.writer.writeBits(bfinal_bit | (0b01 << 1), 3);
            try self.emitTokens(
                FixedTables.instance.lit_code[0..286],
                FixedTables.instance.lit_len[0..286],
                FixedTables.instance.dist_code[0..30],
                FixedTables.instance.dist_len[0..30],
            );
        } else {
            // Emit Dynamic Huffman Block (BTYPE=10)
            var dyn_lit_code: [286]u16 = undefined;
            var dyn_dist_code: [30]u16 = undefined;
            var cl_code: [19]u16 = undefined;
            buildCanonicalCodes(&dyn_lit_len, &dyn_lit_code);
            buildCanonicalCodes(&dyn_dist_len, &dyn_dist_code);
            buildCanonicalCodes(&cl_len, &cl_code);

            try self.ensureOutSpace(16);
            self.writer.writeBits(bfinal_bit | (0b10 << 1), 3);
            self.writer.writeBits(@intCast(hlit - 257), 5);
            self.writer.writeBits(@intCast(hdist - 1), 5);
            self.writer.writeBits(@intCast(hclen - 4), 4);

            for (0..hclen) |i| {
                try self.ensureOutSpace(8);
                self.writer.writeBits(cl_len[CODE_LENGTH_ORDER[i]], 3);
            }

            for (cl_tokens[0..cl_token_count]) |ct| {
                try self.ensureOutSpace(8);
                self.writer.writeBits(cl_code[ct.sym], cl_len[ct.sym]);
                if (ct.extra_bits > 0) {
                    self.writer.writeBits(ct.extra, ct.extra_bits);
                }
            }

            try self.emitTokens(&dyn_lit_code, &dyn_lit_len, &dyn_dist_code, &dyn_dist_len);
        }

        // Reset block accumulators
        self.num_tokens = 0;
        self.lit_freq = [_]u32{0} ** 286;
        self.dist_freq = [_]u32{0} ** 30;
        self.block_start = self.pos;
    }

    fn emitTokens(
        self: *StreamingDeflate,
        lit_code: []const u16,
        lit_len: []const u8,
        dist_code: []const u16,
        dist_len: []const u8,
    ) !void {
        for (self.tokens[0..self.num_tokens]) |tok| {
            try self.ensureOutSpace(16);
            if (tok.dist == 0) {
                self.writer.writeBits(lit_code[tok.lc], lit_len[tok.lc]);
            } else {
                const linfo = getLengthInfo(tok.lc);
                self.writer.writeBits(lit_code[linfo.code], lit_len[linfo.code]);
                if (linfo.bits > 0) {
                    self.writer.writeBits(linfo.extra, linfo.bits);
                }
                const dinfo = getDistInfo(tok.dist);
                self.writer.writeBits(dist_code[dinfo.code], dist_len[dinfo.code]);
                if (dinfo.bits > 0) {
                    self.writer.writeBits(dinfo.extra, dinfo.bits);
                }
            }
        }
        try self.ensureOutSpace(16);
        self.writer.writeBits(lit_code[256], lit_len[256]);
    }

    fn flushFullBlocks(self: *StreamingDeflate) !void {
        while (self.fill - self.block_start >= BLOCK_RAW_CAP + LOOKAHEAD_CAP) {
            self.processLz77(false);
            try self.emitBlock(false);
            if (self.fill > BUF_SIZE - (BLOCK_RAW_CAP / 2)) {
                self.slideWindow();
            }
        }
    }

    /// Feeds input data into streaming deflate compressor.
    pub fn update(self: *StreamingDeflate, data: []const u8) !void {
        if (!self.started) try self.writeHeader();
        if (self.zlib_wrapper) {
            self.adler.update(data);
        }

        var in_offset: usize = 0;
        while (in_offset < data.len) {
            if (self.fill == BUF_SIZE) {
                self.slideWindow();
                if (self.fill == BUF_SIZE) {
                    self.processLz77(false);
                    try self.emitBlock(false);
                    self.slideWindow();
                }
            }

            const space = BUF_SIZE - self.fill;
            const n = @min(space, data.len - in_offset);
            @memcpy(self.buf[self.fill .. self.fill + n], data[in_offset .. in_offset + n]);
            self.fill += n;
            in_offset += n;

            try self.flushFullBlocks();
        }
    }

    /// Flushes all buffered data as non-final blocks followed by an empty Z_SYNC_FLUSH Stored block
    /// (`BFINAL=0, BTYPE=00, 0x00, 0x00, 0xFF, 0xFF`), aligning output to an exact byte boundary
    /// so independently compressed parallel chunks can be concatenated directly.
    pub fn flushSync(self: *StreamingDeflate) !void {
        if (!self.started) try self.writeHeader();

        while (self.block_start < self.fill) {
            const rem = self.fill - self.block_start;
            if (rem > BLOCK_RAW_CAP) {
                self.processLz77(false);
            } else {
                self.processLz77(true);
            }
            try self.emitBlock(false);
            self.slideWindow();
        }

        // Append empty Stored block (BFINAL=0, BTYPE=00) to byte-align bitstream
        try self.ensureOutSpace(8);
        self.writer.writeBits(0b000, 3);
        self.writer.flushBytes();
        try self.ensureOutSpace(4);
        self.writer.out_buf[self.writer.pos] = 0x00;
        self.writer.out_buf[self.writer.pos + 1] = 0x00;
        self.writer.out_buf[self.writer.pos + 2] = 0xFF;
        self.writer.out_buf[self.writer.pos + 3] = 0xFF;
        self.writer.pos += 4;

        if (self.writer.pos > 0) {
            try self.write_fn(self.ctx, self.chunk_buffer[0..self.writer.pos]);
            self.writer.pos = 0;
        }
    }

    /// Finishes Deflate stream: flushes final block (`BFINAL=1`), aligns bits, and writes Adler32 if ZLIB.
    pub fn finish(self: *StreamingDeflate) !void {
        if (!self.started) try self.writeHeader();

        while (self.fill - self.block_start > BLOCK_RAW_CAP) {
            self.processLz77(false);
            try self.emitBlock(false);
            self.slideWindow();
        }

        self.processLz77(true);
        try self.emitBlock(true);

        try self.ensureOutSpace(8);
        self.writer.flushBytes();

        if (self.zlib_wrapper) {
            const adler_val = self.adler.final();
            const b_adler: [4]u8 = .{
                @truncate(adler_val >> 24),
                @truncate(adler_val >> 16),
                @truncate(adler_val >> 8),
                @truncate(adler_val),
            };
            try self.ensureOutSpace(4);
            @memcpy(self.writer.out_buf[self.writer.pos .. self.writer.pos + 4], &b_adler);
            self.writer.pos += 4;
        }

        if (self.writer.pos > 0) {
            try self.write_fn(self.ctx, self.chunk_buffer[0..self.writer.pos]);
            self.writer.pos = 0;
        }
    }
};

pub fn compress(allocator: std.mem.Allocator, data: []const u8) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .{};
    errdefer out.deinit(allocator);

    const Callback = struct {
        storage: *std.ArrayListUnmanaged(u8),
        alloc: std.mem.Allocator,

        pub fn write(ctx: *anyopaque, chunk: []const u8) anyerror!void {
            const self: *@This() = @alignCast(@ptrCast(ctx));
            try self.storage.appendSlice(self.alloc, chunk);
        }
    };

    var cb = Callback{ .storage = &out, .alloc = allocator };
    var chunk_buf: [16384]u8 = undefined;
    var compressor = try StreamingDeflate.init(allocator, &chunk_buf, Callback.write, &cb);
    defer compressor.deinit(allocator);

    try compressor.update(data);
    try compressor.finish();

    return try out.toOwnedSlice(allocator);
}

test "deflate roundtrip with inflate" {
    const inflate = @import("inflate.zig");

    const sample = "Kernel level PDF to PNG engine streaming at 100000 DPI! Pure Zig from scratch! Repeated white space: " ++ ("\xFF" ** 500);

    const compressed = try compress(std.testing.allocator, sample);
    defer std.testing.allocator.free(compressed);

    const decompressed = try inflate.decompress(std.testing.allocator, compressed, true);
    defer std.testing.allocator.free(decompressed);

    try std.testing.expectEqualStrings(sample, decompressed);
}

test "deflate empty, tiny, random stored, multi-block, and 32768 max distance roundtrip" {
    const inflate = @import("inflate.zig");
    const alloc = std.testing.allocator;

    // 1. Empty input
    {
        const comp = try compress(alloc, "");
        defer alloc.free(comp);
        const dec = try inflate.decompress(alloc, comp, true);
        defer alloc.free(dec);
        try std.testing.expectEqual(@as(usize, 0), dec.len);
    }

    // 2. Single byte & short inputs
    for ([_][]const u8{ "A", "AB", "ABC", "AAAA", "Hello, Dynamic & Fixed Huffman!" }) |s| {
        const comp = try compress(alloc, s);
        defer alloc.free(comp);
        const dec = try inflate.decompress(alloc, comp, true);
        defer alloc.free(dec);
        try std.testing.expectEqualStrings(s, dec);
    }

    // 3. High-entropy incompressible data (Stored block BTYPE=00 selection)
    {
        const rng_buf = try alloc.alloc(u8, 60000);
        defer alloc.free(rng_buf);
        var state: u64 = 0x853C49E6748FEA9B;
        for (rng_buf) |*b| {
            state ^= state >> 12;
            state ^= state << 25;
            state ^= state >> 27;
            b.* = @truncate((state *% 0x2545F4914F6CDD1D) >> 56);
        }
        const comp = try compress(alloc, rng_buf);
        defer alloc.free(comp);
        // Stored blocks must not expand by more than ZLIB wrapper (6 bytes) + 2 block headers (10 bytes)
        try std.testing.expect(comp.len <= rng_buf.len + 32);
        const dec = try inflate.decompress(alloc, comp, true);
        defer alloc.free(dec);
        try std.testing.expectEqualSlices(u8, rng_buf, dec);
    }

    // 4. Exact distance 32,768 match + multi-block (> 180 KB) + tiny 128-byte chunk_buffer callback
    {
        const total_len = 185_000;
        const big = try alloc.alloc(u8, total_len);
        defer alloc.free(big);

        for (big, 0..) |*b, idx| {
            b.* = @truncate((idx *% 73 +% (idx >> 5)) & 0xFF);
        }
        // Plant an exact 64-byte match separated by distance 32,768!
        const pat = "EXACT_DISTANCE_32768_KERNEL_GRADE_VERIFICATION_MATCH_PATTERN_64B";
        @memcpy(big[1000 .. 1000 + pat.len], pat);
        @memcpy(big[1000 + 32768 .. 1000 + 32768 + pat.len], pat);

        var out: std.ArrayListUnmanaged(u8) = .{};
        defer out.deinit(alloc);

        const TinyCb = struct {
            list: *std.ArrayListUnmanaged(u8),
            a: std.mem.Allocator,
            fn write(ctx: *anyopaque, chunk: []const u8) anyerror!void {
                const self: *@This() = @alignCast(@ptrCast(ctx));
                try self.list.appendSlice(self.a, chunk);
            }
        };
        var cb = TinyCb{ .list = &out, .a = alloc };
        var tiny_chunk: [128]u8 = undefined;
        var stream = try StreamingDeflate.init(alloc, &tiny_chunk, TinyCb.write, &cb);
        defer stream.deinit(alloc);

        // Feed in irregular slice sizes
        var off: usize = 0;
        var step: usize = 1;
        while (off < big.len) {
            const n = @min(step, big.len - off);
            try stream.update(big[off .. off + n]);
            off += n;
            step = (step * 13 + 7) % 8192 + 1;
        }
        try stream.finish();

        const dec = try inflate.decompress(alloc, out.items, true);
        defer alloc.free(dec);
        try std.testing.expectEqualSlices(u8, big, dec);
    }
}

test "fibonacci length-limited huffman Kraft completeness (max_bits 15 and 7)" {
    const inflate = @import("inflate.zig");

    // 1. 35 Fibonacci frequencies -> unconstrained depth would be 34 (> 15)
    var fib286 = [_]u32{0} ** 286;
    fib286[0] = 1;
    fib286[1] = 1;
    for (2..35) |i| {
        fib286[i] = fib286[i - 1] + fib286[i - 2];
    }
    var lens286: [286]u8 = undefined;
    buildLimitedCodeLengths(&fib286, &lens286, 15);

    var kraft15: u32 = 0;
    for (lens286) |l| {
        try std.testing.expect(l <= 15);
        if (l > 0) kraft15 += @as(u32, 1) << @intCast(15 - l);
    }
    try std.testing.expectEqual(@as(u32, 1 << 15), kraft15);

    var tree15 = inflate.HuffmanTree.init();
    try tree15.build(&lens286);

    // 2. 19 Fibonacci frequencies -> unconstrained depth 18 (> 7)
    var fib19: [19]u32 = undefined;
    fib19[0] = 1;
    fib19[1] = 1;
    for (2..19) |i| {
        fib19[i] = fib19[i - 1] + fib19[i - 2];
    }
    var lens19: [19]u8 = undefined;
    buildLimitedCodeLengths(&fib19, &lens19, 7);

    var kraft7: u32 = 0;
    for (lens19) |l| {
        try std.testing.expect(l <= 7);
        if (l > 0) kraft7 += @as(u32, 1) << @intCast(7 - l);
    }
    try std.testing.expectEqual(@as(u32, 1 << 7), kraft7);

    var tree7 = inflate.HuffmanTree.init();
    try tree7.build(&lens19);
}

test "parallel raw flushSync concatenation + Adler32.combine forms valid ZLIB stream" {
    const inflate = @import("inflate.zig");
    const alloc = std.testing.allocator;

    const full_data = try alloc.alloc(u8, 90_000);
    defer alloc.free(full_data);
    for (full_data, 0..) |*b, i| {
        b.* = @truncate((i / 3) ^ (i % 17));
    }

    var zlib_stream: std.ArrayListUnmanaged(u8) = .{};
    defer zlib_stream.deinit(alloc);

    // ZLIB header
    try zlib_stream.appendSlice(alloc, &[_]u8{ 0x78, 0x9C });

    const Cb = struct {
        out: *std.ArrayListUnmanaged(u8),
        a: std.mem.Allocator,
        fn write(ctx: *anyopaque, chunk: []const u8) anyerror!void {
            const self: *@This() = @alignCast(@ptrCast(ctx));
            try self.out.appendSlice(self.a, chunk);
        }
    };

    var combined_adler: u32 = Adler32.init().final();
    var chunk_buf: [8192]u8 = undefined;
    var cb = Cb{ .out = &zlib_stream, .a = alloc };
    var enc = try StreamingDeflate.initOptions(alloc, &chunk_buf, Cb.write, &cb, false);
    defer enc.deinit(alloc);

    const part_size = 30_000;
    for (0..3) |p| {
        const slice = full_data[p * part_size .. (p + 1) * part_size];
        enc.reset(&chunk_buf, Cb.write, &cb, false);
        try enc.update(slice);
        try enc.flushSync();
        combined_adler = Adler32.combine(combined_adler, Adler32.hash(slice), slice.len);
    }

    // Final empty Fixed Huffman block: BFINAL=1 (1), BTYPE=01 (01), EOB=256 (0000000) -> 0x03, 0x00
    try zlib_stream.appendSlice(alloc, &[_]u8{ 0x03, 0x00 });
    var adler_be: [4]u8 = undefined;
    std.mem.writeInt(u32, &adler_be, combined_adler, .big);
    try zlib_stream.appendSlice(alloc, &adler_be);

    const dec = try inflate.decompress(alloc, zlib_stream.items, true);
    defer alloc.free(dec);
    try std.testing.expectEqualSlices(u8, full_data, dec);
}

test "buildLimitedCodeLengths fuzz stress test across diverse distributions" {
    var prng = std.Random.DefaultPrng.init(0x12345678);
    const rand = prng.random();

    // Test max_bits = 7 (up to 19 symbols)
    for (0..1000) |_| {
        var freqs: [19]u32 = undefined;
        const count = rand.intRangeAtMost(usize, 2, 19);
        @memset(&freqs, 0);
        for (0..count) |i| {
            freqs[i] = if (rand.boolean()) rand.intRangeAtMost(u32, 1, 100) else (@as(u32, 1) << rand.intRangeAtMost(u5, 0, 16));
        }

        var lens: [19]u8 = undefined;
        buildLimitedCodeLengths(&freqs, &lens, 7);

        var kraft: u32 = 0;
        for (lens) |l| {
            try std.testing.expect(l <= 7);
            if (l > 0) kraft += @as(u32, 1) << @intCast(7 - l);
        }
        try std.testing.expectEqual(@as(u32, 1 << 7), kraft);
    }

    // Test max_bits = 15 (up to 286 symbols)
    for (0..500) |_| {
        var freqs: [286]u32 = undefined;
        const count = rand.intRangeAtMost(usize, 2, 286);
        @memset(&freqs, 0);
        for (0..count) |i| {
            freqs[i] = if (rand.boolean()) rand.intRangeAtMost(u32, 1, 1000) else (@as(u32, 1) << rand.intRangeAtMost(u5, 0, 20));
        }

        var lens: [286]u8 = undefined;
        buildLimitedCodeLengths(&freqs, &lens, 15);

        var kraft: u32 = 0;
        for (lens) |l| {
            try std.testing.expect(l <= 15);
            if (l > 0) kraft += @as(u32, 1) << @intCast(15 - l);
        }
        try std.testing.expectEqual(@as(u32, 1 << 15), kraft);
    }
}

test "small buffer stored block and flushSync boundary stress" {
    const inflate = @import("inflate.zig");
    const alloc = std.testing.allocator;

    const IncompCb = struct {
        list: std.ArrayListUnmanaged(u8) = .{},
        a: std.mem.Allocator,
        fn write(ctx: *anyopaque, chunk: []const u8) anyerror!void {
            const self: *@This() = @alignCast(@ptrCast(ctx));
            try self.list.appendSlice(self.a, chunk);
        }
    };

    var cb = IncompCb{ .a = alloc };
    defer cb.list.deinit(alloc);

    // Incompressible random data forcing stored blocks
    const data = try alloc.alloc(u8, 10000);
    defer alloc.free(data);
    var prng = std.Random.DefaultPrng.init(0xCAFEBABE);
    prng.fill(data);

    // Test varying small chunk buffer sizes from 32 to 128 bytes
    for ([_]usize{ 32, 33, 35, 40, 48, 64, 128 }) |buf_size| {
        cb.list.clearRetainingCapacity();
        const chunk_buf = try alloc.alloc(u8, buf_size);
        defer alloc.free(chunk_buf);

        var stream = try StreamingDeflate.init(alloc, chunk_buf, IncompCb.write, &cb);
        defer stream.deinit(alloc);

        // Multiple updates with flushSync in between
        try stream.update(data[0..3000]);
        try stream.flushSync();
        try stream.update(data[3000..7000]);
        try stream.flushSync();
        try stream.update(data[7000..]);
        try stream.finish();

        const dec = try inflate.decompress(alloc, cb.list.items, true);
        defer alloc.free(dec);
        try std.testing.expectEqualSlices(u8, data, dec);
    }
}

