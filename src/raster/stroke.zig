const std = @import("std");
const geom = @import("geom.zig");
const Point = geom.Point;
const curve = @import("curve.zig");
const Segment = curve.Segment;

pub const LineCap = enum(u8) {
    butt = 0,
    round = 1,
    square = 2,
};

pub const LineJoin = enum(u8) {
    miter = 0,
    round = 1,
    bevel = 2,
};

pub const Stroker = struct {
    pub fn strokeSegments(
        input_segments: []const Segment,
        width: f64,
        cap: LineCap,
        join: LineJoin,
        miter_limit: f64,
        out_segments: *std.ArrayList(Segment),
        allocator: std.mem.Allocator,
    ) !void {
        if (input_segments.len == 0 or width <= 0.0) return;

        const hw = width * 0.5;

        // Precompute normals and unit vectors for valid segments
        const SegmentInfo = struct {
            p0: Point,
            p1: Point,
            ux: f64,
            uy: f64,
            nx: f64,
            ny: f64,
            len: f64,
        };

        var valid_segs: std.ArrayList(SegmentInfo) = .empty;
        defer valid_segs.deinit(allocator);

        for (input_segments) |seg| {
            const dx = seg.p1.x - seg.p0.x;
            const dy = seg.p1.y - seg.p0.y;
            const len = @sqrt(dx * dx + dy * dy);
            if (len < 1e-8) continue;

            const ux = dx / len;
            const uy = dy / len;
            const nx = -uy * hw;
            const ny = ux * hw;

            try valid_segs.append(allocator, .{
                .p0 = seg.p0,
                .p1 = seg.p1,
                .ux = ux,
                .uy = uy,
                .nx = nx,
                .ny = ny,
                .len = len,
            });
        }

        if (valid_segs.items.len == 0) return;

        for (valid_segs.items, 0..) |info, i| {
            // Apply line caps at start/end if not connected
            const prev_connected = (i > 0 and info.p0.distance(valid_segs.items[i - 1].p1) < 1e-4);
            const next_connected = (i + 1 < valid_segs.items.len and info.p1.distance(valid_segs.items[i + 1].p0) < 1e-4);

            var start_p0 = info.p0;
            var end_p1 = info.p1;

            if (!prev_connected and cap == .square) {
                start_p0 = Point.init(info.p0.x - info.ux * hw, info.p0.y - info.uy * hw);
            }
            if (!next_connected and cap == .square) {
                end_p1 = Point.init(info.p1.x + info.ux * hw, info.p1.y + info.uy * hw);
            }

            // Main segment rectangle: v0 -> v1 -> v2 -> v3 -> v0
            const v0 = Point.init(start_p0.x + info.nx, start_p0.y + info.ny);
            const v1 = Point.init(end_p1.x + info.nx, end_p1.y + info.ny);
            const v2 = Point.init(end_p1.x - info.nx, end_p1.y - info.ny);
            const v3 = Point.init(start_p0.x - info.nx, start_p0.y - info.ny);

            try out_segments.append(allocator, Segment.init(v0, v1));
            try out_segments.append(allocator, Segment.init(v1, v2));
            try out_segments.append(allocator, Segment.init(v2, v3));
            try out_segments.append(allocator, Segment.init(v3, v0));

            // Round caps
            if (!prev_connected and cap == .round) {
                try addRoundCap(info.p0, -info.ux, -info.uy, hw, out_segments, allocator);
            }
            if (!next_connected and cap == .round) {
                try addRoundCap(info.p1, info.ux, info.uy, hw, out_segments, allocator);
            }

            // Line joins between consecutive segments
            if (next_connected) {
                const next_info = valid_segs.items[i + 1];
                const p = info.p1;

                const cross = info.ux * next_info.uy - info.uy * next_info.ux;
                if (@abs(cross) > 1e-6) {
                    if (cross > 0.0) {
                        // Turn to the left: outer side is negative normal
                        const a = Point.init(p.x - info.nx, p.y - info.ny);
                        const b = Point.init(p.x - next_info.nx, p.y - next_info.ny);

                        if (join == .bevel) {
                            try out_segments.append(allocator, Segment.init(p, a));
                            try out_segments.append(allocator, Segment.init(a, b));
                            try out_segments.append(allocator, Segment.init(b, p));
                        } else if (join == .miter) {
                            try addMiterOrBevel(p, a, b, -info.nx, -info.ny, -next_info.nx, -next_info.ny, hw, miter_limit, out_segments, allocator);
                        } else if (join == .round) {
                            try addRoundJoin(p, a, b, out_segments, allocator);
                        }
                    } else {
                        // Turn to the right: outer side is positive normal
                        const a = Point.init(p.x + info.nx, p.y + info.ny);
                        const b = Point.init(p.x + next_info.nx, p.y + next_info.ny);

                        if (join == .bevel) {
                            try out_segments.append(allocator, Segment.init(p, a));
                            try out_segments.append(allocator, Segment.init(a, b));
                            try out_segments.append(allocator, Segment.init(b, p));
                        } else if (join == .miter) {
                            try addMiterOrBevel(p, a, b, info.nx, info.ny, next_info.nx, next_info.ny, hw, miter_limit, out_segments, allocator);
                        } else if (join == .round) {
                            try addRoundJoin(p, a, b, out_segments, allocator);
                        }
                    }
                }
            }
        }
    }

    fn addMiterOrBevel(
        p: Point,
        a: Point,
        b: Point,
        n1x: f64,
        n1y: f64,
        n2x: f64,
        n2y: f64,
        hw: f64,
        miter_limit: f64,
        out: *std.ArrayList(Segment),
        allocator: std.mem.Allocator,
    ) !void {
        const dot = (n1x * n2x + n1y * n2y) / (hw * hw);
        if (dot > -0.999) {
            const factor = 2.0 / (1.0 + dot);
            const miter_ratio = @sqrt(factor);
            if (miter_ratio <= miter_limit) {
                const mx = (n1x + n2x) * (factor * 0.5);
                const my = (n1y + n2y) * (factor * 0.5);
                const m_pt = Point.init(p.x + mx, p.y + my);

                try out_segments_triangle(p, a, m_pt, out, allocator);
                try out_segments_triangle(p, m_pt, b, out, allocator);
                return;
            }
        }

        // Fall back to bevel join if miter exceeds limit or angle is too sharp
        try out_segments_triangle(p, a, b, out, allocator);
    }

    fn addRoundJoin(
        p: Point,
        a: Point,
        b: Point,
        out: *std.ArrayList(Segment),
        allocator: std.mem.Allocator,
    ) !void {
        const radius = p.distance(a);
        if (radius < 1e-6) {
            try out_segments_triangle(p, a, b, out, allocator);
            return;
        }

        const angle_a = std.math.atan2(a.y - p.y, a.x - p.x);
        const angle_b = std.math.atan2(b.y - p.y, b.x - p.x);

        var diff = angle_b - angle_a;
        while (diff > std.math.pi) diff -= 2.0 * std.math.pi;
        while (diff < -std.math.pi) diff += 2.0 * std.math.pi;

        const steps = @max(6, @min(32, @as(usize, @intFromFloat(@abs(diff) * radius * 0.5))));
        var prev_pt = a;
        for (1..steps) |k| {
            const t = @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(steps));
            const ang = angle_a + diff * t;
            const cur_pt = Point.init(p.x + @cos(ang) * radius, p.y + @sin(ang) * radius);
            try out_segments_triangle(p, prev_pt, cur_pt, out, allocator);
            prev_pt = cur_pt;
        }
        try out_segments_triangle(p, prev_pt, b, out, allocator);
    }

    fn addRoundCap(
        p: Point,
        dir_x: f64,
        dir_y: f64,
        hw: f64,
        out: *std.ArrayList(Segment),
        allocator: std.mem.Allocator,
    ) !void {
        const perp_x = -dir_y * hw;
        const perp_y = dir_x * hw;

        // Smooth semi-circle circular arc fan
        const steps = @max(8, @min(32, @as(usize, @intFromFloat(hw * 2.0))));
        var prev_pt = Point.init(p.x - perp_x, p.y - perp_y);

        for (1..steps + 1) |k| {
            const frac = @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(steps));
            const theta = frac * std.math.pi;
            const c = -@cos(theta);
            const s = @sin(theta);
            const cur_pt = Point.init(
                p.x + perp_x * c + dir_x * hw * s,
                p.y + perp_y * c + dir_y * hw * s,
            );
            try out_segments_triangle(p, prev_pt, cur_pt, out, allocator);
            prev_pt = cur_pt;
        }
    }

    inline fn out_segments_triangle(
        p0: Point,
        p1: Point,
        p2: Point,
        out: *std.ArrayList(Segment),
        allocator: std.mem.Allocator,
    ) !void {
        try out.append(allocator, Segment.init(p0, p1));
        try out.append(allocator, Segment.init(p1, p2));
        try out.append(allocator, Segment.init(p2, p0));
    }
};

test "stroke basic segment" {
    const s = Segment.init(Point.init(0, 0), Point.init(100, 0));
    var out: std.ArrayList(Segment) = .empty;
    defer out.deinit(std.testing.allocator);

    try Stroker.strokeSegments(&.{s}, 10.0, .butt, .miter, 10.0, &out, std.testing.allocator);
    try std.testing.expect(out.items.len >= 4);
}
