const std = @import("std");
const geom = @import("../raster/geom.zig");
const Point = geom.Point;
const curve = @import("../raster/curve.zig");
const Segment = curve.Segment;
const CurveFlattener = curve.CurveFlattener;
const standard_glyphs = @import("standard_glyphs.zig");
const GlyphOutline = standard_glyphs.GlyphOutline;

inline fn readU16(b: []const u8, off: usize) u16 {
    return (@as(u16, b[off]) << 8) | @as(u16, b[off + 1]);
}

inline fn readI16(b: []const u8, off: usize) i16 {
    return @bitCast(readU16(b, off));
}

inline fn readU32(b: []const u8, off: usize) u32 {
    return (@as(u32, b[off]) << 24) | (@as(u32, b[off + 1]) << 16) | (@as(u32, b[off + 2]) << 8) | @as(u32, b[off + 3]);
}

pub const TrueTypeFont = struct {
    data: []const u8,
    loca_offset: u32 = 0,
    glyf_offset: u32 = 0,
    head_offset: u32 = 0,
    cmap_offset: u32 = 0,
    hmtx_offset: u32 = 0,
    hhea_offset: u32 = 0,
    is_loca_long: bool = false,
    units_per_em: f64 = 1000.0,
    num_h_metrics: u16 = 0,

    pub fn init(data: []const u8) ?TrueTypeFont {
        if (data.len < 12) return null;

        var font = TrueTypeFont{ .data = data };
        const num_tables = readU16(data, 4);
        if (12 + @as(usize, num_tables) * 16 > data.len) return null;

        for (0..num_tables) |i| {
            const entry_offset = 12 + i * 16;
            const tag = readU32(data, entry_offset);
            const offset = readU32(data, entry_offset + 8);

            switch (tag) {
                // "head" = 0x68656164
                0x68656164 => font.head_offset = offset,
                // "loca" = 0x6c6f6361
                0x6c6f6361 => font.loca_offset = offset,
                // "glyf" = 0x676c7966
                0x676c7966 => font.glyf_offset = offset,
                // "cmap" = 0x636d6170
                0x636d6170 => font.cmap_offset = offset,
                // "hmtx" = 0x686d7478
                0x686d7478 => font.hmtx_offset = offset,
                // "hhea" = 0x68686561
                0x68686561 => font.hhea_offset = offset,
                else => {},
            }
        }

        if (font.head_offset != 0 and font.head_offset + 52 <= data.len) {
            const index_to_loc_format = readI16(data, font.head_offset + 50);
            font.is_loca_long = (index_to_loc_format == 1);
            const upem = readU16(data, font.head_offset + 18);
            if (upem > 0) {
                font.units_per_em = @floatFromInt(upem);
            }
        }

        if (font.hhea_offset != 0 and font.hhea_offset + 36 <= data.len) {
            font.num_h_metrics = readU16(data, font.hhea_offset + 34);
        }

        return font;
    }

    pub fn getAdvanceWidth(self: *const TrueTypeFont, glyph_id: u16) f64 {
        if (self.hmtx_offset != 0 and self.num_h_metrics > 0) {
            const metric_idx = if (glyph_id < self.num_h_metrics) glyph_id else self.num_h_metrics - 1;
            const off = self.hmtx_offset + @as(usize, metric_idx) * 4;
            if (off + 2 <= self.data.len) {
                return @floatFromInt(readU16(self.data, off));
            }
        }
        return self.units_per_em * 0.6;
    }

    pub fn getGlyphForIndex(self: *const TrueTypeFont, glyph_index: u16, allocator: std.mem.Allocator) !GlyphOutline {
        const adv = self.getAdvanceWidth(glyph_index);
        if (self.glyf_offset == 0 or self.loca_offset == 0) {
            return GlyphOutline{ .advance = adv, .segments = &.{} };
        }

        const glyph_offset = self.getGlyphOffset(glyph_index) orelse {
            return GlyphOutline{ .advance = adv, .segments = &.{} };
        };

        return self.parseGlyphWithDepth(glyph_offset, adv, 0, allocator) catch {
            return GlyphOutline{ .advance = adv, .segments = &.{} };
        };
    }

    pub fn getGlyphForChar(self: *const TrueTypeFont, ch: u8, allocator: std.mem.Allocator) !GlyphOutline {
        if (self.glyf_offset == 0 or self.loca_offset == 0) {
            return standard_glyphs.StandardFont.getGlyph(ch, allocator);
        }

        const glyph_index = self.mapCharToGlyph(ch) orelse {
            return standard_glyphs.StandardFont.getGlyph(ch, allocator);
        };

        const adv = self.getAdvanceWidth(glyph_index);
        const glyph_offset = self.getGlyphOffset(glyph_index) orelse {
            if (ch == ' ' or ch <= 32) {
                return GlyphOutline{ .advance = adv, .segments = &.{} };
            }
            return standard_glyphs.StandardFont.getGlyph(ch, allocator);
        };

        return self.parseGlyphWithDepth(glyph_offset, adv, 0, allocator) catch {
            return standard_glyphs.StandardFont.getGlyph(ch, allocator);
        };
    }

    pub fn mapCharToGlyph(self: *const TrueTypeFont, ch: u32) ?u16 {
        if (self.cmap_offset == 0 or self.cmap_offset + 4 > self.data.len) return null;
        const num_subtables = readU16(self.data, self.cmap_offset + 2);

        for (0..num_subtables) |i| {
            const sub_off = self.cmap_offset + 4 + i * 8;
            if (sub_off + 8 > self.data.len) break;
            const offset = self.cmap_offset + readU32(self.data, sub_off + 4);
            if (offset + 6 > self.data.len) continue;

            const format = readU16(self.data, offset);
            if (format == 0 and ch < 256) {
                if (offset + 6 + 256 <= self.data.len) {
                    return self.data[offset + 6 + ch];
                }
            } else if (format == 4 and ch <= 0xFFFF) {
                if (offset + 14 > self.data.len) continue;
                const seg_count_x2 = readU16(self.data, offset + 6);
                const seg_count = seg_count_x2 / 2;
                const end_code_off = offset + 14;
                const start_code_off = end_code_off + seg_count_x2 + 2;
                const id_delta_off = start_code_off + seg_count_x2;
                const id_range_off = id_delta_off + seg_count_x2;

                if (id_range_off + seg_count_x2 > self.data.len) continue;

                for (0..seg_count) |s| {
                    const end_c = readU16(self.data, end_code_off + s * 2);
                    const start_c = readU16(self.data, start_code_off + s * 2);
                    if (ch >= start_c and ch <= end_c) {
                        const delta = readI16(self.data, id_delta_off + s * 2);
                        const ro_pos = id_range_off + s * 2;
                        const ro = readU16(self.data, ro_pos);
                        if (ro == 0) {
                            return @truncate(@as(u32, @intCast(@as(i32, @intCast(ch)) + delta)) & 0xFFFF);
                        } else {
                            const glyph_pos = ro_pos + ro + @as(usize, @intCast(ch - start_c)) * 2;
                            if (glyph_pos + 2 <= self.data.len) {
                                const gval = readU16(self.data, glyph_pos);
                                if (gval != 0) {
                                    return @truncate(@as(u32, @intCast(@as(i32, gval) + delta)) & 0xFFFF);
                                }
                            }
                            return null;
                        }
                    }
                }
            } else if (format == 12) {
                if (offset + 16 > self.data.len) continue;
                const n_groups = readU32(self.data, offset + 12);
                for (0..n_groups) |g| {
                    const grp_off = offset + 16 + g * 12;
                    if (grp_off + 12 > self.data.len) break;
                    const start_c = readU32(self.data, grp_off);
                    const end_c = readU32(self.data, grp_off + 4);
                    const start_gid = readU32(self.data, grp_off + 8);
                    if (ch >= start_c and ch <= end_c) {
                        return @truncate((start_gid + (ch - start_c)) & 0xFFFF);
                    }
                }
            }
        }
        return null;
    }

    pub fn getGlyphOffset(self: *const TrueTypeFont, glyph_id: u16) ?usize {
        if (self.is_loca_long) {
            const off = self.loca_offset + @as(usize, glyph_id) * 4;
            if (off + 8 > self.data.len) return null;
            const start = readU32(self.data, off);
            const end = readU32(self.data, off + 4);
            if (start == end) return null;
            return self.glyf_offset + start;
        } else {
            const off = self.loca_offset + @as(usize, glyph_id) * 2;
            if (off + 4 > self.data.len) return null;
            const start = @as(usize, readU16(self.data, off)) * 2;
            const end = @as(usize, readU16(self.data, off + 2)) * 2;
            if (start == end) return null;
            return self.glyf_offset + start;
        }
    }

    fn parseGlyphWithDepth(
        self: *const TrueTypeFont,
        offset: usize,
        adv: f64,
        depth: usize,
        allocator: std.mem.Allocator,
    ) !GlyphOutline {
        if (offset + 10 > self.data.len) return error.OutOfBounds;
        const num_contours = readI16(self.data, offset);
        if (num_contours == 0) return GlyphOutline{ .advance = adv, .segments = &.{} };

        if (num_contours < 0) {
            // Composite glyph recursion
            if (depth >= 8) return GlyphOutline{ .advance = adv, .segments = &.{} };
            var cur = offset + 10;
            var comp_segs: std.ArrayList(Segment) = .empty;
            errdefer comp_segs.deinit(allocator);

            while (cur + 4 <= self.data.len) {
                const flags = readU16(self.data, cur);
                const comp_gid = readU16(self.data, cur + 2);
                cur += 4;

                var arg1: i16 = 0;
                var arg2: i16 = 0;
                if ((flags & 0x0001) != 0) { // ARG_1_AND_2_ARE_WORDS
                    if (cur + 4 > self.data.len) break;
                    arg1 = readI16(self.data, cur);
                    arg2 = readI16(self.data, cur + 2);
                    cur += 4;
                } else {
                    if (cur + 2 > self.data.len) break;
                    arg1 = @as(i16, @as(i8, @bitCast(self.data[cur])));
                    arg2 = @as(i16, @as(i8, @bitCast(self.data[cur + 1])));
                    cur += 2;
                }

                var a: f64 = 1.0;
                var b: f64 = 0.0;
                var c: f64 = 0.0;
                var d: f64 = 1.0;

                if ((flags & 0x0008) != 0) { // WE_HAVE_A_SCALE
                    if (cur + 2 > self.data.len) break;
                    const s = @as(f64, @floatFromInt(readI16(self.data, cur))) / 16384.0;
                    cur += 2;
                    a = s;
                    d = s;
                } else if ((flags & 0x0040) != 0) { // WE_HAVE_AN_X_AND_Y_SCALE
                    if (cur + 4 > self.data.len) break;
                    a = @as(f64, @floatFromInt(readI16(self.data, cur))) / 16384.0;
                    d = @as(f64, @floatFromInt(readI16(self.data, cur + 2))) / 16384.0;
                    cur += 4;
                } else if ((flags & 0x0080) != 0) { // WE_HAVE_A_TWO_BY_TWO
                    if (cur + 8 > self.data.len) break;
                    a = @as(f64, @floatFromInt(readI16(self.data, cur))) / 16384.0;
                    b = @as(f64, @floatFromInt(readI16(self.data, cur + 2))) / 16384.0;
                    c = @as(f64, @floatFromInt(readI16(self.data, cur + 4))) / 16384.0;
                    d = @as(f64, @floatFromInt(readI16(self.data, cur + 6))) / 16384.0;
                    cur += 8;
                }

                const dx: f64 = @floatFromInt(arg1);
                const dy: f64 = @floatFromInt(arg2);

                if (self.getGlyphOffset(comp_gid)) |sub_off| {
                    const sub = try self.parseGlyphWithDepth(sub_off, 0.0, depth + 1, allocator);
                    defer allocator.free(sub.segments);

                    for (sub.segments) |seg| {
                        const p0 = Point.init(a * seg.p0.x + c * seg.p0.y + dx, b * seg.p0.x + d * seg.p0.y + dy);
                        const p1 = Point.init(a * seg.p1.x + c * seg.p1.y + dx, b * seg.p1.x + d * seg.p1.y + dy);
                        try comp_segs.append(allocator, Segment.init(p0, p1));
                    }
                }

                if ((flags & 0x0020) == 0) break; // MORE_COMPONENTS == 0
            }

            return GlyphOutline{
                .advance = adv,
                .segments = try comp_segs.toOwnedSlice(allocator),
            };
        }

        const n_contours: usize = @intCast(num_contours);
        var cur = offset + 10;
        if (cur + n_contours * 2 > self.data.len) return error.OutOfBounds;

        var end_pts: std.ArrayList(usize) = .empty;
        defer end_pts.deinit(allocator);

        for (0..n_contours) |_| {
            const ep = readU16(self.data, cur);
            try end_pts.append(allocator, ep);
            cur += 2;
        }

        const total_points = end_pts.items[n_contours - 1] + 1;
        if (cur + 2 > self.data.len) return error.OutOfBounds;
        const instruction_len = readU16(self.data, cur);
        cur += 2 + instruction_len;

        // Read flags
        var flags: std.ArrayList(u8) = .empty;
        defer flags.deinit(allocator);

        while (flags.items.len < total_points) {
            if (cur >= self.data.len) return error.OutOfBounds;
            const f = self.data[cur];
            cur += 1;
            try flags.append(allocator, f);
            if ((f & 0x08) != 0) {
                if (cur >= self.data.len) return error.OutOfBounds;
                const repeat = self.data[cur];
                cur += 1;
                for (0..repeat) |_| {
                    try flags.append(allocator, f);
                }
            }
        }

        // Read coordinates
        var xs: std.ArrayList(i16) = .empty;
        defer xs.deinit(allocator);
        var cur_x: i16 = 0;

        for (flags.items) |f| {
            if ((f & 0x02) != 0) {
                if (cur >= self.data.len) return error.OutOfBounds;
                const b = self.data[cur];
                cur += 1;
                const dx: i16 = if ((f & 0x10) != 0) @as(i16, b) else -@as(i16, b);
                cur_x += dx;
            } else if ((f & 0x10) == 0) {
                if (cur + 2 > self.data.len) return error.OutOfBounds;
                const dx = readI16(self.data, cur);
                cur += 2;
                cur_x += dx;
            }
            try xs.append(allocator, cur_x);
        }

        var ys: std.ArrayList(i16) = .empty;
        defer ys.deinit(allocator);
        var cur_y: i16 = 0;

        for (flags.items) |f| {
            if ((f & 0x04) != 0) {
                if (cur >= self.data.len) return error.OutOfBounds;
                const b = self.data[cur];
                cur += 1;
                const dy: i16 = if ((f & 0x20) != 0) @as(i16, b) else -@as(i16, b);
                cur_y += dy;
            } else if ((f & 0x20) == 0) {
                if (cur + 2 > self.data.len) return error.OutOfBounds;
                const dy = readI16(self.data, cur);
                cur += 2;
                cur_y += dy;
            }
            try ys.append(allocator, cur_y);
        }

        // Convert contours into segments
        var segs: std.ArrayList(Segment) = .empty;
        errdefer segs.deinit(allocator);

        var start_pt: usize = 0;
        for (end_pts.items) |end_pt| {
            const count = end_pt - start_pt + 1;
            if (count < 2) {
                start_pt = end_pt + 1;
                continue;
            }

            const first_on_curve = (flags.items[start_pt] & 0x01) != 0;
            const last_on_curve = (flags.items[end_pt] & 0x01) != 0;

            const p_first = Point.init(@floatFromInt(xs.items[start_pt]), @floatFromInt(ys.items[start_pt]));
            const p_last = Point.init(@floatFromInt(xs.items[end_pt]), @floatFromInt(ys.items[end_pt]));

            var start_idx: usize = 0;
            var curr_p: Point = undefined;

            if (first_on_curve) {
                curr_p = p_first;
                start_idx = 1;
            } else if (last_on_curve) {
                curr_p = p_last;
                start_idx = 0;
            } else {
                // Both first and last are off-curve: implied on-curve midpoint
                curr_p = Point.init((p_first.x + p_last.x) * 0.5, (p_first.y + p_last.y) * 0.5);
                start_idx = 0;
            }

            const initial_p = curr_p;
            var i: usize = start_idx;
            const end_idx = count;

            while (i < end_idx) {
                const cur_pt_idx = start_pt + (i % count);
                const cur_p = Point.init(@floatFromInt(xs.items[cur_pt_idx]), @floatFromInt(ys.items[cur_pt_idx]));
                const cur_on_curve = (flags.items[cur_pt_idx] & 0x01) != 0;

                if (cur_on_curve) {
                    try segs.append(allocator, Segment.init(curr_p, cur_p));
                    curr_p = cur_p;
                    i += 1;
                } else {
                    // cur_p is an off-curve control point
                    const next_i = (i + 1) % count;
                    const next_pt_idx = start_pt + next_i;
                    const next_p = Point.init(@floatFromInt(xs.items[next_pt_idx]), @floatFromInt(ys.items[next_pt_idx]));
                    const next_on_curve = (flags.items[next_pt_idx] & 0x01) != 0;

                    var target_p: Point = undefined;
                    if (next_on_curve) {
                        target_p = next_p;
                        i += 2;
                    } else {
                        // Two consecutive off-curve points: implied midpoint
                        target_p = Point.init((cur_p.x + next_p.x) * 0.5, (cur_p.y + next_p.y) * 0.5);
                        i += 1;
                    }

                    try CurveFlattener.flattenQuadratic(curr_p, cur_p, target_p, 2.0, &segs, allocator);
                    curr_p = target_p;
                }
            }

            // Close the contour back to initial_p
            if (curr_p.distance(initial_p) > 1e-4) {
                try segs.append(allocator, Segment.init(curr_p, initial_p));
            }

            start_pt = end_pt + 1;
        }

        return GlyphOutline{
            .advance = adv,
            .segments = try segs.toOwnedSlice(allocator),
        };
    }
};

test "truetype table parser" {
    const fake_ttf = [_]u8{0} ** 64;
    const font = TrueTypeFont.init(&fake_ttf);
    try std.testing.expect(font != null);
}

test "truetype cmap format 4 idRangeOffset" {
    // Construct a synthetic TrueType font buffer with cmap format 4 and idRangeOffset
    var buf: [512]u8 = [_]u8{0} ** 512;
    // 1 table: cmap
    buf[4] = 0; buf[5] = 1; // numTables = 1
    // Table entry: tag "cmap" = 0x636d6170
    buf[12] = 'c'; buf[13] = 'm'; buf[14] = 'a'; buf[15] = 'p';
    // offset = 32
    buf[20] = 0; buf[21] = 0; buf[22] = 0; buf[23] = 32;

    // cmap table header at offset 32: version = 0, numSubtables = 1
    buf[34] = 0; buf[35] = 1;
    // subtable header at 32 + 4 = 36: plat=3, enc=1, offset=12 (relative to cmap start 32 => 44)
    buf[36] = 0; buf[37] = 3; buf[38] = 0; buf[39] = 1;
    buf[40] = 0; buf[41] = 0; buf[42] = 0; buf[43] = 12;

    // Subtable at 44: format 4
    buf[44] = 0; buf[45] = 4; // format 4
    buf[46] = 0; buf[47] = 100; // length
    // segCountX2 = 4 (2 segments: seg 0: 'A'..'A', seg 1: 0xFFFF..0xFFFF)
    buf[50] = 0; buf[51] = 4;

    // endCode at 44 + 14 = 58: seg 0 end = 'A' (65), seg 1 end = 0xFFFF
    buf[58] = 0; buf[59] = 65;
    buf[60] = 0xFF; buf[61] = 0xFF;
    // reservedPad at 62: 0, 0
    // startCode at 64: seg 0 start = 'A' (65), seg 1 start = 0xFFFF
    buf[64] = 0; buf[65] = 65;
    buf[66] = 0xFF; buf[67] = 0xFF;
    // idDelta at 68: seg 0 delta = 10, seg 1 delta = 1
    buf[68] = 0; buf[69] = 10;
    buf[70] = 0; buf[71] = 1;
    // idRangeOffset at 72: seg 0 ro = 4 (points to 72 + 4 = 76), seg 1 ro = 0
    buf[72] = 0; buf[73] = 4;
    buf[74] = 0; buf[75] = 0;
    // glyphIdArray at 76: glyph_val for 'A' = 42
    buf[76] = 0; buf[77] = 42;

    const font = TrueTypeFont.init(&buf).?;
    const gid = font.mapCharToGlyph('A');
    try std.testing.expect(gid != null);
    // (glyph_val 42 + delta 10) = 52
    try std.testing.expectEqual(@as(u16, 52), gid.?);

    // Unmapped character returns null
    try std.testing.expect(font.mapCharToGlyph('B') == null);
}

test "truetype advance width metrics" {
    var buf: [256]u8 = [_]u8{0} ** 256;
    buf[4] = 0; buf[5] = 2; // numTables = 2
    // table 0: "hhea" = 0x68686561 at offset 64
    buf[12] = 'h'; buf[13] = 'h'; buf[14] = 'e'; buf[15] = 'a';
    buf[23] = 64;
    // table 1: "hmtx" = 0x686d7478 at offset 128
    buf[28] = 'h'; buf[29] = 'm'; buf[30] = 't'; buf[31] = 'x';
    buf[39] = 128;

    // hhea at 64: offset 34 is numberOfHMetrics = 2
    buf[64 + 34] = 0; buf[64 + 35] = 2;

    // hmtx at 128:
    // gid 0: advance = 500
    buf[128] = 0x01; buf[129] = 0xF4;
    // gid 1: advance = 750
    buf[132] = 0x02; buf[133] = 0xEE;

    const font = TrueTypeFont.init(&buf).?;
    try std.testing.expectEqual(@as(f64, 500.0), font.getAdvanceWidth(0));
    try std.testing.expectEqual(@as(f64, 750.0), font.getAdvanceWidth(1));
    // gid >= numberOfHMetrics uses last entry (gid 1: 750.0)
    try std.testing.expectEqual(@as(f64, 750.0), font.getAdvanceWidth(5));
}


