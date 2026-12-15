const std = @import("std");
const Adler32 = @import("adler32.zig").Adler32;

pub const InflateError = error{
    InvalidHeader,
    UnsupportedPresetDictionary,
    InvalidBlockType,
    InvalidStoredBlockLength,
    InvalidDynamicBlock,
    InvalidHuffmanTree,
    InvalidCode,
    InvalidDistance,
    Adler32Mismatch,
    UnexpectedEof,
};

/// Bit reader for Deflate bitstreams (LSB first).
pub const BitReader = struct {
    bytes: []const u8,
    pos: usize = 0,
    bit_buf: u64 = 0,
    bits_in_buf: u8 = 0,

    pub fn init(bytes: []const u8) BitReader {
        return .{ .bytes = bytes };
    }

    pub fn fill(self: *BitReader, needed: u8) void {
        while (self.bits_in_buf < needed and self.pos < self.bytes.len) {
            self.bit_buf |= @as(u64, self.bytes[self.pos]) << @intCast(self.bits_in_buf);
            self.pos += 1;
            self.bits_in_buf += 8;
        }
    }

    pub fn readBits(self: *BitReader, comptime T: type, count: u8) InflateError!T {
        if (count == 0) return 0;
        self.fill(count);
        if (self.bits_in_buf < count) return error.UnexpectedEof;
        const mask: u64 = (@as(u64, 1) << @intCast(count)) - 1;
        const val: T = @intCast(self.bit_buf & mask);
        self.bit_buf >>= @intCast(count);
        self.bits_in_buf -= count;
        return val;
    }

    pub fn peekBits(self: *BitReader, count: u8) u64 {
        self.fill(count);
        const mask: u64 = if (count >= 64) std.math.maxInt(u64) else (@as(u64, 1) << @intCast(count)) - 1;
        return self.bit_buf & mask;
    }

    pub fn dropBits(self: *BitReader, count: u8) void {
        const to_drop = @min(count, self.bits_in_buf);
        self.bit_buf >>= @intCast(to_drop);
        self.bits_in_buf -= to_drop;
    }

    pub fn alignToByte(self: *BitReader) void {
        const rem = self.bits_in_buf % 8;
        if (rem != 0) {
            self.bit_buf >>= @intCast(rem);
            self.bits_in_buf -= rem;
        }
    }

    pub fn readBytes(self: *BitReader, dest: []u8) InflateError!void {
        self.alignToByte();
        var written: usize = 0;
        while (self.bits_in_buf >= 8 and written < dest.len) {
            dest[written] = @truncate(self.bit_buf);
            self.bit_buf >>= 8;
            self.bits_in_buf -= 8;
            written += 1;
        }
        const needed = dest.len - written;
        if (self.pos + needed > self.bytes.len) return error.UnexpectedEof;
        @memcpy(dest[written..], self.bytes[self.pos .. self.pos + needed]);
        self.pos += needed;
    }
};

/// Canonical Huffman Tree decoder with fast direct lookup table
pub const HuffmanTree = struct {
    const FAST_BITS: u8 = 9;
    const FAST_SIZE: usize = 1 << FAST_BITS;
    // Fast table: (symbol << 4) | len
    fast_table: [FAST_SIZE]u16 = @splat(0),
    // Secondary fallback table for codes longer than FAST_BITS
    max_len: u8 = 0,
    symbols: [320]u16 = undefined,
    count: [16]u16 = undefined,

    pub fn init() HuffmanTree {
        return .{};
    }

    pub fn build(self: *HuffmanTree, lengths: []const u8) InflateError!void {
        var count = @as([16]u16, @splat(0));
        for (lengths) |len| {
            if (len > 15) return error.InvalidHuffmanTree;
            count[len] += 1;
        }
        count[0] = 0;

        // Validate Kraft inequality: reject oversubscribed Huffman trees
        var left: i32 = 1;
        for (1..16) |bits| {
            left <<= 1;
            left -= @as(i32, count[bits]);
            if (left < 0) return error.InvalidHuffmanTree;
        }

        self.count = count;

        var next_code = @as([16]u16, @splat(0));
        var code: u32 = 0;
        for (1..16) |bits| {
            code = (code + count[bits - 1]) << 1;
            if (code > 0xFFFF) return error.InvalidHuffmanTree;
            next_code[bits] = @intCast(code);
        }

        var offsets = @as([16]u16, @splat(0));
        var total: u16 = 0;
        for (1..16) |bits| {
            offsets[bits] = total;
            total = std.math.add(u16, total, count[bits]) catch return error.InvalidHuffmanTree;
            if (total > self.symbols.len) return error.InvalidHuffmanTree;
        }

        @memset(&self.fast_table, 0);
        var max_l: u8 = 0;

        for (lengths, 0..) |len, sym_idx| {
            if (len == 0) continue;
            if (len > max_l) max_l = len;
            const sym: u16 = @intCast(sym_idx);
            const c = next_code[len];
            next_code[len] += 1;

            const offset = offsets[len];
            offsets[len] += 1;
            if (offset < self.symbols.len) {
                self.symbols[offset] = sym;
            }

            // Populate fast table (bits are transmitted LSB first, so reverse code)
            if (len <= FAST_BITS) {
                var rev_code: u16 = 0;
                for (0..len) |b| {
                    if ((c & (@as(u16, 1) << @intCast(len - 1 - b))) != 0) {
                        rev_code |= (@as(u16, 1) << @intCast(b));
                    }
                }
                const entry: u16 = (sym << 4) | @as(u16, len);
                const step = @as(usize, 1) << @intCast(len);
                var idx: usize = rev_code;
                while (idx < FAST_SIZE) : (idx += step) {
                    self.fast_table[idx] = entry;
                }
            }
        }
        self.max_len = max_l;
    }

    pub fn decode(self: *const HuffmanTree, reader: *BitReader) InflateError!u16 {
        reader.fill(FAST_BITS);
        const peek: usize = @intCast(reader.peekBits(FAST_BITS));
        const entry = self.fast_table[peek];
        const len: u8 = @truncate(entry & 0x0F);
        if (len > 0 and len <= reader.bits_in_buf) {
            reader.dropBits(len);
            return entry >> 4;
        }

        if (self.max_len == 0) return error.InvalidCode;

        // Fallback for codes longer than FAST_BITS (use u32 to prevent 15-bit overflow)
        var code: u32 = 0;
        var first: u32 = 0;
        var index: u32 = 0;
        for (1..@as(usize, self.max_len) + 1) |bits| {
            const b: u32 = try reader.readBits(u16, 1);
            code = (code << 1) | b;
            const cnt: u32 = self.count[bits];
            if (code < first + cnt) {
                const sym_idx = index + (code - first);
                if (sym_idx >= self.symbols.len) return error.InvalidCode;
                return self.symbols[sym_idx];
            }
            index += cnt;
            first = (first + cnt) << 1;
        }
        return error.InvalidCode;
    }
};

// Fixed Huffman trees singleton
const FixedTrees = struct {
    lit: HuffmanTree,
    dist: HuffmanTree,

    const instance: FixedTrees = blk: {
        @setEvalBranchQuota(50000);
        var lit_lens: [288]u8 = undefined;
        for (0..144) |i| lit_lens[i] = 8;
        for (144..256) |i| lit_lens[i] = 9;
        for (256..280) |i| lit_lens[i] = 7;
        for (280..288) |i| lit_lens[i] = 8;

        var dist_lens: [32]u8 = undefined;
        for (0..32) |i| dist_lens[i] = 5;

        var lt = HuffmanTree.init();
        lt.build(&lit_lens) catch unreachable;

        var dt = HuffmanTree.init();
        dt.build(&dist_lens) catch unreachable;

        break :blk .{ .lit = lt, .dist = dt };
    };
};

const LENGTH_BASE = [29]u16{
    3,  4,  5,  6,  7,  8,  9,  10,  11,  13,  15,  17,  19,  23, 27, 31,
    35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258,
};
const LENGTH_EXTRA = [29]u8{
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
    3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0,
};

const DIST_BASE = [30]u16{
    1,   2,   3,   4,   5,    7,    9,    13,   17,   25,   33,   49,    65,    97,    129, 193,
    257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577,
};
const DIST_EXTRA = [30]u8{
    0, 0, 0, 0, 1, 1, 2,  2,  3,  3,  4,  4,  5,  5,  6, 6,
    7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13,
};

const CODE_LENGTH_ORDER = [19]u8{
    16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15,
};

/// Inflate raw Deflate or ZLIB compressed stream into an output ArrayList or preallocated buffer.
pub fn decompress(allocator: std.mem.Allocator, input: []const u8, is_zlib: bool) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    var reader = BitReader.init(input);

    if (is_zlib) {
        if (input.len < 6) return error.InvalidHeader;
        const cmf = try reader.readBits(u8, 8);
        const flg = try reader.readBits(u8, 8);
        if ((@as(u16, cmf) * 256 + flg) % 31 != 0) return error.InvalidHeader;
        if ((cmf & 0x0F) != 8) return error.InvalidHeader; // only deflate supported
        if ((flg & 0x20) != 0) {
            // FDICT preset dictionary is unsupported without an external dictionary
            return error.UnsupportedPresetDictionary;
        }
    }

    var is_final: bool = false;
    while (!is_final) {
        is_final = (try reader.readBits(u8, 1)) == 1;
        const block_type = try reader.readBits(u8, 2);

        switch (block_type) {
            0 => {
                // Stored block
                reader.alignToByte();
                const len = try reader.readBits(u16, 16);
                const nlen = try reader.readBits(u16, 16);
                if (len != (~nlen & 0xFFFF)) return error.InvalidStoredBlockLength;

                const start = out.items.len;
                try out.resize(allocator, start + len);
                try reader.readBytes(out.items[start .. start + len]);
            },
            1 => {
                // Fixed Huffman
                try decodeBlock(&reader, &FixedTrees.instance.lit, &FixedTrees.instance.dist, &out, allocator);
            },
            2 => {
                // Dynamic Huffman
                const hlit = @as(u16, try reader.readBits(u8, 5)) + 257;
                const hdist = @as(u16, try reader.readBits(u8, 5)) + 1;
                const hclen = @as(u16, try reader.readBits(u8, 4)) + 4;

                var cl_lens = @as([19]u8, @splat(0));
                for (0..hclen) |i| {
                    cl_lens[CODE_LENGTH_ORDER[i]] = try reader.readBits(u8, 3);
                }

                var cl_tree = HuffmanTree.init();
                try cl_tree.build(&cl_lens);

                var code_lens: [320]u8 = undefined;
                var total_codes: usize = 0;
                const target = @as(usize, hlit) + hdist;

                while (total_codes < target) {
                    const sym = try cl_tree.decode(&reader);
                    if (sym < 16) {
                        code_lens[total_codes] = @truncate(sym);
                        total_codes += 1;
                    } else if (sym == 16) {
                        if (total_codes == 0) return error.InvalidDynamicBlock;
                        const prev = code_lens[total_codes - 1];
                        const repeat = (try reader.readBits(u8, 2)) + 3;
                        if (total_codes + repeat > target) return error.InvalidDynamicBlock;
                        for (0..repeat) |_| {
                            code_lens[total_codes] = prev;
                            total_codes += 1;
                        }
                    } else if (sym == 17) {
                        const repeat = (try reader.readBits(u8, 3)) + 3;
                        if (total_codes + repeat > target) return error.InvalidDynamicBlock;
                        for (0..repeat) |_| {
                            code_lens[total_codes] = 0;
                            total_codes += 1;
                        }
                    } else if (sym == 18) {
                        const repeat = (try reader.readBits(u8, 7)) + 11;
                        if (total_codes + repeat > target) return error.InvalidDynamicBlock;
                        for (0..repeat) |_| {
                            code_lens[total_codes] = 0;
                            total_codes += 1;
                        }
                    } else {
                        return error.InvalidDynamicBlock;
                    }
                }

                var lit_tree = HuffmanTree.init();
                try lit_tree.build(code_lens[0..hlit]);

                var dist_tree = HuffmanTree.init();
                try dist_tree.build(code_lens[hlit..target]);

                try decodeBlock(&reader, &lit_tree, &dist_tree, &out, allocator);
            },
            else => return error.InvalidBlockType,
        }
    }

    if (is_zlib) {
        reader.alignToByte();
        // Read 4-byte Adler32 (big-endian)
        const expected_adler = try reader.readBits(u32, 32);
        const swapped_adler = @byteSwap(expected_adler);
        const actual_adler = Adler32.hash(out.items);
        if (swapped_adler != actual_adler) {
            return error.Adler32Mismatch;
        }
    }

    return out.toOwnedSlice(allocator);
}

fn decodeBlock(
    reader: *BitReader,
    lit_tree: *const HuffmanTree,
    dist_tree: *const HuffmanTree,
    out: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
) !void {
    while (true) {
        const sym = try lit_tree.decode(reader);
        if (sym < 256) {
            try out.append(allocator, @truncate(sym));
        } else if (sym == 256) {
            break; // End of block
        } else if (sym < 286) {
            const length_idx = sym - 257;
            const extra_bits = LENGTH_EXTRA[length_idx];
            const length = LENGTH_BASE[length_idx] + if (extra_bits > 0) try reader.readBits(u16, extra_bits) else 0;

            const dist_sym = try dist_tree.decode(reader);
            if (dist_sym >= 30) return error.InvalidDistance;
            const dist_extra_bits = DIST_EXTRA[dist_sym];
            const distance = DIST_BASE[dist_sym] + if (dist_extra_bits > 0) try reader.readBits(u16, dist_extra_bits) else 0;

            if (distance == 0 or distance > out.items.len) return error.InvalidDistance;

            const start_idx = out.items.len - distance;
            try out.ensureUnusedCapacity(allocator, length);

            // Copy with potential overlap (e.g. run of repeating patterns)
            for (0..length) |i| {
                const b = out.items[start_idx + i];
                out.appendAssumeCapacity(b);
            }
        } else {
            return error.InvalidCode;
        }
    }
}

test "inflate stored block" {
    // Deflate stored block of "Hello"
    // BFINAL=1, BTYPE=00 (0b00000001 = 0x01)
    // len = 5 (0x0005), nlen = ~5 (0xFFFA)
    // "Hello"
    const stored = [_]u8{
        0x01, 0x05, 0x00, 0xFA, 0xFF, 'H', 'e', 'l', 'l', 'o',
    };
    const res = try decompress(std.testing.allocator, &stored, false);
    defer std.testing.allocator.free(res);
    try std.testing.expectEqualStrings("Hello", res);
}

test "inflate rejects oversubscribed huffman tree, FDICT, and handles 15-bit codes without overflow" {
    // 1. Oversubscribed tree: three 1-bit codes exceed Kraft sum 1.0
    var bad_tree = HuffmanTree.init();
    const oversub = [_]u8{ 1, 1, 1 };
    try std.testing.expectError(error.InvalidHuffmanTree, bad_tree.build(&oversub));

    // 2. ZLIB stream with FDICT flag (0x78, 0xBB -> (0x78*256 + 0xBB) % 31 == 0, FDICT bit set)
    const fdict_stream = [_]u8{ 0x78, 0xBB, 0x00, 0x00, 0x00, 0x01, 0x03, 0x00, 0x00, 0x00, 0x00, 0x01 };
    try std.testing.expectError(error.UnsupportedPresetDictionary, decompress(std.testing.allocator, &fdict_stream, true));

    // 3. 15-bit canonical Huffman code: lengths 1,2,3,...,14,15,15 (exact Kraft sum 1.0)
    var lens15 = @as([16]u8, @splat(0));
    for (0..14) |i| lens15[i] = @intCast(i + 1);
    lens15[14] = 15;
    lens15[15] = 15;
    var tree15 = HuffmanTree.init();
    try tree15.build(&lens15);
    // Symbol 15 has code 15 ones (0x7FFF)
    const all_ones = [_]u8{ 0xFF, 0x7F };
    var br = BitReader.init(&all_ones);
    try std.testing.expectEqual(@as(u16, 15), try tree15.decode(&br));
}
