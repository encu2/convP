const std = @import("std");
const geom = @import("geom.zig");
const Point = geom.Point;

pub const Segment = struct {
    p0: Point,
    p1: Point,

    pub fn init(p0: Point, p1: Point) Segment {
        return .{ .p0 = p0, .p1 = p1 };
    }
};

/// High-speed adaptive curve flattener
pub const CurveFlattener = struct {
    const MAX_RECURSION_DEPTH: usize = 12;

    inline fn isFinitePoint(p: Point) bool {
        return std.math.isFinite(p.x) and std.math.isFinite(p.y);
    }

    pub fn flattenCubic(
        p0: Point,
        p1: Point,
        p2: Point,
        p3: Point,
        tolerance_sq: f64,
        out_segments: *std.ArrayList(Segment),
        allocator: std.mem.Allocator,
    ) !void {
        if (!isFinitePoint(p0) or !isFinitePoint(p1) or !isFinitePoint(p2) or !isFinitePoint(p3) or !std.math.isFinite(tolerance_sq)) {
            return;
        }
        try flattenCubicInternal(p0, p1, p2, p3, tolerance_sq, 0, out_segments, allocator);
    }

    fn flattenCubicInternal(
        p0: Point,
        p1: Point,
        p2: Point,
        p3: Point,
        tolerance_sq: f64,
        depth: usize,
        out: *std.ArrayList(Segment),
        alloc: std.mem.Allocator,
    ) !void {
        if (depth >= MAX_RECURSION_DEPTH or isCubicFlat(p0, p1, p2, p3, tolerance_sq)) {
            try out.append(alloc, Segment.init(p0, p3));
            return;
        }

        // de Casteljau split at t = 0.5 (overflow-safe for finite coords up to maxInt/1e308)
        const p01 = Point.init(0.5 * p0.x + 0.5 * p1.x, 0.5 * p0.y + 0.5 * p1.y);
        const p12 = Point.init(0.5 * p1.x + 0.5 * p2.x, 0.5 * p1.y + 0.5 * p2.y);
        const p23 = Point.init(0.5 * p2.x + 0.5 * p3.x, 0.5 * p2.y + 0.5 * p3.y);

        const p012 = Point.init(0.5 * p01.x + 0.5 * p12.x, 0.5 * p01.y + 0.5 * p12.y);
        const p123 = Point.init(0.5 * p12.x + 0.5 * p23.x, 0.5 * p12.y + 0.5 * p23.y);

        const p0123 = Point.init(0.5 * p012.x + 0.5 * p123.x, 0.5 * p012.y + 0.5 * p123.y);

        try flattenCubicInternal(p0, p01, p012, p0123, tolerance_sq, depth + 1, out, alloc);
        try flattenCubicInternal(p0123, p123, p23, p3, tolerance_sq, depth + 1, out, alloc);
    }

    fn isCubicFlat(p0: Point, p1: Point, p2: Point, p3: Point, tol_sq: f64) bool {
        // Distance of p1 and p2 to line (p0 -> p3)
        const dx = p3.x - p0.x;
        const dy = p3.y - p0.y;
        const d_sq = dx * dx + dy * dy;
        if (!std.math.isFinite(d_sq)) return true;

        if (d_sq < 1e-8) {
            const d1 = (p1.x - p0.x) * (p1.x - p0.x) + (p1.y - p0.y) * (p1.y - p0.y);
            const d2 = (p2.x - p0.x) * (p2.x - p0.x) + (p2.y - p0.y) * (p2.y - p0.y);
            if (!std.math.isFinite(d1) or !std.math.isFinite(d2)) return true;
            return @max(d1, d2) <= tol_sq;
        }

        const inv_d_sq = 1.0 / d_sq;
        // Cross product gives perpendicular distance * sqrt(d_sq)
        const cross1 = (p1.x - p0.x) * dy - (p1.y - p0.y) * dx;
        const dist1_sq = (cross1 * cross1) * inv_d_sq;
        if (!std.math.isFinite(dist1_sq)) return true;
        if (dist1_sq > tol_sq) return false;

        const cross2 = (p2.x - p0.x) * dy - (p2.y - p0.y) * dx;
        const dist2_sq = (cross2 * cross2) * inv_d_sq;
        if (!std.math.isFinite(dist2_sq)) return true;
        return dist2_sq <= tol_sq;
    }

    pub fn flattenQuadratic(
        p0: Point,
        p1: Point,
        p2: Point,
        tolerance_sq: f64,
        out_segments: *std.ArrayList(Segment),
        allocator: std.mem.Allocator,
    ) !void {
        if (!isFinitePoint(p0) or !isFinitePoint(p1) or !isFinitePoint(p2) or !std.math.isFinite(tolerance_sq)) {
            return;
        }
        try flattenQuadraticInternal(p0, p1, p2, tolerance_sq, 0, out_segments, allocator);
    }

    fn flattenQuadraticInternal(
        p0: Point,
        p1: Point,
        p2: Point,
        tolerance_sq: f64,
        depth: usize,
        out: *std.ArrayList(Segment),
        alloc: std.mem.Allocator,
    ) !void {
        if (depth >= MAX_RECURSION_DEPTH or isQuadFlat(p0, p1, p2, tolerance_sq)) {
            try out.append(alloc, Segment.init(p0, p2));
            return;
        }

        const p01 = Point.init(0.5 * p0.x + 0.5 * p1.x, 0.5 * p0.y + 0.5 * p1.y);
        const p12 = Point.init(0.5 * p1.x + 0.5 * p2.x, 0.5 * p1.y + 0.5 * p2.y);
        const p012 = Point.init(0.5 * p01.x + 0.5 * p12.x, 0.5 * p01.y + 0.5 * p12.y);

        try flattenQuadraticInternal(p0, p01, p012, tolerance_sq, depth + 1, out, alloc);
        try flattenQuadraticInternal(p012, p12, p2, tolerance_sq, depth + 1, out, alloc);
    }

    fn isQuadFlat(p0: Point, p1: Point, p2: Point, tol_sq: f64) bool {
        const dx = p2.x - p0.x;
        const dy = p2.y - p0.y;
        const d_sq = dx * dx + dy * dy;
        if (!std.math.isFinite(d_sq)) return true;

        if (d_sq < 1e-8) {
            const d1 = (p1.x - p0.x) * (p1.x - p0.x) + (p1.y - p0.y) * (p1.y - p0.y);
            if (!std.math.isFinite(d1)) return true;
            return d1 <= tol_sq;
        }

        const cross = (p1.x - p0.x) * dy - (p1.y - p0.y) * dx;
        const dist_sq = (cross * cross) / d_sq;
        if (!std.math.isFinite(dist_sq)) return true;
        return dist_sq <= tol_sq;
    }
};

test "flatten line bezier" {
    // A straight line represented as a cubic curve
    const p0 = Point.init(0.0, 0.0);
    const p1 = Point.init(10.0, 0.0);
    const p2 = Point.init(20.0, 0.0);
    const p3 = Point.init(30.0, 0.0);

    var segs: std.ArrayList(Segment) = .empty;
    defer segs.deinit(std.testing.allocator);

    try CurveFlattener.flattenCubic(p0, p1, p2, p3, 0.25, &segs, std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 1), segs.items.len);
    try std.testing.expectEqual(@as(f64, 30.0), segs.items[0].p1.x);

    // Non-finite control points must not blow up recursion or emit NaN segments
    segs.clearRetainingCapacity();
    const nan = std.math.nan(f64);
    const inf = std.math.inf(f64);
    try CurveFlattener.flattenCubic(Point.init(0, 0), Point.init(nan, 0), Point.init(10, 10), Point.init(20, 0), 0.25, &segs, std.testing.allocator);
    try CurveFlattener.flattenQuadratic(Point.init(0, 0), Point.init(inf, 0), Point.init(20, 0), 0.25, &segs, std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 0), segs.items.len);

    // Overflowing finite coords (1e200^2 = Inf) must terminate immediately as 1 segment instead of 4096
    try CurveFlattener.flattenCubic(Point.init(-1e200, 0), Point.init(0, 1e200), Point.init(1e200, 1e200), Point.init(1e200, 0), 0.25, &segs, std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 1), segs.items.len);

    // Near-max finite coords (1e308) must never produce Inf midpoints during de Casteljau split
    segs.clearRetainingCapacity();
    try CurveFlattener.flattenCubic(Point.init(1e308, 0), Point.init(1e308, 100), Point.init(1e308, 200), Point.init(1e308, 0), 0.25, &segs, std.testing.allocator);
    for (segs.items) |s| {
        try std.testing.expect(std.math.isFinite(s.p0.x) and std.math.isFinite(s.p0.y));
        try std.testing.expect(std.math.isFinite(s.p1.x) and std.math.isFinite(s.p1.y));
    }
}
