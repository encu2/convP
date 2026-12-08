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
    const DEFAULT_TOLERANCE_SQ: f64 = 0.25; // 0.5 pixel tolerance

    pub fn flattenCubic(
        p0: Point,
        p1: Point,
        p2: Point,
        p3: Point,
        tolerance_sq: f64,
        out_segments: *std.ArrayList(Segment),
        allocator: std.mem.Allocator,
    ) !void {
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

        // de Casteljau split at t = 0.5
        const p01 = Point.init((p0.x + p1.x) * 0.5, (p0.y + p1.y) * 0.5);
        const p12 = Point.init((p1.x + p2.x) * 0.5, (p1.y + p2.y) * 0.5);
        const p23 = Point.init((p2.x + p3.x) * 0.5, (p2.y + p3.y) * 0.5);

        const p012 = Point.init((p01.x + p12.x) * 0.5, (p01.y + p12.y) * 0.5);
        const p123 = Point.init((p12.x + p23.x) * 0.5, (p12.y + p23.y) * 0.5);

        const p0123 = Point.init((p012.x + p123.x) * 0.5, (p012.y + p123.y) * 0.5);

        try flattenCubicInternal(p0, p01, p012, p0123, tolerance_sq, depth + 1, out, alloc);
        try flattenCubicInternal(p0123, p123, p23, p3, tolerance_sq, depth + 1, out, alloc);
    }

    fn isCubicFlat(p0: Point, p1: Point, p2: Point, p3: Point, tol_sq: f64) bool {
        // Distance of p1 and p2 to line (p0 -> p3)
        const dx = p3.x - p0.x;
        const dy = p3.y - p0.y;
        const d_sq = dx * dx + dy * dy;

        if (d_sq < 1e-8) {
            const d1 = (p1.x - p0.x) * (p1.x - p0.x) + (p1.y - p0.y) * (p1.y - p0.y);
            const d2 = (p2.x - p0.x) * (p2.x - p0.x) + (p2.y - p0.y) * (p2.y - p0.y);
            return @max(d1, d2) <= tol_sq;
        }

        const inv_d_sq = 1.0 / d_sq;
        // Cross product gives perpendicular distance * sqrt(d_sq)
        const cross1 = (p1.x - p0.x) * dy - (p1.y - p0.y) * dx;
        const dist1_sq = (cross1 * cross1) * inv_d_sq;
        if (dist1_sq > tol_sq) return false;

        const cross2 = (p2.x - p0.x) * dy - (p2.y - p0.y) * dx;
        const dist2_sq = (cross2 * cross2) * inv_d_sq;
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

        const p01 = Point.init((p0.x + p1.x) * 0.5, (p0.y + p1.y) * 0.5);
        const p12 = Point.init((p1.x + p2.x) * 0.5, (p1.y + p2.y) * 0.5);
        const p012 = Point.init((p01.x + p12.x) * 0.5, (p01.y + p12.y) * 0.5);

        try flattenQuadraticInternal(p0, p01, p012, tolerance_sq, depth + 1, out, alloc);
        try flattenQuadraticInternal(p012, p12, p2, tolerance_sq, depth + 1, out, alloc);
    }

    fn isQuadFlat(p0: Point, p1: Point, p2: Point, tol_sq: f64) bool {
        const dx = p2.x - p0.x;
        const dy = p2.y - p0.y;
        const d_sq = dx * dx + dy * dy;

        if (d_sq < 1e-8) {
            const d1 = (p1.x - p0.x) * (p1.x - p0.x) + (p1.y - p0.y) * (p1.y - p0.y);
            return d1 <= tol_sq;
        }

        const cross = (p1.x - p0.x) * dy - (p1.y - p0.y) * dx;
        return (cross * cross) / d_sq <= tol_sq;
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
}
