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
    const SegmentInfo = struct {
        p0: Point,
        p1: Point,
        ux: f64,
        uy: f64,
        nx: f64,
        ny: f64,
        len: f64,
    };

    /// Splits path segments into visible dash runs per PDF 1.7 §8.4.3.6.
    pub fn dashSegments(
        input_segments: []const Segment,
        dash_array: []const f64,
        dash_phase: f64,
        connect_tol: f64,
        out_segments: *std.ArrayList(Segment),
        allocator: std.mem.Allocator,
    ) !void {
        if (input_segments.len == 0) return;
        if (dash_array.len == 0) {
            try out_segments.appendSlice(allocator, input_segments);
            return;
        }

        var sum: f64 = 0.0;
        for (dash_array) |v| {
            if (!std.math.isFinite(v) or v < 0.0) {
                try out_segments.appendSlice(allocator, input_segments);
                return;
            }
            sum += v;
        }
        if (sum <= 1e-6) {
            try out_segments.appendSlice(allocator, input_segments);
            return;
        }

        const pat_len = if ((dash_array.len & 1) == 1) dash_array.len * 2 else dash_array.len;
        const period = if ((dash_array.len & 1) == 1) sum * 2.0 else sum;
        if (!std.math.isFinite(period) or period <= 1e-6 or !std.math.isFinite(dash_phase)) {
            try out_segments.appendSlice(allocator, input_segments);
            return;
        }

        var start_phase = @mod(dash_phase, period);
        if (!std.math.isFinite(start_phase)) {
            try out_segments.appendSlice(allocator, input_segments);
            return;
        }
        if (start_phase < 0.0) start_phase += period;

        var init_idx: usize = 0;
        var init_rem: f64 = dash_array[0];
        var init_on: bool = true;
        {
            var adv = start_phase;
            var guard: usize = 0;
            while (adv > 0.0 and guard < pat_len * 2) : (guard += 1) {
                const seg_d = dash_array[init_idx % dash_array.len];
                if (adv < seg_d) {
                    init_rem = seg_d - adv;
                    break;
                }
                adv -= seg_d;
                init_idx = (init_idx + 1) % pat_len;
                init_on = !init_on;
                init_rem = dash_array[init_idx % dash_array.len];
            }
        }

        var cur_idx = init_idx;
        var cur_rem = init_rem;
        var cur_on = init_on;
        var emitted_in_subpath: usize = 0;
        const MAX_DASH_SEGS_PER_SUBPATH: usize = 16384;

        for (input_segments, 0..) |seg, i| {
            if (!std.math.isFinite(seg.p0.x) or !std.math.isFinite(seg.p0.y) or
                !std.math.isFinite(seg.p1.x) or !std.math.isFinite(seg.p1.y))
            {
                continue;
            }
            // Reset dash pattern at the beginning of each new subpath
            if (i > 0 and seg.p0.distance(input_segments[i - 1].p1) >= connect_tol) {
                cur_idx = init_idx;
                cur_rem = init_rem;
                cur_on = init_on;
                emitted_in_subpath = 0;
            }

            const dx = seg.p1.x - seg.p0.x;
            const dy = seg.p1.y - seg.p0.y;
            const len = @sqrt(dx * dx + dy * dy);
            if (!std.math.isFinite(len)) continue;
            if (len < 1e-8) {
                if (cur_on) try out_segments.append(allocator, seg);
                continue;
            }

            const ux = dx / len;
            const uy = dy / len;
            var walked: f64 = 0.0;

            while (walked < len - 1e-9) {
                if (emitted_in_subpath >= MAX_DASH_SEGS_PER_SUBPATH) {
                    if (cur_on) {
                        const p_start = Point.init(seg.p0.x + ux * walked, seg.p0.y + uy * walked);
                        try out_segments.append(allocator, Segment.init(p_start, seg.p1));
                    }
                    break;
                }

                if (cur_rem <= 1e-9) {
                    // Emit zero-length dash dot when dash length is explicitly 0 and on
                    if (cur_on) {
                        const p_dot = Point.init(seg.p0.x + ux * walked, seg.p0.y + uy * walked);
                        try out_segments.append(allocator, Segment.init(p_dot, p_dot));
                        emitted_in_subpath += 1;
                    }
                    cur_idx = (cur_idx + 1) % pat_len;
                    cur_on = !cur_on;
                    cur_rem = dash_array[cur_idx % dash_array.len];
                    continue;
                }

                const step = @min(len - walked, cur_rem);
                if (cur_on) {
                    const p_a = Point.init(seg.p0.x + ux * walked, seg.p0.y + uy * walked);
                    const p_b = Point.init(seg.p0.x + ux * (walked + step), seg.p0.y + uy * (walked + step));
                    try out_segments.append(allocator, Segment.init(p_a, p_b));
                    emitted_in_subpath += 1;
                }
                walked += step;
                cur_rem -= step;

                if (cur_rem <= 1e-9) {
                    cur_idx = (cur_idx + 1) % pat_len;
                    cur_on = !cur_on;
                    cur_rem = dash_array[cur_idx % dash_array.len];
                }
            }
        }
    }

    pub fn strokeSegments(
        input_segments: []const Segment,
        width: f64,
        cap: LineCap,
        join: LineJoin,
        miter_limit: f64,
        out_segments: *std.ArrayList(Segment),
        allocator: std.mem.Allocator,
    ) !void {
        return strokeSegmentsScaled(input_segments, width, cap, join, miter_limit, 1e-4, 1.0, out_segments, allocator);
    }

    pub fn strokeSegmentsScaled(
        input_segments: []const Segment,
        width: f64,
        cap: LineCap,
        join: LineJoin,
        miter_limit: f64,
        connect_tol: f64,
        arc_scale: f64,
        out_segments: *std.ArrayList(Segment),
        allocator: std.mem.Allocator,
    ) !void {
        if (input_segments.len == 0 or width <= 0.0 or !std.math.isFinite(width)) return;

        const hw = width * 0.5;
        const safe_arc_scale = if (std.math.isFinite(arc_scale) and arc_scale > 0.0) arc_scale else 1.0;
        const safe_miter_limit = if (std.math.isFinite(miter_limit) and miter_limit >= 1.0) miter_limit else 1.0;

        // Stack fast-path for typical short paths (<= 16 segments) to eliminate heap traffic
        var stack_buf: [16]SegmentInfo = undefined;
        var heap_segs: std.ArrayList(SegmentInfo) = .empty;
        defer heap_segs.deinit(allocator);
        var valid_count: usize = 0;
        const use_heap = input_segments.len > stack_buf.len;
        if (use_heap) {
            try heap_segs.ensureTotalCapacity(allocator, input_segments.len);
        }

        for (input_segments, 0..) |seg, idx| {
            if (!std.math.isFinite(seg.p0.x) or !std.math.isFinite(seg.p0.y) or
                !std.math.isFinite(seg.p1.x) or !std.math.isFinite(seg.p1.y))
            {
                continue;
            }
            const dx = seg.p1.x - seg.p0.x;
            const dy = seg.p1.y - seg.p0.y;
            const len = @sqrt(dx * dx + dy * dy);
            if (!std.math.isFinite(len)) continue;
            if (len < 1e-8) {
                // Isolated zero-length subpath dot per PDF 1.7 §8.4.3.3
                const prev_non_zero = (idx > 0 and
                    input_segments[idx - 1].p0.distance(input_segments[idx - 1].p1) >= 1e-8 and
                    seg.p0.distance(input_segments[idx - 1].p1) < connect_tol);
                const next_non_zero = (idx + 1 < input_segments.len and
                    input_segments[idx + 1].p0.distance(input_segments[idx + 1].p1) >= 1e-8 and
                    seg.p1.distance(input_segments[idx + 1].p0) < connect_tol);
                if (!prev_non_zero and !next_non_zero) {
                    if (cap == .round) {
                        try addRoundCap(seg.p0, 1.0, 0.0, hw, safe_arc_scale, out_segments, allocator);
                        try addRoundCap(seg.p0, -1.0, 0.0, hw, safe_arc_scale, out_segments, allocator);
                    } else if (cap == .square) {
                        const v0 = Point.init(seg.p0.x - hw, seg.p0.y - hw);
                        const v1 = Point.init(seg.p0.x + hw, seg.p0.y - hw);
                        const v2 = Point.init(seg.p0.x + hw, seg.p0.y + hw);
                        const v3 = Point.init(seg.p0.x - hw, seg.p0.y + hw);
                        try out_segments.append(allocator, Segment.init(v0, v1));
                        try out_segments.append(allocator, Segment.init(v1, v2));
                        try out_segments.append(allocator, Segment.init(v2, v3));
                        try out_segments.append(allocator, Segment.init(v3, v0));
                    }
                }
                continue;
            }

            const ux = dx / len;
            const uy = dy / len;
            const nx = -uy * hw;
            const ny = ux * hw;

            const info = SegmentInfo{
                .p0 = seg.p0,
                .p1 = seg.p1,
                .ux = ux,
                .uy = uy,
                .nx = nx,
                .ny = ny,
                .len = len,
            };
            if (use_heap) {
                heap_segs.appendAssumeCapacity(info);
            } else {
                stack_buf[valid_count] = info;
                valid_count += 1;
            }
        }

        const valid_slice: []const SegmentInfo = if (use_heap) heap_segs.items else stack_buf[0..valid_count];
        if (valid_slice.len == 0) return;

        // Process each contiguous subpath so closed subpaths get closing joins instead of caps
        var sub_start: usize = 0;
        while (sub_start < valid_slice.len) {
            var sub_end = sub_start;
            while (sub_end + 1 < valid_slice.len and
                valid_slice[sub_end].p1.distance(valid_slice[sub_end + 1].p0) < connect_tol)
            {
                sub_end += 1;
            }

            const sub_len = sub_end - sub_start + 1;
            const is_closed = (sub_len >= 2 and
                valid_slice[sub_end].p1.distance(valid_slice[sub_start].p0) < connect_tol);

            var i = sub_start;
            while (i <= sub_end) : (i += 1) {
                const info = valid_slice[i];
                const is_first = (i == sub_start);
                const is_last = (i == sub_end);
                const prev_connected = (!is_first) or is_closed;
                const next_connected = (!is_last) or is_closed;

                var start_p0 = info.p0;
                var end_p1 = info.p1;

                if (!prev_connected and cap == .square) {
                    start_p0 = Point.init(info.p0.x - info.ux * hw, info.p0.y - info.uy * hw);
                }
                if (!next_connected and cap == .square) {
                    end_p1 = Point.init(info.p1.x + info.ux * hw, info.p1.y + info.uy * hw);
                }

                // Main segment rectangle with strictly positive signed area (+2 * len * hw):
                // v0 = start - n, v1 = end - n, v2 = end + n, v3 = start + n
                const v0 = Point.init(start_p0.x - info.nx, start_p0.y - info.ny);
                const v1 = Point.init(end_p1.x - info.nx, end_p1.y - info.ny);
                const v2 = Point.init(end_p1.x + info.nx, end_p1.y + info.ny);
                const v3 = Point.init(start_p0.x + info.nx, start_p0.y + info.ny);

                try out_segments.append(allocator, Segment.init(v0, v1));
                try out_segments.append(allocator, Segment.init(v1, v2));
                try out_segments.append(allocator, Segment.init(v2, v3));
                try out_segments.append(allocator, Segment.init(v3, v0));

                // Round caps at open endpoints
                if (!prev_connected and cap == .round) {
                    try addRoundCap(info.p0, -info.ux, -info.uy, hw, safe_arc_scale, out_segments, allocator);
                }
                if (!next_connected and cap == .round) {
                    try addRoundCap(info.p1, info.ux, info.uy, hw, safe_arc_scale, out_segments, allocator);
                }

                // Line join to next segment (including closing join from sub_end -> sub_start)
                if (next_connected) {
                    const next_info = if (!is_last) valid_slice[i + 1] else valid_slice[sub_start];
                    try addJoin(info, next_info, hw, join, safe_miter_limit, safe_arc_scale, out_segments, allocator);
                }
            }

            sub_start = sub_end + 1;
        }
    }

    fn addJoin(
        info: SegmentInfo,
        next_info: SegmentInfo,
        hw: f64,
        join: LineJoin,
        miter_limit: f64,
        arc_scale: f64,
        out_segments: *std.ArrayList(Segment),
        allocator: std.mem.Allocator,
    ) !void {
        const p = info.p1;
        const cross = info.ux * next_info.uy - info.uy * next_info.ux;
        const dot_u = info.ux * next_info.ux + info.uy * next_info.uy;
        if (!std.math.isFinite(cross) or !std.math.isFinite(dot_u)) return;

        if (@abs(cross) > 1e-6) {
            if (cross > 0.0) {
                // Turn to the left: outer side is negative normal
                const a = Point.init(p.x - info.nx, p.y - info.ny);
                const b = Point.init(p.x - next_info.nx, p.y - next_info.ny);

                if (join == .bevel) {
                    try out_segments_triangle(p, a, b, out_segments, allocator);
                } else if (join == .miter) {
                    try addMiterOrBevel(p, a, b, -info.nx, -info.ny, -next_info.nx, -next_info.ny, hw, miter_limit, out_segments, allocator);
                } else if (join == .round) {
                    try addRoundJoin(p, a, b, arc_scale, out_segments, allocator);
                }
            } else {
                // Turn to the right: outer side is positive normal
                const a = Point.init(p.x + info.nx, p.y + info.ny);
                const b = Point.init(p.x + next_info.nx, p.y + next_info.ny);

                if (join == .bevel) {
                    try out_segments_triangle(p, a, b, out_segments, allocator);
                } else if (join == .miter) {
                    try addMiterOrBevel(p, a, b, info.nx, info.ny, next_info.nx, next_info.ny, hw, miter_limit, out_segments, allocator);
                } else if (join == .round) {
                    try addRoundJoin(p, a, b, arc_scale, out_segments, allocator);
                }
            }
        } else if (dot_u < -0.999 and join == .round) {
            // 180-degree hairpin reversal with round join draws a 180-degree semicircular arc
            try addRoundCap(p, info.ux, info.uy, hw, arc_scale, out_segments, allocator);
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
        if (std.math.isFinite(dot) and dot > -0.999) {
            const factor = 2.0 / (1.0 + dot);
            const miter_ratio = @sqrt(factor);
            if (std.math.isFinite(miter_ratio) and miter_ratio <= miter_limit) {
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
        arc_scale: f64,
        out: *std.ArrayList(Segment),
        allocator: std.mem.Allocator,
    ) !void {
        const radius = p.distance(a);
        if (!std.math.isFinite(radius) or radius < 1e-6) {
            try out_segments_triangle(p, a, b, out, allocator);
            return;
        }

        const angle_a = std.math.atan2(a.y - p.y, a.x - p.x);
        const angle_b = std.math.atan2(b.y - p.y, b.x - p.x);

        var diff = angle_b - angle_a;
        if (!std.math.isFinite(diff)) return;
        while (diff > std.math.pi) diff -= 2.0 * std.math.pi;
        while (diff < -std.math.pi) diff += 2.0 * std.math.pi;

        const raw_steps = @abs(diff) * radius * arc_scale * 0.5;
        const clamped_steps = if (std.math.isFinite(raw_steps)) std.math.clamp(raw_steps, 6.0, 32.0) else 8.0;
        const steps: usize = @intFromFloat(clamped_steps);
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
        arc_scale: f64,
        out: *std.ArrayList(Segment),
        allocator: std.mem.Allocator,
    ) !void {
        const perp_x = -dir_y * hw;
        const perp_y = dir_x * hw;

        // Smooth semi-circle circular arc fan (clamp in f64 before @intFromFloat)
        const raw_steps = hw * arc_scale * 2.0;
        const clamped_steps = if (std.math.isFinite(raw_steps)) std.math.clamp(raw_steps, 8.0, 32.0) else 8.0;
        const steps: usize = @intFromFloat(clamped_steps);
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

    /// Emits a triangle guaranteed to have strictly positive signed area matching segment rectangles.
    inline fn out_segments_triangle(
        p0: Point,
        p1: Point,
        p2: Point,
        out: *std.ArrayList(Segment),
        allocator: std.mem.Allocator,
    ) !void {
        const area2 = (p1.x - p0.x) * (p2.y - p0.y) - (p1.y - p0.y) * (p2.x - p0.x);
        if (!std.math.isFinite(area2) or @abs(area2) < 1e-12) return;
        if (area2 > 0.0) {
            try out.append(allocator, Segment.init(p0, p1));
            try out.append(allocator, Segment.init(p1, p2));
            try out.append(allocator, Segment.init(p2, p0));
        } else {
            try out.append(allocator, Segment.init(p0, p2));
            try out.append(allocator, Segment.init(p2, p1));
            try out.append(allocator, Segment.init(p1, p0));
        }
    }
};

test "stroke basic segment" {
    const s = Segment.init(Point.init(0, 0), Point.init(100, 0));
    var out: std.ArrayList(Segment) = .empty;
    defer out.deinit(std.testing.allocator);

    try Stroker.strokeSegments(&.{s}, 10.0, .butt, .miter, 10.0, &out, std.testing.allocator);
    try std.testing.expect(out.items.len >= 4);
}

test "stroke closed square closing join, consistent winding, hairpin, zero-length dot, and dashes" {
    const alloc = std.testing.allocator;

    // 1. Closed square must have 4 miter joins (including closing join at (0,0)) and uniform positive winding
    const sq = [_]Segment{
        Segment.init(Point.init(0, 0), Point.init(100, 0)),
        Segment.init(Point.init(100, 0), Point.init(100, 100)),
        Segment.init(Point.init(100, 100), Point.init(0, 100)),
        Segment.init(Point.init(0, 100), Point.init(0, 0)),
    };
    var out: std.ArrayList(Segment) = .empty;
    defer out.deinit(alloc);
    try Stroker.strokeSegments(&sq, 10.0, .butt, .miter, 10.0, &out, alloc);
    // 4 rects (16 segs) + 4 miter joins (each 2 triangles = 6 segs -> 24 segs) = 40 segs
    try std.testing.expectEqual(@as(usize, 40), out.items.len);
    var area2: f64 = 0.0;
    for (out.items) |seg| area2 += seg.p0.x * seg.p1.y - seg.p1.x * seg.p0.y;
    try std.testing.expect(area2 > 0.0);

    // 2. 180-degree hairpin with round join must emit semicircle join segments
    out.clearRetainingCapacity();
    const hairpin = [_]Segment{
        Segment.init(Point.init(0, 0), Point.init(50, 0)),
        Segment.init(Point.init(50, 0), Point.init(0, 0)),
    };
    try Stroker.strokeSegments(&hairpin, 10.0, .butt, .round, 10.0, &out, alloc);
    try std.testing.expect(out.items.len > 8);

    // 3. Zero-length dot with round cap emits circle; with butt cap emits nothing
    out.clearRetainingCapacity();
    const dot = [_]Segment{Segment.init(Point.init(10, 10), Point.init(10, 10))};
    try Stroker.strokeSegments(&dot, 8.0, .round, .miter, 10.0, &out, alloc);
    try std.testing.expect(out.items.len >= 48);

    out.clearRetainingCapacity();
    try Stroker.strokeSegments(&dot, 8.0, .butt, .miter, 10.0, &out, alloc);
    try std.testing.expectEqual(@as(usize, 0), out.items.len);

    // 4. Huge stroke width must not panic on @intFromFloat
    out.clearRetainingCapacity();
    try Stroker.strokeSegments(&.{Segment.init(Point.init(0, 0), Point.init(10, 0))}, 1e30, .round, .round, 10.0, &out, alloc);
    try std.testing.expect(out.items.len > 4);

    // 5. Dash pattern [10, 10] phase 0 on length 50 -> 3 dashes of length 10 (0..10, 20..30, 40..50)
    out.clearRetainingCapacity();
    try Stroker.dashSegments(&.{Segment.init(Point.init(0, 0), Point.init(50, 0))}, &.{ 10.0, 10.0 }, 0.0, 1e-4, &out, alloc);
    try std.testing.expectEqual(@as(usize, 3), out.items.len);

    // 6. NaN / Inf segments in dashSegments and strokeSegments must be skipped cleanly without emitting NaNs
    out.clearRetainingCapacity();
    const nan = std.math.nan(f64);
    const inf = std.math.inf(f64);
    const bad_segs = [_]Segment{
        Segment.init(Point.init(nan, 0), Point.init(10, 0)),
        Segment.init(Point.init(0, 0), Point.init(inf, 0)),
        Segment.init(Point.init(-1e200, 0), Point.init(1e200, 0)),
    };
    try Stroker.dashSegments(&bad_segs, &.{ 5.0, 5.0 }, 0.0, 1e-4, &out, alloc);
    try std.testing.expectEqual(@as(usize, 0), out.items.len);
    try Stroker.strokeSegments(&bad_segs, 4.0, .round, .round, 10.0, &out, alloc);
    try std.testing.expectEqual(@as(usize, 0), out.items.len);
}
