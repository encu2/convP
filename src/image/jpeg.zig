const std = @import("std");
const geom = @import("../raster/geom.zig");

pub const DecodeOptions = struct {
    /// When true (PDF DCTDecode filter mode), 4-component streams return raw 4-channel CMYK
    /// (after YCCK->CMYK transform if applicable) without assuming Photoshop inversion or converting to RGB.
    raw_cmyk: bool = false,
    /// Optional PDF /DecodeParms /ColorTransform override (overridden by Adobe APP14 marker if present).
    color_transform: ?u8 = null,
};

pub const Image = struct {
    width: u32,
    height: u32,
    channels: u8, // 1 for Gray, 3 for RGB, 4 for raw CMYK (decodePdf)
    data: []u8,

    pub fn deinit(self: *Image, allocator: std.mem.Allocator) void {
        allocator.free(self.data);
    }
};

pub const ZIGZAG: [64]u8 = .{
    0,  1,  8,  16, 9,  2,  3,  10,
    17, 24, 32, 25, 18, 11, 4,  5,
    12, 19, 26, 33, 40, 48, 41, 34,
    27, 20, 13, 6,  7,  14, 21, 28,
    35, 42, 49, 56, 57, 50, 43, 36,
    29, 22, 15, 23, 30, 37, 44, 51,
    58, 59, 52, 45, 38, 31, 39, 46,
    53, 60, 61, 54, 47, 55, 62, 63,
};

pub const IDCT_M: [8][8]i32 = .{
    .{ 1448, 2009, 1892, 1703, 1448, 1138, 784, 400 },
    .{ 1448, 1703, 784, -400, -1448, -2009, -1892, -1138 },
    .{ 1448, 1138, -784, -2009, -1448, 400, 1892, 1703 },
    .{ 1448, 400, -1892, -1138, 1448, 1703, -784, -2009 },
    .{ 1448, -400, -1892, 1138, 1448, -1703, -784, 2009 },
    .{ 1448, -1138, -784, 2009, -1448, -400, 1892, -1703 },
    .{ 1448, -1703, 784, 400, -1448, 2009, -1892, 1138 },
    .{ 1448, -2009, 1892, -1703, 1448, -1138, 784, -400 },
};

pub fn idctBlock(coeffs: *const [64]i32, out: *[64]u8) void {
    var all_ac_zero = true;
    for (1..64) |k| {
        if (coeffs[k] != 0) {
            all_ac_zero = false;
            break;
        }
    }
    if (all_ac_zero) {
        const dc_c = std.math.clamp(coeffs[0], -32767, 32767);
        const dc = (dc_c + 4) >> 3;
        const clamped = @as(u8, @intCast(std.math.clamp(dc + 128, 0, 255)));
        @memset(out, clamped);
        return;
    }

    var ws: [64]i32 = undefined;
    const min_c: @Vector(8, i32) = @splat(-32767);
    const max_c: @Vector(8, i32) = @splat(32767);

    // Row pass (clamping input coeffs to [-32767, 32767] is lossless for 8-bit JPEG
    // and guarantees both row and column passes stay strictly within i32 bounds).
    inline for (0..8) |r| {
        const row_off = r * 8;
        const raw_vec: @Vector(8, i32) = coeffs[row_off .. row_off + 8].*;
        const c_vec = @max(min_c, @min(max_c, raw_vec));
        inline for (0..8) |n| {
            const m_vec: @Vector(8, i32) = IDCT_M[n];
            const prod = c_vec * m_vec;
            const sum = @reduce(.Add, prod);
            ws[row_off + n] = (sum + (1 << 11)) >> 12;
        }
    }

    // Column pass
    inline for (0..8) |c| {
        var col_vec: @Vector(8, i32) = undefined;
        inline for (0..8) |r| {
            col_vec[r] = ws[r * 8 + c];
        }
        inline for (0..8) |n| {
            const m_vec: @Vector(8, i32) = IDCT_M[n];
            const prod = col_vec * m_vec;
            const sum = @reduce(.Add, prod);
            const val = (sum + (1 << 11)) >> 12;
            out[n * 8 + c] = @intCast(std.math.clamp(val + 128, 0, 255));
        }
    }
}

pub const HuffmanTable = struct {
    lut: [256]u16 = @splat(0),
    max_code: [17]i32 = @splat(-1),
    val_offset: [17]i32 = @splat(0),
    huffval: [256]u8 = @splat(0),
    num_symbols: usize = 0,

    pub fn build(self: *HuffmanTable, bits: *const [17]u8, values: []const u8) !void {
        @memset(&self.lut, 0);
        @memset(&self.max_code, -1);
        @memset(&self.val_offset, 0);

        var total_bits: usize = 0;
        for (1..17) |l| total_bits += bits[l];
        if (total_bits > 256 or total_bits != values.len) return error.InvalidHuffmanTable;

        var k: usize = 0;
        for (values) |v| {
            self.huffval[k] = v;
            k += 1;
        }
        self.num_symbols = k;

        var code: i32 = 0;
        k = 0;
        for (1..17) |l| {
            self.val_offset[l] = @as(i32, @intCast(k)) - code;
            const count = bits[l];
            if (count == 0) {
                self.max_code[l] = -1;
            } else {
                const max_codes_at_l: i32 = @as(i32, 1) << @as(u5, @intCast(l));
                if (code + @as(i32, @intCast(count)) > max_codes_at_l) {
                    return error.InvalidHuffmanTable;
                }
                self.max_code[l] = code + @as(i32, @intCast(count)) - 1;
                for (0..count) |_| {
                    if (l <= 8) {
                        const shift = @as(u5, @intCast(8 - l));
                        const start = @as(usize, @intCast(code)) << shift;
                        const end = start + (@as(usize, 1) << shift);
                        if (end > 256) return error.InvalidHuffmanTable;
                        for (start..end) |idx| {
                            self.lut[idx] = (@as(u16, @intCast(l)) << 8) | self.huffval[k];
                        }
                    }
                    k += 1;
                    code += 1;
                }
            }
            code <<= 1;
        }
    }
};

pub const BitReader = struct {
    data: []const u8,
    pos: usize = 0,
    bit_buf: u64 = 0,
    bits_in_buf: u8 = 0,
    marker: ?u8 = null,

    pub fn init(data: []const u8) BitReader {
        return .{ .data = data };
    }

    pub fn handleRestart(self: *BitReader) !void {
        self.bit_buf = 0;
        self.bits_in_buf = 0;

        if (self.marker) |m| {
            if (m >= 0xD0 and m <= 0xD7) {
                self.marker = null;
                return;
            }
        }

        while (self.pos < self.data.len) {
            if (self.data[self.pos] == 0xFF) {
                while (self.pos < self.data.len and self.data[self.pos] == 0xFF) {
                    self.pos += 1;
                }
                if (self.pos < self.data.len) {
                    const m = self.data[self.pos];
                    self.pos += 1;
                    if (m >= 0xD0 and m <= 0xD7) {
                        self.marker = null;
                        return;
                    }
                }
            } else {
                self.pos += 1;
            }
        }
        return error.PrematureEndOfStream;
    }

    fn fill(self: *BitReader) void {
        while (self.bits_in_buf <= 56) {
            if (self.marker != null) return;
            if (self.pos >= self.data.len) return;

            const b = self.data[self.pos];
            self.pos += 1;

            if (b == 0xFF) {
                while (self.pos < self.data.len and self.data[self.pos] == 0xFF) {
                    self.pos += 1;
                }
                if (self.pos >= self.data.len) {
                    self.bit_buf |= (@as(u64, 0xFF) << @as(u6, @intCast(56 - self.bits_in_buf)));
                    self.bits_in_buf += 8;
                    return;
                }
                const b2 = self.data[self.pos];
                self.pos += 1;

                if (b2 == 0x00) {
                    self.bit_buf |= (@as(u64, 0xFF) << @as(u6, @intCast(56 - self.bits_in_buf)));
                    self.bits_in_buf += 8;
                } else {
                    self.marker = b2;
                    return;
                }
            } else {
                self.bit_buf |= (@as(u64, b) << @as(u6, @intCast(56 - self.bits_in_buf)));
                self.bits_in_buf += 8;
            }
        }
    }

    pub fn peekBits(self: *BitReader, n: u8) u16 {
        if (n == 0) return 0;
        if (self.bits_in_buf < n) {
            self.fill();
        }
        if (self.bits_in_buf == 0) return 0;
        const available = @min(self.bits_in_buf, n);
        if (available == 0) return 0;
        const shift = @as(u6, @intCast(64 - available));
        const val = @as(u16, @truncate(self.bit_buf >> shift));
        if (available < n) {
            return val << @as(u4, @intCast(n - available));
        }
        return val;
    }

    pub fn consumeBits(self: *BitReader, n: u8) void {
        const c = @min(self.bits_in_buf, n);
        self.bit_buf <<= @as(u6, @intCast(c));
        self.bits_in_buf -= c;
    }

    pub fn readBits(self: *BitReader, n: u8) !u16 {
        if (n == 0) return 0;
        if (self.bits_in_buf < n) {
            self.fill();
        }
        if (self.bits_in_buf < n) return error.PrematureEndOfStream;
        const shift = @as(u6, @intCast(64 - n));
        const val = @as(u16, @truncate(self.bit_buf >> shift));
        self.bit_buf <<= @as(u6, @intCast(n));
        self.bits_in_buf -= n;
        return val;
    }

    pub fn decodeSymbol(self: *BitReader, table: *const HuffmanTable) !u8 {
        const p8 = @as(u8, @truncate(self.peekBits(8)));
        const entry = table.lut[p8];
        const len = @as(u8, @truncate(entry >> 8));
        if (len != 0) {
            if (self.bits_in_buf < len) return error.PrematureEndOfStream;
            self.consumeBits(len);
            return @truncate(entry);
        }

        // Long code > 8 bits
        var l: u8 = 9;
        while (l <= 16) : (l += 1) {
            if (self.bits_in_buf < l) self.fill();
            if (self.bits_in_buf < l) return error.PrematureEndOfStream;
            const code: i32 = @intCast(self.peekBits(l));
            if (code <= table.max_code[l]) {
                self.consumeBits(l);
                const idx = table.val_offset[l] + code;
                if (idx < 0 or @as(usize, @intCast(idx)) >= table.num_symbols) return error.CorruptedData;
                return table.huffval[@intCast(idx)];
            }
        }
        return error.CorruptedData;
    }
};

inline fn extendSign(val: i32, s: u8) i32 {
    if (s == 0) return 0;
    const threshold: i32 = @as(i32, 1) << @as(u5, @intCast(s - 1));
    if (val < threshold) {
        return val + (-@as(i32, 1) << @as(u5, @intCast(s))) + 1;
    }
    return val;
}

pub const ComponentInfo = struct {
    id: u8,
    h_samp: u8,
    v_samp: u8,
    q_table_id: u8,
    dc_table_id: u8 = 0,
    ac_table_id: u8 = 0,
};

pub const JpegDecoder = struct {
    allocator: std.mem.Allocator,
    data: []const u8,
    pos: usize = 0,

    width: u32 = 0,
    height: u32 = 0,
    num_components: u8 = 0,
    components: [4]ComponentInfo = undefined,
    scan_order: [4]usize = .{ 0, 1, 2, 3 },
    max_h: u8 = 1,
    max_v: u8 = 1,

    q_tables: [4][64]i32 = @as([4][64]i32, @splat(@as([64]i32, @splat(0)))),
    has_q_table: [4]bool = @splat(false),

    dc_tables: [4]HuffmanTable = @splat(HuffmanTable{}),
    ac_tables: [4]HuffmanTable = @splat(HuffmanTable{}),
    has_dc_table: [4]bool = @splat(false),
    has_ac_table: [4]bool = @splat(false),

    restart_interval: u16 = 0,
    adobe_transform: ?u8 = null, // APP14 transform: 0=Unknown/RGB/CMYK, 1=YCbCr, 2=YCCK
    options: DecodeOptions = .{},

    pub fn init(allocator: std.mem.Allocator, data: []const u8) JpegDecoder {
        return initWithOptions(allocator, data, .{});
    }

    pub fn initWithOptions(allocator: std.mem.Allocator, data: []const u8, options: DecodeOptions) JpegDecoder {
        return .{
            .allocator = allocator,
            .data = data,
            .options = options,
        };
    }

    fn readU16(self: *JpegDecoder) !u16 {
        if (self.pos + 2 > self.data.len) return error.PrematureEndOfStream;
        const v = (@as(u16, self.data[self.pos]) << 8) | self.data[self.pos + 1];
        self.pos += 2;
        return v;
    }

    fn readU8(self: *JpegDecoder) !u8 {
        if (self.pos >= self.data.len) return error.PrematureEndOfStream;
        const v = self.data[self.pos];
        self.pos += 1;
        return v;
    }

    pub fn decode(self: *JpegDecoder) !Image {
        // Read SOI
        while (self.pos + 1 < self.data.len and self.data[self.pos] == 0xFF and self.data[self.pos + 1] == 0xFF) {
            self.pos += 1;
        }
        if (self.pos + 2 > self.data.len or self.data[self.pos] != 0xFF or self.data[self.pos + 1] != 0xD8) {
            return error.InvalidMarker;
        }
        self.pos += 2;

        var in_scan = false;
        while (!in_scan) {
            while (self.pos < self.data.len and self.data[self.pos] == 0xFF) {
                self.pos += 1;
            }
            if (self.pos >= self.data.len) return error.PrematureEndOfStream;
            const marker = self.data[self.pos];
            self.pos += 1;

            switch (marker) {
                0xD9 => return error.PrematureEndOfStream, // EOI before scan
                0x01, 0xD0...0xD7, 0xD8 => {}, // Standalone markers without length field
                0xC0 => try self.parseSOF0(),
                0xC1, 0xC2, 0xC3, 0xC5...0xC7, 0xC9...0xCB, 0xCD...0xCF => return error.UnsupportedSOF,
                0xDB => try self.parseDQT(),
                0xC4 => try self.parseDHT(),
                0xDD => try self.parseDRI(),
                0xDA => {
                    try self.parseSOS();
                    in_scan = true;
                },
                0xEE => try self.parseAPP14(),
                0xE0...0xED, 0xEF, 0xFE => {
                    // Skip APPn or COM
                    const len = try self.readU16();
                    if (len < 2) return error.CorruptedData;
                    if (self.pos + len - 2 > self.data.len) return error.PrematureEndOfStream;
                    self.pos += len - 2;
                },
                else => {
                    // Unknown marker with length
                    const len = try self.readU16();
                    if (len < 2) return error.CorruptedData;
                    if (self.pos + len - 2 > self.data.len) return error.PrematureEndOfStream;
                    self.pos += len - 2;
                },
            }
        }

        return self.decodeScanData();
    }

    fn parseSOF0(self: *JpegDecoder) !void {
        const len = try self.readU16();
        if (len < 8) return error.CorruptedData;
        const precision = try self.readU8();
        if (precision != 8) return error.UnsupportedBitsPerSample;
        self.height = try self.readU16();
        self.width = try self.readU16();
        if (self.width == 0 or self.height == 0) return error.InvalidDimensions;

        self.num_components = try self.readU8();
        if (self.num_components != 1 and self.num_components != 3 and self.num_components != 4) {
            return error.UnsupportedComponents;
        }
        const expected_len: usize = 8 + @as(usize, self.num_components) * 3;
        if (len < expected_len) return error.CorruptedData;

        self.max_h = 1;
        self.max_v = 1;

        for (0..self.num_components) |i| {
            const id = try self.readU8();
            const samp = try self.readU8();
            const q_id = try self.readU8();
            if (q_id >= 4) return error.InvalidDQT;

            const h_samp = samp >> 4;
            const v_samp = samp & 0x0F;
            if (h_samp == 0 or v_samp == 0 or h_samp > 4 or v_samp > 4) return error.CorruptedData;

            if (h_samp > self.max_h) self.max_h = h_samp;
            if (v_samp > self.max_v) self.max_v = v_samp;

            self.components[i] = .{
                .id = id,
                .h_samp = h_samp,
                .v_samp = v_samp,
                .q_table_id = q_id,
            };
        }
        if (len > expected_len) {
            const skip = len - expected_len;
            if (self.pos + skip > self.data.len) return error.PrematureEndOfStream;
            self.pos += skip;
        }
    }

    fn parseDQT(self: *JpegDecoder) !void {
        var len = @as(usize, try self.readU16());
        if (len < 2) return error.CorruptedData;
        len -= 2;

        while (len > 0) {
            const info = try self.readU8();
            len -= 1;
            const precision = info >> 4; // 0 = 8-bit, 1 = 16-bit
            const table_id = info & 0x0F;
            if (table_id >= 4) return error.InvalidDQT;

            const table_bytes: usize = if (precision == 0) 64 else 128;
            if (len < table_bytes) return error.PrematureEndOfStream;
            len -= table_bytes;

            for (0..64) |k| {
                const q_val: i32 = if (precision == 0)
                    try self.readU8()
                else
                    try self.readU16();
                self.q_tables[table_id][ZIGZAG[k]] = q_val;
            }
            self.has_q_table[table_id] = true;
        }
    }

    fn parseDHT(self: *JpegDecoder) !void {
        var len = @as(usize, try self.readU16());
        if (len < 2) return error.CorruptedData;
        len -= 2;

        while (len > 0) {
            const info = try self.readU8();
            len -= 1;
            const class = info >> 4; // 0 = DC, 1 = AC
            const table_id = info & 0x0F;
            if (table_id >= 4) return error.InvalidDHT;

            if (len < 16) return error.PrematureEndOfStream;
            var bits: [17]u8 = @splat(0);
            var total_symbols: usize = 0;
            for (1..17) |i| {
                bits[i] = try self.readU8();
                total_symbols += bits[i];
            }
            len -= 16;

            if (len < total_symbols) return error.PrematureEndOfStream;
            if (self.pos + total_symbols > self.data.len) return error.PrematureEndOfStream;
            const syms = self.data[self.pos .. self.pos + total_symbols];
            self.pos += total_symbols;
            len -= total_symbols;

            if (class == 0) {
                try self.dc_tables[table_id].build(&bits, syms);
                self.has_dc_table[table_id] = true;
            } else if (class == 1) {
                try self.ac_tables[table_id].build(&bits, syms);
                self.has_ac_table[table_id] = true;
            } else {
                return error.InvalidDHT;
            }
        }
    }

    fn parseDRI(self: *JpegDecoder) !void {
        const len = try self.readU16();
        if (len != 4) return error.CorruptedData;
        self.restart_interval = try self.readU16();
    }

    fn parseAPP14(self: *JpegDecoder) !void {
        const len = try self.readU16();
        if (len < 2) return error.CorruptedData;
        if (self.pos + len - 2 > self.data.len) return error.PrematureEndOfStream;

        const payload = self.data[self.pos .. self.pos + len - 2];
        self.pos += len - 2;

        if (payload.len >= 12 and std.mem.startsWith(u8, payload, "Adobe")) {
            self.adobe_transform = payload[11];
        }
    }

    fn parseSOS(self: *JpegDecoder) !void {
        if (self.num_components == 0 or self.width == 0 or self.height == 0) return error.InvalidSOS;
        const len = try self.readU16();
        if (len < 6) return error.CorruptedData;
        const num_comps = try self.readU8();
        if (num_comps != self.num_components) return error.InvalidSOS;
        const min_sos_len = @as(usize, 6) + @as(usize, num_comps) * 2;
        if (len < min_sos_len) return error.CorruptedData;

        var seen_mask: u4 = 0;
        for (0..num_comps) |scan_idx| {
            const id = try self.readU8();
            const tables = try self.readU8();
            const dc_id = tables >> 4;
            const ac_id = tables & 0x0F;
            if (dc_id >= 4 or ac_id >= 4) return error.InvalidDHT;

            // Match with SOF component and record SOS scan order
            var found = false;
            for (self.components[0..self.num_components], 0..) |*c, comp_idx| {
                if (c.id == id) {
                    const bit = @as(u4, 1) << @as(u2, @intCast(comp_idx));
                    if ((seen_mask & bit) != 0) return error.InvalidSOS;
                    seen_mask |= bit;
                    c.dc_table_id = dc_id;
                    c.ac_table_id = ac_id;
                    self.scan_order[scan_idx] = comp_idx;
                    found = true;
                    break;
                }
            }
            if (!found) return error.InvalidSOS;
        }

        const ss = try self.readU8();
        const se = try self.readU8();
        const a_val = try self.readU8();
        _ = ss;
        _ = se;
        _ = a_val;

        // Skip any extra bytes in SOS segment
        if (len > min_sos_len) {
            const skip = len - min_sos_len;
            if (self.pos + skip > self.data.len) return error.PrematureEndOfStream;
            self.pos += skip;
        }
    }

    fn decodeScanData(self: *JpegDecoder) !Image {
        // Verify all referenced quantization and Huffman tables were defined
        for (0..self.num_components) |c| {
            const comp = self.components[c];
            if (comp.q_table_id >= 4 or !self.has_q_table[comp.q_table_id]) return error.InvalidDQT;
            if (comp.dc_table_id >= 4 or !self.has_dc_table[comp.dc_table_id]) return error.InvalidHuffmanTable;
            if (comp.ac_table_id >= 4 or !self.has_ac_table[comp.ac_table_id]) return error.InvalidHuffmanTable;
        }

        const mcu_w = @as(u32, self.max_h) * 8;
        const mcu_h = @as(u32, self.max_v) * 8;
        const mcus_x = (self.width + mcu_w - 1) / mcu_w;
        const mcus_y = (self.height + mcu_h - 1) / mcu_h;

        // Allocate component planar buffers
        var planes: [4][]u8 = @splat(@as([]u8, &.{}));
        defer {
            for (0..self.num_components) |c| {
                if (planes[c].len > 0) self.allocator.free(planes[c]);
            }
        }

        for (0..self.num_components) |c| {
            const comp = self.components[c];
            const p_width = std.math.mul(usize, mcus_x, @as(usize, comp.h_samp) * 8) catch return error.InvalidDimensions;
            const p_height = std.math.mul(usize, mcus_y, @as(usize, comp.v_samp) * 8) catch return error.InvalidDimensions;
            const plane_bytes = std.math.mul(usize, p_width, p_height) catch return error.InvalidDimensions;
            planes[c] = try self.allocator.alloc(u8, plane_bytes);
            @memset(planes[c], 128);
        }

        var bit_reader = BitReader.init(self.data[self.pos..]);
        var dc_preds: [4]i64 = @splat(0);
        var mcu_count: u32 = 0;

        var block_coeffs: [64]i32 = undefined;
        var block_pixels: [64]u8 = undefined;

        for (0..mcus_y) |my| {
            for (0..mcus_x) |mx| {
                if (self.restart_interval > 0 and mcu_count > 0 and (mcu_count % self.restart_interval) == 0) {
                    try bit_reader.handleRestart();
                    @memset(&dc_preds, 0);
                }

                for (0..self.num_components) |scan_i| {
                    const c = self.scan_order[scan_i];
                    const comp = self.components[c];
                    const q_table = &self.q_tables[comp.q_table_id];
                    const dc_table = &self.dc_tables[comp.dc_table_id];
                    const ac_table = &self.ac_tables[comp.ac_table_id];

                    for (0..comp.v_samp) |vy| {
                        for (0..comp.h_samp) |hx| {
                            @memset(&block_coeffs, 0);

                            // 1. Decode DC
                            const s = try bit_reader.decodeSymbol(dc_table);
                            if (s > 15) return error.CorruptedData;
                            const dc_bits = try bit_reader.readBits(s);
                            const dc_diff = extendSign(@intCast(dc_bits), s);
                            dc_preds[c] = std.math.clamp(dc_preds[c] +| @as(i64, dc_diff), -32767, 32767);
                            const dc_prod = dc_preds[c] * @as(i64, q_table[0]);
                            block_coeffs[0] = @intCast(std.math.clamp(dc_prod, -32767, 32767));

                            // 2. Decode AC
                            var k: usize = 1;
                            while (k < 64) {
                                const ac_sym = try bit_reader.decodeSymbol(ac_table);
                                if (ac_sym == 0) break; // EOB

                                const run = ac_sym >> 4;
                                const size = ac_sym & 0x0F;

                                if (ac_sym == 0xF0) {
                                    // ZRL (16 zeroes)
                                    k += 16;
                                    continue;
                                }

                                k += run;
                                if (k >= 64) return error.CorruptedData;

                                const ac_bits = try bit_reader.readBits(size);
                                const ac_val = extendSign(@intCast(ac_bits), size);
                                const zz = ZIGZAG[k];
                                const ac_prod = @as(i64, ac_val) * @as(i64, q_table[zz]);
                                block_coeffs[zz] = @intCast(std.math.clamp(ac_prod, -32767, 32767));
                                k += 1;
                            }

                            // 3. IDCT
                            idctBlock(&block_coeffs, &block_pixels);

                            // 4. Store into planar buffer
                            const plane_w = @as(usize, mcus_x) * @as(usize, comp.h_samp) * 8;
                            const start_x = (mx * @as(usize, comp.h_samp) + hx) * 8;
                            const start_y = (my * @as(usize, comp.v_samp) + vy) * 8;

                            for (0..8) |by| {
                                const dest_off = (start_y + by) * plane_w + start_x;
                                @memcpy(planes[c][dest_off .. dest_off + 8], block_pixels[by * 8 .. by * 8 + 8]);
                            }
                        }
                    }
                }
                mcu_count += 1;
            }
        }

        // Convert planes to final interleaved output
        const total_pixels = std.math.mul(usize, self.width, self.height) catch return error.InvalidDimensions;

        if (self.num_components == 1) {
            const out_data = try self.allocator.alloc(u8, total_pixels);
            const plane_w = mcus_x * @as(u32, self.components[0].h_samp) * 8;
            for (0..self.height) |y| {
                const src_row = planes[0][y * plane_w .. y * plane_w + self.width];
                const dst_row = out_data[y * self.width .. (y + 1) * self.width];
                @memcpy(dst_row, src_row);
            }
            return Image{
                .width = self.width,
                .height = self.height,
                .channels = 1,
                .data = out_data,
            };
        } else if (self.num_components == 3) {
            const out_bytes = std.math.mul(usize, total_pixels, 3) catch return error.InvalidDimensions;
            const out_data = try self.allocator.alloc(u8, out_bytes);
            const y_stride = mcus_x * @as(u32, self.components[0].h_samp) * 8;
            const cb_stride = mcus_x * @as(u32, self.components[1].h_samp) * 8;
            const cr_stride = mcus_x * @as(u32, self.components[2].h_samp) * 8;

            const max_h = @as(u32, self.max_h);
            const max_v = @as(u32, self.max_v);
            const c0 = self.components[0];
            const c1 = self.components[1];
            const c2 = self.components[2];

            // ISO 32000-1 §7.4.8: APP14 marker overrides /DecodeParms /ColorTransform; default for 3-comp is YCbCr (1)
            const use_ycbcr = if (self.adobe_transform) |at|
                (at != 0)
            else if (self.options.color_transform) |ct|
                (ct != 0)
            else
                true;
            const is_rgb = !use_ycbcr;

            for (0..self.height) |y| {
                const y0 = (y * @as(u32, c0.v_samp)) / max_v;
                const cy1 = (y * @as(u32, c1.v_samp)) / max_v;
                const cy2 = (y * @as(u32, c2.v_samp)) / max_v;
                const y_row = planes[0][y0 * y_stride ..];
                const cb_row = planes[1][cy1 * cb_stride ..];
                const cr_row = planes[2][cy2 * cr_stride ..];

                for (0..self.width) |x| {
                    const x0 = (x * @as(u32, c0.h_samp)) / max_h;
                    const cx1 = (x * @as(u32, c1.h_samp)) / max_h;
                    const cx2 = (x * @as(u32, c2.h_samp)) / max_h;
                    const y_val = @as(i32, y_row[x0]);
                    const cb_val = @as(i32, cb_row[cx1]) - 128;
                    const cr_val = @as(i32, cr_row[cx2]) - 128;

                    const out_idx = (y * self.width + x) * 3;
                    if (is_rgb) {
                        out_data[out_idx + 0] = y_row[x0];
                        out_data[out_idx + 1] = cb_row[cx1];
                        out_data[out_idx + 2] = cr_row[cx2];
                    } else {
                        // Standard BT.601 integer YCbCr -> RGB
                        const r = y_val + ((91881 * cr_val + 32768) >> 16);
                        const g = y_val - ((22554 * cb_val + 46802 * cr_val + 32768) >> 16);
                        const b = y_val + ((116130 * cb_val + 32768) >> 16);

                        out_data[out_idx + 0] = @intCast(std.math.clamp(r, 0, 255));
                        out_data[out_idx + 1] = @intCast(std.math.clamp(g, 0, 255));
                        out_data[out_idx + 2] = @intCast(std.math.clamp(b, 0, 255));
                    }
                }
            }

            return Image{
                .width = self.width,
                .height = self.height,
                .channels = 3,
                .data = out_data,
            };
        } else if (self.num_components == 4) {
            const y_stride = mcus_x * @as(u32, self.components[0].h_samp) * 8;
            const cb_stride = mcus_x * @as(u32, self.components[1].h_samp) * 8;
            const cr_stride = mcus_x * @as(u32, self.components[2].h_samp) * 8;
            const k_stride = mcus_x * @as(u32, self.components[3].h_samp) * 8;

            const c0 = self.components[0];
            const c1 = self.components[1];
            const c2 = self.components[2];
            const c3 = self.components[3];
            const max_h = @as(u32, self.max_h);
            const max_v = @as(u32, self.max_v);

            // ISO 32000-1 §7.4.8: APP14 overrides /DecodeParms /ColorTransform; default for 4-comp is raw CMYK (0)
            const is_ycck = if (self.adobe_transform) |at|
                (at == 2)
            else if (self.options.color_transform) |ct|
                (ct != 0)
            else
                false;

            if (self.options.raw_cmyk) {
                const out_bytes = std.math.mul(usize, total_pixels, 4) catch return error.InvalidDimensions;
                const out_data = try self.allocator.alloc(u8, out_bytes);
                for (0..self.height) |y| {
                    const y0 = (y * @as(u32, c0.v_samp)) / max_v;
                    const y1 = (y * @as(u32, c1.v_samp)) / max_v;
                    const y2 = (y * @as(u32, c2.v_samp)) / max_v;
                    const y3 = (y * @as(u32, c3.v_samp)) / max_v;

                    const y_row = planes[0][y0 * y_stride ..];
                    const cb_row = planes[1][y1 * cb_stride ..];
                    const cr_row = planes[2][y2 * cr_stride ..];
                    const k_row = planes[3][y3 * k_stride ..];

                    for (0..self.width) |x| {
                        const x0 = (x * @as(u32, c0.h_samp)) / max_h;
                        const x1 = (x * @as(u32, c1.h_samp)) / max_h;
                        const x2 = (x * @as(u32, c2.h_samp)) / max_h;
                        const x3 = (x * @as(u32, c3.h_samp)) / max_h;

                        const out_idx = (y * self.width + x) * 4;
                        if (is_ycck) {
                            // libjpeg ycck_cmyk_convert / PDF.js _convertYcckToCmyk:
                            // C = 255 - R, M = 255 - G, Y = 255 - B, K = K (unchanged)
                            const y_val = @as(i32, y_row[x0]);
                            const cb_val = @as(i32, cb_row[x1]) - 128;
                            const cr_val = @as(i32, cr_row[x2]) - 128;

                            const r: u8 = @intCast(std.math.clamp(y_val + ((91881 * cr_val + 32768) >> 16), 0, 255));
                            const g: u8 = @intCast(std.math.clamp(y_val - ((22554 * cb_val + 46802 * cr_val + 32768) >> 16), 0, 255));
                            const b: u8 = @intCast(std.math.clamp(y_val + ((116130 * cb_val + 32768) >> 16), 0, 255));

                            out_data[out_idx + 0] = 255 - r;
                            out_data[out_idx + 1] = 255 - g;
                            out_data[out_idx + 2] = 255 - b;
                            out_data[out_idx + 3] = k_row[x3];
                        } else {
                            out_data[out_idx + 0] = y_row[x0];
                            out_data[out_idx + 1] = cb_row[x1];
                            out_data[out_idx + 2] = cr_row[x2];
                            out_data[out_idx + 3] = k_row[x3];
                        }
                    }
                }
                return Image{
                    .width = self.width,
                    .height = self.height,
                    .channels = 4,
                    .data = out_data,
                };
            }

            // Standalone JPEG: CMYK or YCCK -> RGB
            const out_bytes = std.math.mul(usize, total_pixels, 3) catch return error.InvalidDimensions;
            const out_data = try self.allocator.alloc(u8, out_bytes);

            for (0..self.height) |y| {
                const y0 = (y * @as(u32, c0.v_samp)) / max_v;
                const y1 = (y * @as(u32, c1.v_samp)) / max_v;
                const y2 = (y * @as(u32, c2.v_samp)) / max_v;
                const y3 = (y * @as(u32, c3.v_samp)) / max_v;

                const y_row = planes[0][y0 * y_stride ..];
                const cb_row = planes[1][y1 * cb_stride ..];
                const cr_row = planes[2][y2 * cr_stride ..];
                const k_row = planes[3][y3 * k_stride ..];

                for (0..self.width) |x| {
                    const x0 = (x * @as(u32, c0.h_samp)) / max_h;
                    const x1 = (x * @as(u32, c1.h_samp)) / max_h;
                    const x2 = (x * @as(u32, c2.h_samp)) / max_h;
                    const x3 = (x * @as(u32, c3.h_samp)) / max_h;

                    const out_idx = (y * self.width + x) * 3;
                    if (is_ycck) {
                        // Adobe Photoshop YCCK (APP14=2) stores inverted CMYK passed through cmyk_ycck_convert:
                        // R = 255 - (255 - C) = C, G = M, B = Y, and channel 3 is (255 - K).
                        // Non-Adobe YCCK (ColorTransform=1 without APP14=2) encodes R = 255 - C, G = 255 - M, B = 255 - Y, K = K.
                        const y_val = @as(i32, y_row[x0]);
                        const cb_val = @as(i32, cb_row[x1]) - 128;
                        const cr_val = @as(i32, cr_row[x2]) - 128;

                        const r_ycc: u8 = @intCast(std.math.clamp(y_val + ((91881 * cr_val + 32768) >> 16), 0, 255));
                        const g_ycc: u8 = @intCast(std.math.clamp(y_val - ((22554 * cb_val + 46802 * cr_val + 32768) >> 16), 0, 255));
                        const b_ycc: u8 = @intCast(std.math.clamp(y_val + ((116130 * cb_val + 32768) >> 16), 0, 255));

                        const rgb = if (self.adobe_transform == 2)
                            geom.cmykBytesToRgb(r_ycc, g_ycc, b_ycc, 255 - k_row[x3])
                        else
                            geom.cmykBytesToRgb(255 - r_ycc, 255 - g_ycc, 255 - b_ycc, k_row[x3]);
                        out_data[out_idx + 0] = rgb[0];
                        out_data[out_idx + 1] = rgb[1];
                        out_data[out_idx + 2] = rgb[2];
                    } else if (self.adobe_transform == 0) {
                        // Adobe APP14 transform=0 CMYK stores inverted ink channels (255 - C/M/Y/K)
                        const rgb = geom.cmykBytesToRgb(
                            255 - y_row[x0],
                            255 - cb_row[x1],
                            255 - cr_row[x2],
                            255 - k_row[x3],
                        );
                        out_data[out_idx + 0] = rgb[0];
                        out_data[out_idx + 1] = rgb[1];
                        out_data[out_idx + 2] = rgb[2];
                    } else {
                        // Raw non-Adobe CMYK -> RGB
                        const rgb = geom.cmykBytesToRgb(y_row[x0], cb_row[x1], cr_row[x2], k_row[x3]);
                        out_data[out_idx + 0] = rgb[0];
                        out_data[out_idx + 1] = rgb[1];
                        out_data[out_idx + 2] = rgb[2];
                    }
                }
            }

            return Image{
                .width = self.width,
                .height = self.height,
                .channels = 3,
                .data = out_data,
            };
        }

        return error.UnsupportedComponents;
    }
};

pub fn decode(allocator: std.mem.Allocator, data: []const u8) !Image {
    var dec = JpegDecoder.init(allocator, data);
    return dec.decode();
}

pub fn decodePdf(allocator: std.mem.Allocator, data: []const u8, color_transform: ?u8) !Image {
    var dec = JpegDecoder.initWithOptions(allocator, data, .{
        .raw_cmyk = true,
        .color_transform = color_transform,
    });
    return dec.decode();
}

test "idct on flat block" {
    var coeffs = @as([64]i32, @splat(0));
    coeffs[0] = 100 * 8; // DC level
    var out: [64]u8 = undefined;
    idctBlock(&coeffs, &out);
    for (out) |px| {
        try std.testing.expectEqual(@as(u8, 228), px); // 100 + 128 = 228
    }
}

test "idct comparison with floating point reference" {
    var coeffs = @as([64]i32, @splat(0));
    coeffs[0] = 30 * 8;
    coeffs[1] = 40;
    coeffs[8] = -25;
    coeffs[9] = 15;
    coeffs[14] = -10;

    var int_out: [64]u8 = undefined;
    idctBlock(&coeffs, &int_out);

    // Compute float reference
    for (0..8) |y| {
        for (0..8) |x| {
            var sum: f64 = 0.0;
            for (0..8) |v| {
                const cv: f64 = if (v == 0) 1.0 / @sqrt(2.0) else 1.0;
                for (0..8) |u| {
                    const cu: f64 = if (u == 0) 1.0 / @sqrt(2.0) else 1.0;
                    const coeff: f64 = @floatFromInt(coeffs[v * 8 + u]);
                    const cos_u = @cos((@as(f64, @floatFromInt(2 * x + 1)) * @as(f64, @floatFromInt(u)) * std.math.pi) / 16.0);
                    const cos_v = @cos((@as(f64, @floatFromInt(2 * y + 1)) * @as(f64, @floatFromInt(v)) * std.math.pi) / 16.0);
                    sum += cu * cv * coeff * cos_u * cos_v;
                }
            }
            const expected_val = std.math.clamp(sum / 4.0 + 128.0 + 0.5, 0.0, 255.0);
            const expected_px = @as(u8, @intFromFloat(expected_val));
            const actual_px = int_out[y * 8 + x];
            const diff = @abs(@as(i16, expected_px) - @as(i16, actual_px));
            try std.testing.expect(diff <= 2);
        }
    }
}

test "decode minimal 8x8 grayscale jpeg" {
    // Valid minimal 8x8 grayscale JPEG
    // Generated with flat DC=128
    const minimal_jpeg = [_]u8{
        0xFF, 0xD8, // SOI
        // DQT table 0
        0xFF, 0xDB,
        0x00, 0x43,
        0x00, 1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,
        // SOF0: 8x8, 1 component
           0xFF,
        0xC0, 0x00,
        0x0B, 0x08,
        0x00, 0x08,
        0x00, 0x08,
        0x01, 0x01,
        0x11, 0x00,
        // DHT DC 0: symbol 0 has 1-bit code '0'
        0xFF, 0xC4,
        0x00, 0x14,
        0x00, 0x01,
        0x00, 0x00,
        0x00, 0x00,
        0x00, 0x00,
        0x00, 0x00,
        0x00, 0x00,
        0x00, 0x00,
        0x00, 0x00,
        0x00,
        0x00, // code 0 has symbol 0 (DC diff length 0)
        // DHT AC 0: symbol 0 (EOB) has 1-bit code '0'
        0xFF,
        0xC4,
        0x00,
        0x14,
        0x10,
        0x01,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00, // code 0 has symbol 0 (EOB)
        // SOS
        0xFF,
        0xDA,
        0x00,
        0x08,
        0x01,
        0x01,
        0x00,
        0x00,
        0x3F,
        0x00,
        // Bitstream: DC symbol 0 (bit 0), AC symbol 0 (bit 0), padding with 1s: 0b00111111 = 0x3F
        0x3F,
        // EOI
        0xFF,
        0xD9,
    };

    var img = try decode(std.testing.allocator, &minimal_jpeg);
    defer img.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(u32, 8), img.width);
    try std.testing.expectEqual(@as(u32, 8), img.height);
    try std.testing.expectEqual(@as(u8, 1), img.channels);
    try std.testing.expectEqual(@as(usize, 64), img.data.len);
    // Flat block with DC=0 -> level shifted to 128
    for (img.data) |px| {
        try std.testing.expectEqual(@as(u8, 128), px);
    }
}

test "decode minimal 8x8 3-component RGB jpeg" {
    const rgb_jpeg = [_]u8{
        0xff, 0xd8, 0xff, 0xdb, 0x00, 0x43, 0x00,
        0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01,
        0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01,
        0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01,
        0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01,
        0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01,
        0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01,
        0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01,
        0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01,
        0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01,
        0x01, 0xff, 0xc0, 0x00, 0x11, 0x08, 0x00,
        0x08, 0x00, 0x08, 0x03, 0x01, 0x11, 0x00,
        0x02, 0x11, 0x00, 0x03, 0x11, 0x00, 0xff,
        0xc4, 0x00, 0x14, 0x00, 0x01, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0xff, 0xc4, 0x00, 0x14, 0x10, 0x01, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0xff, 0xda, 0x00, 0x0c, 0x03, 0x01,
        0x00, 0x02, 0x00, 0x03, 0x00, 0x00, 0x3f,
        0x00, 0x03, 0xff, 0xd9,
    };

    var img = try decode(std.testing.allocator, &rgb_jpeg);
    defer img.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(u32, 8), img.width);
    try std.testing.expectEqual(@as(u32, 8), img.height);
    try std.testing.expectEqual(@as(u8, 3), img.channels);
    try std.testing.expectEqual(@as(usize, 8 * 8 * 3), img.data.len);
    // Flat block with Y=128, Cb=128, Cr=128 -> R=128, G=128, B=128
    for (img.data) |px| {
        try std.testing.expectEqual(@as(u8, 128), px);
    }
}

test "decode minimal 8x8 4-component CMYK jpeg" {
    const cmyk_jpeg = [_]u8{
        0xff, 0xd8, // SOI
        // DQT 0
        0xff, 0xdb,
        0x00, 0x43,
        0x00, 1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,
        // SOF0: 8x8, 4 components
           0xff,
        0xc0, 0x00,
        0x14, 0x08,
        0x00, 0x08,
        0x00, 0x08,
        0x04, 0x01,
        0x11, 0x00,
        0x02, 0x11,
        0x00, 0x03,
        0x11, 0x00,
        0x04, 0x11,
        0x00,
        // DHT DC 0
        0xff,
        0xc4, 0x00,
        0x14, 0x00,
        0x01, 0x00,
        0x00, 0x00,
        0x00, 0x00,
        0x00, 0x00,
        0x00, 0x00,
        0x00, 0x00,
        0x00, 0x00,
        0x00, 0x00,
        0x00,
        // DHT AC 0
        0xff,
        0xc4, 0x00,
        0x14, 0x10,
        0x01, 0x00,
        0x00, 0x00,
        0x00, 0x00,
        0x00, 0x00,
        0x00, 0x00,
        0x00, 0x00,
        0x00, 0x00,
        0x00, 0x00,
        0x00,
        // SOS: 4 components
        0xff,
        0xda, 0x00,
        0x0e, 0x04,
        0x01, 0x00,
        0x02, 0x00,
        0x03, 0x00,
        0x04, 0x00,
        0x00, 0x3f,
        0x00,
        // Bitstream: 4 blocks of (DC 0, AC 0): 0b00000000 = 0x00
        0x00,
        0xff, 0xd9,
    };

    var img = try decode(std.testing.allocator, &cmyk_jpeg);
    defer img.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(u32, 8), img.width);
    try std.testing.expectEqual(@as(u32, 8), img.height);
    try std.testing.expectEqual(@as(u8, 3), img.channels);
    try std.testing.expectEqual(@as(usize, 8 * 8 * 3), img.data.len);
}

test "decode 16x8 grayscale jpeg with restart marker" {
    const rst_jpeg = [_]u8{
        0xff, 0xd8, // SOI
        // DRI: restart interval = 1 MCU
        0xff, 0xdd,
        0x00, 0x04,
        0x00, 0x01,
        // DQT 0
        0xff, 0xdb,
        0x00, 0x43,
        0x00, 1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,    1,
        1,
        // SOF0: 16 wide, 8 high, 1 component
           0xff,
        0xc0, 0x00,
        0x0b, 0x08,
        0x00, 0x08,
        0x00, 0x10,
        0x01, 0x01,
        0x11, 0x00,
        // DHT DC 0
        0xff, 0xc4,
        0x00, 0x14,
        0x00, 0x01,
        0x00, 0x00,
        0x00, 0x00,
        0x00, 0x00,
        0x00, 0x00,
        0x00, 0x00,
        0x00, 0x00,
        0x00, 0x00,
        0x00, 0x00,
        // DHT AC 0
        0xff, 0xc4,
        0x00, 0x14,
        0x10, 0x01,
        0x00, 0x00,
        0x00, 0x00,
        0x00, 0x00,
        0x00, 0x00,
        0x00, 0x00,
        0x00, 0x00,
        0x00, 0x00,
        0x00, 0x00,
        // SOS
        0xff, 0xda,
        0x00, 0x08,
        0x01, 0x01,
        0x00, 0x00,
        0x3f, 0x00,
        // MCU 0: DC 0, AC 0, padded with 1s: 0b00111111 = 0x3F
        0x3f,
        // RST0
        0xff,
        0xd0,
        // MCU 1: DC 0, AC 0, padded with 1s: 0x3F
        0x3f,
        // EOI
        0xff, 0xd9,
    };

    var img = try decode(std.testing.allocator, &rst_jpeg);
    defer img.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(u32, 16), img.width);
    try std.testing.expectEqual(@as(u32, 8), img.height);
    try std.testing.expectEqual(@as(u8, 1), img.channels);
    try std.testing.expectEqual(@as(usize, 16 * 8), img.data.len);
    for (img.data) |px| {
        try std.testing.expectEqual(@as(u8, 128), px);
    }
}

test "jpeg hardening: oversubscribed DHT, invalid table IDs, unsupported SOF, truncated scan, Adobe CMYK/YCCK" {
    const alloc = std.testing.allocator;

    // 1. Oversubscribed Huffman table (3 codes of length 1)
    var ht = HuffmanTable{};
    var bad_bits = @as([17]u8, @splat(0));
    bad_bits[1] = 3;
    const vals = [_]u8{ 0, 1, 2 };
    try std.testing.expectError(error.InvalidHuffmanTable, ht.build(&bad_bits, &vals));

    // 2. Unsupported SOF markers (0xC1 Extended, 0xC3 Lossless)
    const sof1 = [_]u8{ 0xFF, 0xD8, 0xFF, 0xC1, 0x00, 0x0B, 0x08, 0x00, 0x08, 0x00, 0x08, 0x01, 0x01, 0x11, 0x00, 0xFF, 0xD9 };
    try std.testing.expectError(error.UnsupportedSOF, decode(alloc, &sof1));
    const sof3 = [_]u8{ 0xFF, 0xD8, 0xFF, 0xC3, 0x00, 0x0B, 0x08, 0x00, 0x08, 0x00, 0x08, 0x01, 0x01, 0x11, 0x00, 0xFF, 0xD9 };
    try std.testing.expectError(error.UnsupportedSOF, decode(alloc, &sof3));

    // 3. Invalid q_table_id >= 4 in SOF0
    const bad_qid = [_]u8{ 0xFF, 0xD8, 0xFF, 0xC0, 0x00, 0x0B, 0x08, 0x00, 0x08, 0x00, 0x08, 0x01, 0x01, 0x11, 0x05, 0xFF, 0xD9 };
    try std.testing.expectError(error.InvalidDQT, decode(alloc, &bad_qid));

    // 4. Truncated scan data must return PrematureEndOfStream instead of decoding zeros
    const trunc_jpeg = [_]u8{
        0xFF, 0xD8,
        0xFF, 0xDB,
        0x00, 0x43,
        0x00,
    } ++ (@as([64]u8, @splat(1))) ++ [_]u8{
        0xFF, 0xC0, 0x00, 0x0B, 0x08, 0x00, 0x08, 0x00, 0x08, 0x01, 0x01, 0x11, 0x00,
        0xFF, 0xC4, 0x00, 0x14, 0x00, 0x01,
    } ++ (@as([16]u8, @splat(0))) ++ [_]u8{
        0xFF, 0xC4, 0x00, 0x14, 0x10, 0x01,
    } ++ (@as([16]u8, @splat(0))) ++ [_]u8{
        0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3F, 0x00,
        // Empty scan data before EOI!
        0xFF, 0xD9,
    };
    try std.testing.expectError(error.PrematureEndOfStream, decode(alloc, &trunc_jpeg));

    // 5. Adobe APP14 transform=0 CMYK with all-255 channels (0 ink -> white RGB 255,255,255)
    // DC=0 -> decoded plane value 128; inverted = 255 - 128 = 127. Verify Adobe APP14=0 differs from non-Adobe CMYK
    // Using DC=127 (all 255 after level shift): symbol 8 (1-bit code 0) -> diff +127 (bits 01111111 = 0x7F -> wait 7 bits = 127)
    // Simpler: test APP14=2 (YCCK) with Y=128, Cb=128, Cr=128, K=128 -> inv_c=inv_m=inv_y=128 -> C=M=Y=K=127
    const ycck_jpeg = [_]u8{
        0xFF, 0xD8,
        // APP14 "Adobe", ver=100, flags0=0, flags1=0, transform=2 (YCCK)
        0xFF, 0xEE,
        0x00, 0x0E,
        'A',  'd',
        'o',  'b',
        'e',  0x00,
        0x64, 0x00,
        0x00, 0x00,
        0x00, 0x02,
        0xFF, 0xDB,
        0x00, 0x43,
        0x00,
    } ++ (@as([64]u8, @splat(1))) ++ [_]u8{
        0xFF, 0xC0, 0x00, 0x14, 0x08, 0x00, 0x08, 0x00, 0x08, 0x04,
        0x01, 0x11, 0x00, 0x02, 0x11, 0x00, 0x03, 0x11, 0x00, 0x04,
        0x11, 0x00, 0xFF, 0xC4, 0x00, 0x14, 0x00, 0x01,
    } ++ (@as([16]u8, @splat(0))) ++ [_]u8{
        0xFF, 0xC4, 0x00, 0x14, 0x10, 0x01,
    } ++ (@as([16]u8, @splat(0))) ++ [_]u8{
        // SOS in reversed order (4, 3, 2, 1) to test scan_order handling too!
        0xFF, 0xDA, 0x00, 0x0E, 0x04,
        0x04, 0x00, 0x03, 0x00, 0x02,
        0x00, 0x01, 0x00, 0x00, 0x3F,
        0x00, 0x00, 0xFF, 0xD9,
    };
    var ycck_img = try decode(alloc, &ycck_jpeg);
    defer ycck_img.deinit(alloc);
    const expected_rgb = geom.cmykBytesToRgb(128, 128, 128, 127);
    try std.testing.expectEqual(expected_rgb[0], ycck_img.data[0]);
    try std.testing.expectEqual(expected_rgb[1], ycck_img.data[1]);
    try std.testing.expectEqual(expected_rgb[2], ycck_img.data[2]);

    // 5b. Non-midpoint Adobe Photoshop YCCK (APP14=2) pure white (Y=0, Cb=128, Cr=128, K=255):
    //     - Standalone decode() MUST produce pure white (255, 255, 255), NOT inverted dark black!
    //     - PDF decodePdf() MUST produce inverted raw CMYK (255, 255, 255, 255) for PDF /Decode [1 0 1 0 1 0 1 0].
    const photoshop_white_ycck = [_]u8{
        0xFF, 0xD8,
        0xFF, 0xEE,
        0x00, 0x0E,
        'A',  'd',
        'o',  'b',
        'e',  0x00,
        0x64, 0x00,
        0x00, 0x00,
        0x00, 0x02,
        0xFF, 0xDB,
        0x00, 0x43,
        0x00,
    } ++ (@as([64]u8, @splat(8))) ++ [_]u8{
        0xFF, 0xC0, 0x00, 0x14, 0x08, 0x00, 0x01, 0x00, 0x01, 0x04,
        0x01, 0x11, 0x00, 0x02, 0x11, 0x00, 0x03, 0x11, 0x00, 0x04,
        0x11, 0x00,
        // DC table 0: len1=1 ('0'->sym 0), len2=1 ('10'->sym 8)
        0xFF, 0xC4, 0x00, 0x15, 0x00, 0x01, 0x01,
    } ++ (@as([14]u8, @splat(0))) ++ [_]u8{
        0x00, 0x08,
        // AC table 0: len1=1 ('0'->EOB)
        0xFF, 0xC4,
        0x00, 0x14,
        0x10, 0x01,
    } ++ (@as([16]u8, @splat(0))) ++ [_]u8{
        0xFF, 0xDA, 0x00, 0x0E, 0x04,
        0x01, 0x00, 0x02, 0x00, 0x03,
        0x00, 0x04, 0x00, 0x00, 0x3F,
        0x00,
        // Y=0 (sym 8, 0x00), Cb=128 (sym 0), Cr=128 (sym 0), K=255 (sym 8, 0xFF)
        0x80, 0x01, 0x7F, 0xBF,
        0xFF, 0xD9,
    };
    var ps_white = try decode(alloc, &photoshop_white_ycck);
    defer ps_white.deinit(alloc);
    try std.testing.expectEqualSlices(u8, &.{ 255, 255, 255 }, ps_white.data[0..3]);

    var ps_white_pdf = try decodePdf(alloc, &photoshop_white_ycck, null);
    defer ps_white_pdf.deinit(alloc);
    try std.testing.expectEqualSlices(u8, &.{ 255, 255, 255, 255 }, ps_white_pdf.data[0..4]);

    // 6. Extreme DC/AC coefficients in idctBlock must not trigger integer overflow panic
    var extreme_coeffs = @as([64]i32, @splat(std.math.maxInt(i32)));
    extreme_coeffs[1] = std.math.minInt(i32);
    var extreme_out: [64]u8 = undefined;
    idctBlock(&extreme_coeffs, &extreme_out);

    // 7. decodePdf returns raw 4-comp CMYK (128,128,128,128) and respects ColorTransform override
    const raw_cmyk_jpeg = [_]u8{
        0xFF, 0xD8,
        0xFF, 0xDB,
        0x00, 0x43,
        0x00,
    } ++ (@as([64]u8, @splat(1))) ++ [_]u8{
        0xFF, 0xC0, 0x00, 0x14, 0x08, 0x00, 0x08, 0x00, 0x08, 0x04,
        0x01, 0x11, 0x00, 0x02, 0x11, 0x00, 0x03, 0x11, 0x00, 0x04,
        0x11, 0x00, 0xFF, 0xC4, 0x00, 0x14, 0x00, 0x01,
    } ++ (@as([16]u8, @splat(0))) ++ [_]u8{
        0xFF, 0xC4, 0x00, 0x14, 0x10, 0x01,
    } ++ (@as([16]u8, @splat(0))) ++ [_]u8{
        0xFF, 0xDA, 0x00, 0x0E, 0x04,
        0x01, 0x00, 0x02, 0x00, 0x03,
        0x00, 0x04, 0x00, 0x00, 0x3F,
        0x00, 0x00, 0xFF, 0xD9,
    };
    var pdf_cmyk = try decodePdf(alloc, &raw_cmyk_jpeg, null);
    defer pdf_cmyk.deinit(alloc);
    try std.testing.expectEqual(@as(u8, 4), pdf_cmyk.channels);
    try std.testing.expectEqual(@as(usize, 8 * 8 * 4), pdf_cmyk.data.len);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 128, 128, 128, 128 }, pdf_cmyk.data[0..4]);

    // With ColorTransform=1 (YCCK), Y=128,Cb=128,Cr=128,K=128 -> C=127,M=127,Y=127,K=128
    var pdf_ycck = try decodePdf(alloc, &raw_cmyk_jpeg, 1);
    defer pdf_ycck.deinit(alloc);
    try std.testing.expectEqual(@as(u8, 4), pdf_ycck.channels);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 127, 127, 127, 128 }, pdf_ycck.data[0..4]);

    // 8. Malformed APP14 length (< 2 or truncated) returns clean error instead of misparsing payload as markers
    const bad_app14_short = [_]u8{ 0xFF, 0xD8, 0xFF, 0xEE, 0x00, 0x01, 0xFF, 0xD9 };
    try std.testing.expectError(error.CorruptedData, decode(alloc, &bad_app14_short));

    const bad_app14_trunc = [_]u8{ 0xFF, 0xD8, 0xFF, 0xEE, 0x00, 0x0A, 'A', 'd' };
    try std.testing.expectError(error.PrematureEndOfStream, decode(alloc, &bad_app14_trunc));
}
