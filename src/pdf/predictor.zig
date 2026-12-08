const std = @import("std");

pub const PredictorError = error{
    InvalidPredictor,
    InvalidRowLength,
    InvalidFilterType,
};

fn paethPredictor(a: i32, b: i32, c: i32) u8 {
    const p = a + b - c;
    const pa = @abs(p - a);
    const pb = @abs(p - b);
    const pc = @abs(p - c);
    if (pa <= pb and pa <= pc) return @intCast(a);
    if (pb <= pc) return @intCast(b);
    return @intCast(c);
}

/// Applies inverse predictor decoding on uncompressed stream data in-place or into a new buffer.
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

    const bpp = (colors * bits_per_component + 7) / 8;
    const bytes_per_row = (columns * colors * bits_per_component + 7) / 8;

    if (predictor == 2) {
        // TIFF Predictor 2 (Horizontal differencing)
        var out = try allocator.alloc(u8, data.len);
        @memcpy(out, data);
        var r: usize = 0;
        while (r < out.len) : (r += bytes_per_row) {
            const row_end = @min(r + bytes_per_row, out.len);
            var c = r + bpp;
            while (c < row_end) : (c += 1) {
                out[c] = out[c] +% out[c - bpp];
            }
        }
        return out;
    }

    if (predictor >= 10 and predictor <= 15) {
        // PNG Predictors
        const stride = bytes_per_row + 1; // 1 tag byte per row
        const num_rows = data.len / stride;
        var out = try allocator.alloc(u8, num_rows * bytes_per_row);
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
                        const a: i32 = if (i >= bpp) out_row[i - bpp] else 0;
                        const b: i32 = if (prev_row.len > 0) prev_row[i] else 0;
                        const c: i32 = if (prev_row.len > 0 and i >= bpp) prev_row[i - bpp] else 0;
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
