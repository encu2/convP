const std = @import("std");

pub inline fn paethPredictor(a: u8, b: u8, c: u8) u8 {
    const ai: i32 = a;
    const bi: i32 = b;
    const ci: i32 = c;
    const p = ai + bi - ci;
    const pa = @abs(p - ai);
    const pb = @abs(p - bi);
    const pc = @abs(p - ci);
    if (pa <= pb and pa <= pc) return a;
    if (pb <= pc) return b;
    return c;
}

/// Applies inverse predictor decoding on uncompressed stream data into a newly allocated buffer.
pub fn decodePredictor(
    allocator: std.mem.Allocator,
    data: []const u8,
    predictor: u32,
    colors: u32,
    bits_per_component: u32,
    columns: u32,
) ![]u8 {
    if (predictor <= 1) {
        return try allocator.dupe(u8, data);
    }

    if (colors == 0 or bits_per_component == 0 or columns == 0) {
        return error.InvalidParameters;
    }

    const bits_per_pixel_u64 = @as(u64, colors) * @as(u64, bits_per_component);
    const bpp_u64 = ((bits_per_pixel_u64 - 1) / 8) + 1;
    const row_bits_u64 = std.math.mul(u64, @as(u64, columns), bits_per_pixel_u64) catch return error.InvalidParameters;
    const bytes_per_row_u64 = ((row_bits_u64 - 1) / 8) + 1;

    const bpp = std.math.cast(usize, bpp_u64) orelse return error.InvalidParameters;
    const bytes_per_row = std.math.cast(usize, bytes_per_row_u64) orelse return error.InvalidParameters;
    if (bpp == 0 or bytes_per_row == 0) return error.InvalidParameters;

    if (predictor == 2) {
        // TIFF Predictor 2 (Horizontal differencing)
        if (bits_per_component != 1 and bits_per_component != 2 and bits_per_component != 4 and
            bits_per_component != 8 and bits_per_component != 16)
        {
            return error.UnsupportedBitsPerComponent;
        }

        var out = try allocator.alloc(u8, data.len);
        errdefer allocator.free(out);
        @memcpy(out, data);

        if (bits_per_component == 8) {
            var r: usize = 0;
            while (r < out.len) {
                const row_len = @min(bytes_per_row, out.len - r);
                if (bpp < row_len) {
                    const row_end = r + row_len;
                    var c = r + bpp;
                    while (c < row_end) : (c += 1) {
                        out[c] = out[c] +% out[c - bpp];
                    }
                }
                if (bytes_per_row >= out.len - r) break;
                r += bytes_per_row;
            }
            return out;
        }

        if (bits_per_component == 16) {
            const stride_bytes = std.math.mul(usize, @as(usize, colors), 2) catch return error.InvalidParameters;
            var r: usize = 0;
            while (r < out.len) {
                const row_len = @min(bytes_per_row, out.len - r);
                if (stride_bytes < row_len) {
                    const row_end = r + row_len;
                    var c = r + stride_bytes;
                    while (c + 1 < row_end) : (c += 2) {
                        const prev_val = std.mem.readInt(u16, out[c - stride_bytes ..][0..2], .big);
                        const cur_val = std.mem.readInt(u16, out[c..][0..2], .big);
                        std.mem.writeInt(u16, out[c..][0..2], cur_val +% prev_val, .big);
                    }
                }
                if (bytes_per_row >= out.len - r) break;
                r += bytes_per_row;
            }
            return out;
        }

        // Sub-byte TIFF Predictor 2 (bpc == 1, 2, or 4)
        _ = std.math.cast(usize, row_bits_u64) orelse return error.InvalidParameters;
        const bpc_u4: u4 = @intCast(bits_per_component);
        const mask: u8 = @intCast((@as(u16, 1) << bpc_u4) - 1);
        const samples_per_row = std.math.mul(usize, @as(usize, columns), @as(usize, colors)) catch return error.InvalidParameters;
        const comps: usize = @intCast(colors);
        var r: usize = 0;
        while (r < out.len) {
            const row_len = @min(bytes_per_row, out.len - r);
            const row = out[r .. r + row_len];
            var s_idx: usize = comps;
            while (s_idx < samples_per_row) : (s_idx += 1) {
                const bit_pos = s_idx * bits_per_component;
                const byte_idx = bit_pos >> 3;
                if (byte_idx >= row.len) break;
                const shift: u3 = @intCast(8 - bits_per_component - (bit_pos & 7));

                const prev_bit_pos = (s_idx - comps) * bits_per_component;
                const prev_byte_idx = prev_bit_pos >> 3;
                const prev_shift: u3 = @intCast(8 - bits_per_component - (prev_bit_pos & 7));

                const cur_s = (row[byte_idx] >> shift) & mask;
                const prev_s = (row[prev_byte_idx] >> prev_shift) & mask;
                const next_s = (cur_s +% prev_s) & mask;
                row[byte_idx] = (row[byte_idx] & ~(mask << shift)) | (next_s << shift);
            }
            if (bytes_per_row >= out.len - r) break;
            r += bytes_per_row;
        }
        return out;
    }

    if (predictor >= 10 and predictor <= 15) {
        // PNG Predictors
        const stride = std.math.add(usize, bytes_per_row, 1) catch return error.InvalidParameters;
        const num_rows = data.len / stride;
        const out_len = std.math.mul(usize, num_rows, bytes_per_row) catch return error.InvalidParameters;
        var out = try allocator.alloc(u8, out_len);
        errdefer allocator.free(out);

        var prev_row: []const u8 = &.{};

        for (0..num_rows) |row_idx| {
            const in_offset = row_idx * stride;
            const filter_tag = data[in_offset];
            const in_row = data[in_offset + 1 .. in_offset + stride];
            const out_row = out[row_idx * bytes_per_row .. (row_idx + 1) * bytes_per_row];

            switch (filter_tag) {
                0 => {
                    // None
                    @memcpy(out_row, in_row);
                },
                1 => {
                    // Sub
                    for (0..bytes_per_row) |i| {
                        const left: u8 = if (i >= bpp) out_row[i - bpp] else 0;
                        out_row[i] = in_row[i] +% left;
                    }
                },
                2 => {
                    // Up
                    for (0..bytes_per_row) |i| {
                        const up: u8 = if (prev_row.len > 0) prev_row[i] else 0;
                        out_row[i] = in_row[i] +% up;
                    }
                },
                3 => {
                    // Average
                    for (0..bytes_per_row) |i| {
                        const left: u32 = if (i >= bpp) out_row[i - bpp] else 0;
                        const up: u32 = if (prev_row.len > 0) prev_row[i] else 0;
                        const avg: u8 = @truncate((left + up) / 2);
                        out_row[i] = in_row[i] +% avg;
                    }
                },
                4 => {
                    // Paeth
                    for (0..bytes_per_row) |i| {
                        const a: u8 = if (i >= bpp) out_row[i - bpp] else 0;
                        const b: u8 = if (prev_row.len > 0) prev_row[i] else 0;
                        const c: u8 = if (prev_row.len > 0 and i >= bpp) prev_row[i - bpp] else 0;
                        out_row[i] = in_row[i] +% paethPredictor(a, b, c);
                    }
                },
                else => return error.InvalidFilterType,
            }

            prev_row = out_row;
        }

        return out;
    }

    return error.InvalidPredictor;
}

test "png sub predictor" {
    // 1 row, 4 columns, 1 byte per component, Sub filter (tag 1)
    // raw values: 10, 20, 30, 40 -> differences: 10, 10, 10, 10
    const in_data = [_]u8{ 1, 10, 10, 10, 10 };
    const out = try decodePredictor(std.testing.allocator, &in_data, 12, 1, 8, 4);
    defer std.testing.allocator.free(out);

    try std.testing.expectEqualSlices(u8, &[_]u8{ 10, 20, 30, 40 }, out);
}

test "predictor rejects zero parameters and supports TIFF 2 across bpc" {
    const sample = [_]u8{ 1, 2, 3, 4 };
    try std.testing.expectError(error.InvalidParameters, decodePredictor(std.testing.allocator, &sample, 2, 0, 8, 4));
    try std.testing.expectError(error.InvalidParameters, decodePredictor(std.testing.allocator, &sample, 2, 1, 0, 4));
    try std.testing.expectError(error.InvalidParameters, decodePredictor(std.testing.allocator, &sample, 2, 1, 8, 0));
    try std.testing.expectError(error.InvalidParameters, decodePredictor(std.testing.allocator, &sample, 12, 0, 8, 4));
    try std.testing.expectError(error.UnsupportedBitsPerComponent, decodePredictor(std.testing.allocator, &sample, 2, 1, 3, 4));

    // TIFF Predictor 2 with 16-bit big-endian samples: [0x0100, +0x0002 = 0x0102]
    const tiff16 = [_]u8{ 0x01, 0x00, 0x00, 0x02 };
    const dec16 = try decodePredictor(std.testing.allocator, &tiff16, 2, 1, 16, 2);
    defer std.testing.allocator.free(dec16);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 0x01, 0x00, 0x01, 0x02 }, dec16);

    // TIFF Predictor 2 with 4-bit samples: nibbles [3, +2 = 5, +1 = 6, +12 = 2 (mod 16)]
    const tiff4 = [_]u8{ 0x32, 0x1C };
    const dec4 = try decodePredictor(std.testing.allocator, &tiff4, 2, 1, 4, 4);
    defer std.testing.allocator.free(dec4);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 0x35, 0x62 }, dec4);

    // Exact maxInt(u64) row_bits = 1722007169 * 5570645 * 1923 = 2^64 - 1:
    // previously panicked with SIGABRT on (row_bits_u64 + 7) / 8!
    const dec_huge = try decodePredictor(std.testing.allocator, &sample, 12, 1722007169, 5570645, 1923);
    defer std.testing.allocator.free(dec_huge);
    try std.testing.expectEqual(@as(usize, 0), dec_huge.len);
}
