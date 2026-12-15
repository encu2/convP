const std = @import("std");
const geom = @import("geom.zig");
const Point = geom.Point;
const Color = geom.Color;
const Matrix = geom.Matrix;
const BoundingBox = geom.BoundingBox;
const curve = @import("curve.zig");
const Segment = curve.Segment;

pub const FillRule = enum {
    non_zero,
    even_odd,
};

pub const Edge = struct {
    x0: f64,
    y0: f64,
    x1: f64,
    y1: f64,
    dir: i32,
    inv_slope: f64,

    pub fn init(p0: Point, p1: Point) ?Edge {
        if (!std.math.isFinite(p0.x) or !std.math.isFinite(p0.y) or
            !std.math.isFinite(p1.x) or !std.math.isFinite(p1.y))
        {
            return null;
        }
        const dy_raw = p0.y - p1.y;
        if (!std.math.isFinite(dy_raw) or @abs(dy_raw) < 1e-6) return null; // Horizontal or overflowing edge

        var x0 = p0.x;
        var y0 = p0.y;
        var x1 = p1.x;
        var y1 = p1.y;
        var dir: i32 = 1;

        if (y0 > y1) {
            std.mem.swap(f64, &x0, &x1);
            std.mem.swap(f64, &y0, &y1);
            dir = -1;
        }

        const dx = x1 - x0;
        const dy = y1 - y0;
        if (!std.math.isFinite(dx) or !std.math.isFinite(dy) or dy <= 0.0) return null;
        const inv_slope = dx / dy;
        if (!std.math.isFinite(inv_slope)) return null;
        return Edge{
            .x0 = x0,
            .y0 = y0,
            .x1 = x1,
            .y1 = y1,
            .dir = dir,
            .inv_slope = inv_slope,
        };
    }

    pub fn lessThanY0(_: void, a: Edge, b: Edge) bool {
        if (a.y0 != b.y0) return a.y0 < b.y0;
        return a.x0 < b.x0;
    }

    pub inline fn intersectX(self: Edge, y: f64) f64 {
        if (!std.math.isFinite(self.x0) or !std.math.isFinite(self.x1)) return 0.0;
        const lo = @min(self.x0, self.x1);
        const hi = @max(self.x0, self.x1);
        const ix = self.x0 + (y - self.y0) * self.inv_slope;
        if (!std.math.isFinite(ix)) {
            if (std.math.isNan(ix)) return lo;
            return if (ix > 0.0) hi else lo;
        }
        return std.math.clamp(ix, lo, hi);
    }
};

pub const Intersection = struct {
    x: f64,
    dir: i32,

    pub fn lessThan(_: void, a: Intersection, b: Intersection) bool {
        return a.x < b.x;
    }
};

pub const ClipPath = struct {
    edges: []const Edge,
    rule: FillRule,
    bbox: BoundingBox,
};

pub const Span = struct {
    x0: f64,
    x1: f64,
};

pub const DrawCommand = union(enum) {
    fill: struct {
        edges: []Edge,
        color: Color,
        rule: FillRule,
        bbox: BoundingBox,
        clips: []const ClipPath = &.{},
        smask: ?geom.SoftMask = null,
    },
    image: struct {
        data: []const u8,
        width: u32,
        height: u32,
        components: u8,
        alpha_data: ?[]const u8 = null,
        alpha_width: u32 = 0,
        alpha_height: u32 = 0,
        opacity: u8 = 255,
        inv_matrix: Matrix,
        bbox: BoundingBox,
        clips: []const ClipPath = &.{},
        smask: ?geom.SoftMask = null,
    },
    shading: struct {
        p0: Point,
        p1: Point,
        extend0: bool = true,
        extend1: bool = true,
        palette: [256][3]u8,
        alpha: u8 = 255,
        edges: []Edge,
        rule: FillRule = .non_zero,
        bbox: BoundingBox,
        clips: []const ClipPath = &.{},
        smask: ?geom.SoftMask = null,
    },
};

pub fn SmallList(comptime T: type, comptime STATIC_CAP: usize) type {
    return struct {
        buf: [STATIC_CAP]T = undefined,
        overflow: std.ArrayList(T) = .empty,
        len: usize = 0,

        pub inline fn clear(self: *@This()) void {
            self.len = 0;
            self.overflow.clearRetainingCapacity();
        }

        pub inline fn append(self: *@This(), allocator: std.mem.Allocator, item: T) !void {
            if (self.len < STATIC_CAP) {
                self.buf[self.len] = item;
                self.len += 1;
            } else {
                if (self.len == STATIC_CAP) {
                    try self.overflow.ensureTotalCapacity(allocator, STATIC_CAP * 2);
                    try self.overflow.appendSlice(allocator, &self.buf);
                }
                try self.overflow.append(allocator, item);
                self.len += 1;
            }
        }

        pub inline fn slice(self: *@This()) []T {
            if (self.len <= STATIC_CAP) {
                return self.buf[0..self.len];
            } else {
                return self.overflow.items;
            }
        }
    };
}

pub inline fn sortIntersections(items: []Intersection) void {
    if (items.len <= 1) return;
    if (items.len == 2) {
        if (items[0].x > items[1].x) {
            std.mem.swap(Intersection, &items[0], &items[1]);
        }
        return;
    }
    if (items.len <= 8) {
        var i: usize = 1;
        while (i < items.len) : (i += 1) {
            const val = items[i];
            var j = i;
            while (j > 0 and items[j - 1].x > val.x) : (j -= 1) {
                items[j] = items[j - 1];
            }
            items[j] = val;
        }
        return;
    }
    std.mem.sort(Intersection, items, {}, Intersection.lessThan);
}

pub inline fn computeSpansFromEdges(
    edges: []const Edge,
    rule: FillRule,
    sy: f64,
    w_f: f64,
    intersections: *SmallList(Intersection, 64),
    spans: *SmallList(Span, 32),
    allocator: std.mem.Allocator,
) !void {
    intersections.clear();
    spans.clear();

    for (edges) |edge| {
        if (edge.y0 > sy) break;
        if (edge.y1 <= sy) continue;
        const ix = edge.intersectX(sy);
        try intersections.append(allocator, .{ .x = ix, .dir = edge.dir });
    }

    const items = intersections.slice();
    if (items.len < 2) return;

    sortIntersections(items);

    var winding: i32 = 0;
    var inside = false;
    var span_start: f64 = 0.0;

    for (items) |ix| {
        const was_inside = if (rule == .non_zero) (winding != 0) else inside;
        winding += ix.dir;
        inside = !inside;
        const is_inside = if (rule == .non_zero) (winding != 0) else inside;

        if (!was_inside and is_inside) {
            span_start = ix.x;
        } else if (was_inside and !is_inside) {
            const x0 = std.math.clamp(span_start, 0.0, w_f);
            const x1 = std.math.clamp(ix.x, 0.0, w_f);
            if (x1 > x0) {
                try spans.append(allocator, .{ .x0 = x0, .x1 = x1 });
            }
        }
    }
}

pub inline fn intersectSpans(
    spans_a: []const Span,
    spans_b: []const Span,
    out: *SmallList(Span, 32),
    allocator: std.mem.Allocator,
) !void {
    out.clear();
    var i: usize = 0;
    var j: usize = 0;
    while (i < spans_a.len and j < spans_b.len) {
        const a = spans_a[i];
        const b = spans_b[j];
        const start = @max(a.x0, b.x0);
        const end = @min(a.x1, b.x1);
        if (end > start) {
            try out.append(allocator, .{ .x0 = start, .x1 = end });
        }
        if (a.x1 < b.x1) {
            i += 1;
        } else {
            j += 1;
        }
    }
}

pub fn clipSpansWithClips(
    spans_a: *SmallList(Span, 32),
    spans_b: *SmallList(Span, 32),
    clip_spans: *SmallList(Span, 32),
    clip_intersections: *SmallList(Intersection, 64),
    clips: []const ClipPath,
    sy: f64,
    w_f: f64,
    allocator: std.mem.Allocator,
) !void {
    for (clips) |clip| {
        if (spans_a.len == 0) break;
        try computeSpansFromEdges(clip.edges, clip.rule, sy, w_f, clip_intersections, clip_spans, allocator);
        try intersectSpans(spans_a.slice(), clip_spans.slice(), spans_b, allocator);
        spans_a.clear();
        for (spans_b.slice()) |s| {
            try spans_a.append(allocator, s);
        }
    }
}

pub inline fn accumulateSpan(cov: []u16, width: u32, x0: f64, x1: f64, comptime sub_weight: u16) void {
    const px0 = @as(usize, @intFromFloat(x0));
    const px1 = @as(usize, @intFromFloat(x1));

    if (px0 == px1) {
        if (px0 < width) {
            const frac = x1 - x0;
            const delta: u16 = @intFromFloat(frac * @as(f64, @floatFromInt(sub_weight)) + 0.5);
            cov[px0] += delta;
        }
    } else {
        if (px0 < width) {
            const frac = @as(f64, @floatFromInt(px0 + 1)) - x0;
            const delta: u16 = @intFromFloat(frac * @as(f64, @floatFromInt(sub_weight)) + 0.5);
            cov[px0] += delta;
        }
        const full_start = px0 + 1;
        const full_end = @min(@as(usize, width), px1);
        if (full_end > full_start) {
            var p = full_start;
            const v_weight: @Vector(16, u16) = @splat(sub_weight);
            while (p + 16 <= full_end) : (p += 16) {
                const cur: @Vector(16, u16) = cov[p..][0..16].*;
                cov[p..][0..16].* = cur + v_weight;
            }
            while (p < full_end) : (p += 1) {
                cov[p] += sub_weight;
            }
        }
        if (px1 < width) {
            const frac = x1 - @as(f64, @floatFromInt(px1));
            const delta: u16 = @intFromFloat(frac * @as(f64, @floatFromInt(sub_weight)) + 0.5);
            cov[px1] += delta;
        }
    }
}

pub inline fn fillSpan(row: []u8, x0: usize, x1: usize, color: Color) void {
    if (x0 >= x1) return;
    if (color.a == 255) {
        const r = color.r;
        const g = color.g;
        const b = color.b;
        if (r == g and g == b) {
            @memset(row[x0 * 3 .. x1 * 3], r);
        } else {
            var x = x0;
            const rgb3 = [3]u8{ r, g, b };
            const pat24: [24]u8 = rgb3 ++ rgb3 ++ rgb3 ++ rgb3 ++ rgb3 ++ rgb3 ++ rgb3 ++ rgb3;
            while (x + 8 <= x1) : (x += 8) {
                const off = x * 3;
                @as(*[24]u8, @ptrCast(row[off..][0..24])).* = pat24;
            }
            while (x < x1) : (x += 1) {
                const off = x * 3;
                row[off] = r;
                row[off + 1] = g;
                row[off + 2] = b;
            }
        }
    } else if (color.a > 0) {
        var x = x0;
        while (x < x1) : (x += 1) {
            const off = x * 3;
            row[off] = geom.blendChannel255(color.r, row[off], color.a);
            row[off + 1] = geom.blendChannel255(color.g, row[off + 1], color.a);
            row[off + 2] = geom.blendChannel255(color.b, row[off + 2], color.a);
        }
    }
}

const SUB_Y_OFFSETS = [8]f64{
    1.0 / 16.0,
    3.0 / 16.0,
    5.0 / 16.0,
    7.0 / 16.0,
    9.0 / 16.0,
    11.0 / 16.0,
    13.0 / 16.0,
    15.0 / 16.0,
};

inline fn blendPixelRgb(row_pixels: []u8, x: usize, r: u8, g: u8, b: u8, a: u8) void {
    const off = x * 3;
    if (a == 255) {
        row_pixels[off + 0] = r;
        row_pixels[off + 1] = g;
        row_pixels[off + 2] = b;
    } else if (a > 0) {
        row_pixels[off + 0] = geom.blendChannel255(r, row_pixels[off + 0], a);
        row_pixels[off + 1] = geom.blendChannel255(g, row_pixels[off + 1], a);
        row_pixels[off + 2] = geom.blendChannel255(b, row_pixels[off + 2], a);
    }
}

pub fn blendCoverage(cov: []u16, width: u32, row: []u8, x_start: usize, x_end: usize, color: Color) void {
    const end = @min(@as(usize, width), x_end);
    var x = x_start;

    const cr = color.r;
    const cg = color.g;
    const cb = color.b;
    const ca = color.a;

    while (x < end) : (x += 1) {
        const raw_cov = cov[x];
        cov[x] = 0; // In-place reset for next scanline/command!
        if (raw_cov == 0) continue;

        // Run-length acceleration for fully solid opaque interior spans
        if (ca == 255 and raw_cov >= 256) {
            var run_end = x + 1;
            while (run_end < end and cov[run_end] >= 256) : (run_end += 1) {
                cov[run_end] = 0;
            }
            fillSpan(row, x, run_end, color);
            x = run_end - 1;
            continue;
        }

        const cov_clamped: u32 = @min(256, raw_cov);
        const eff_a: u8 = @truncate((@as(u32, ca) * cov_clamped + 128) >> 8);
        blendPixelRgb(row, x, cr, cg, cb, eff_a);
    }
}

fn blendCoverageWithSoftMask(
    cov: []u16,
    width: u32,
    row: []u8,
    x_start: usize,
    x_end: usize,
    color: Color,
    py: f64,
    smask: geom.SoftMask,
) void {
    const end = @min(@as(usize, width), x_end);
    var x = x_start;
    while (x < end) : (x += 1) {
        const raw_cov = cov[x];
        cov[x] = 0;
        if (raw_cov == 0) continue;

        const cov_clamped: u32 = @min(256, raw_cov);
        const base_a: u8 = @truncate((@as(u32, color.a) * cov_clamped + 128) >> 8);
        const sm_lum = smask.sample(Point.init(@as(f64, @floatFromInt(x)) + 0.5, py));
        const eff_a = geom.mulAlpha255(base_a, sm_lum);
        blendPixelRgb(row, x, color.r, color.g, color.b, eff_a);
    }
}

pub const CACHE_LINE_SIZE: usize = 64;

pub const WorkerContext = struct {
    cov: []u16,
    sub_intersections: [8]SmallList(Intersection, 64),
    spans_a: SmallList(Span, 32) = .{},
    spans_b: SmallList(Span, 32) = .{},
    clip_spans: SmallList(Span, 32) = .{},
    clip_intersections: SmallList(Intersection, 64) = .{},
    arena: std.heap.ArenaAllocator,
    _align_pad: [CACHE_LINE_SIZE]u8 align(CACHE_LINE_SIZE) = undefined,

    pub fn init(allocator: std.mem.Allocator, width: u32) !WorkerContext {
        const initial_w = @max(width, 1);
        const cov = try allocator.alloc(u16, initial_w);
        @memset(cov, 0);
        return .{
            .cov = cov,
            .sub_intersections = @splat(SmallList(Intersection, 64){}),
            .arena = std.heap.ArenaAllocator.init(allocator),
        };
    }

    pub fn deinit(self: *WorkerContext, allocator: std.mem.Allocator) void {
        allocator.free(self.cov);
        self.arena.deinit();
    }

    pub inline fn resetScratchpad(self: *WorkerContext) void {
        for (&self.sub_intersections) |*list| {
            list.overflow = .empty;
            list.len = 0;
        }
        self.spans_a.overflow = .empty;
        self.spans_a.len = 0;
        self.spans_b.overflow = .empty;
        self.spans_b.len = 0;
        self.clip_spans.overflow = .empty;
        self.clip_spans.len = 0;
        self.clip_intersections.overflow = .empty;
        self.clip_intersections.len = 0;
        _ = self.arena.reset(.retain_capacity);
    }

    pub fn ensureWidth(self: *WorkerContext, allocator: std.mem.Allocator, new_width: u32) !void {
        if (new_width > self.cov.len) {
            const new_cov = try allocator.alloc(u16, new_width);
            allocator.free(self.cov);
            self.cov = new_cov;
        }
        @memset(self.cov, 0);
    }
};

pub const WorkDispatcher = struct {
    next_task_idx: std.atomic.Value(u32),
    total_tasks: u32,

    pub fn init(total_tasks: u32) WorkDispatcher {
        return .{
            .next_task_idx = std.atomic.Value(u32).init(0),
            .total_tasks = total_tasks,
        };
    }

    pub fn claimDynamic(
        self: *WorkDispatcher,
        total_workers: usize,
    ) ?struct { start: u32, count: u32 } {
        var cur = self.next_task_idx.load(.monotonic);
        while (cur < self.total_tasks) {
            const remaining = self.total_tasks - cur;
            const batch: u32 = @min(16, @max(1, remaining / @as(u32, @intCast(@max(1, total_workers * 2)))));
            const next = cur + batch;
            if (self.next_task_idx.cmpxchgWeak(cur, next, .monotonic, .monotonic)) |actual| {
                cur = actual;
            } else {
                return .{ .start = cur, .count = batch };
            }
        }
        return null;
    }
};

inline fn compositeImagePixel(
    img: anytype,
    x: usize,
    scan_y: f64,
    clip_cov: u32,
    row_pixels: []u8,
) void {
    const p = Point.init(@as(f64, @floatFromInt(x)) + 0.5, scan_y);
    const tex_p = img.inv_matrix.transformPoint(p);

    if (tex_p.x >= -1e-6 and tex_p.x <= 1.0 + 1e-6 and tex_p.y >= -1e-6 and tex_p.y <= 1.0 + 1e-6) {
        const u = std.math.clamp(tex_p.x, 0.0, 1.0);
        const v = std.math.clamp(tex_p.y, 0.0, 1.0);
        const sampled = sampleBilinear(img.data, img.width, img.height, img.components, u, v);
        var src_alpha: u8 = if (img.alpha_data) |a_buf|
            sampleAlphaBilinear(a_buf, img.alpha_width, img.alpha_height, u, v)
        else
            255;

        if (img.opacity < 255) {
            src_alpha = geom.mulAlpha255(src_alpha, img.opacity);
        }
        if (img.smask) |sm| {
            src_alpha = geom.mulAlpha255(src_alpha, sm.sample(p));
        }

        const alpha: u8 = if (clip_cov >= 256)
            src_alpha
        else
            @truncate((@as(u32, src_alpha) * clip_cov + 128) >> 8);

        blendPixelRgb(row_pixels, x, sampled[0], sampled[1], sampled[2], alpha);
    }
}

inline fn rasterizeEdgesToCoverage(
    ctx: *WorkerContext,
    edges: []const Edge,
    rule: FillRule,
    clips: []const ClipPath,
    y_f: f64,
    width: u32,
    w_f: f64,
    arena_alloc: std.mem.Allocator,
) !struct { min_x: usize, max_x: usize } {
    const y_next_f = y_f + 1.0;
    const cov = ctx.cov;
    const spans_a = &ctx.spans_a;
    const spans_b = &ctx.spans_b;
    const clip_spans = &ctx.clip_spans;
    const clip_intersections = &ctx.clip_intersections;

    for (&ctx.sub_intersections) |*list| {
        list.clear();
    }

    for (edges) |edge| {
        if (edge.y0 >= y_next_f) break;
        if (edge.y1 <= y_f) continue;

        inline for (SUB_Y_OFFSETS, 0..) |off, k| {
            const sy = y_f + off;
            if (sy >= edge.y0 and sy < edge.y1) {
                const ix = edge.intersectX(sy);
                try ctx.sub_intersections[k].append(arena_alloc, .{ .x = ix, .dir = edge.dir });
            }
        }
    }

    var min_mod_x: usize = width;
    var max_mod_x: usize = 0;

    for (0..8) |k| {
        const items = ctx.sub_intersections[k].slice();
        if (items.len < 2) continue;

        sortIntersections(items);

        var winding: i32 = 0;
        var inside = false;
        var span_start: f64 = 0.0;

        if (clips.len == 0) {
            for (items) |ix| {
                const was_inside = if (rule == .non_zero) (winding != 0) else inside;
                winding += ix.dir;
                inside = !inside;
                const is_inside = if (rule == .non_zero) (winding != 0) else inside;

                if (!was_inside and is_inside) {
                    span_start = ix.x;
                } else if (was_inside and !is_inside) {
                    const x0 = std.math.clamp(span_start, 0.0, w_f);
                    const x1 = std.math.clamp(ix.x, 0.0, w_f);
                    if (x1 > x0) {
                        accumulateSpan(cov, width, x0, x1, 32);
                        const x0_int = @as(usize, @intFromFloat(x0));
                        const x1_ceil = @min(@as(usize, width), @as(usize, @intFromFloat(@ceil(x1))));
                        if (x0_int < min_mod_x) min_mod_x = x0_int;
                        if (x1_ceil > max_mod_x) max_mod_x = x1_ceil;
                    }
                }
            }
        } else {
            spans_a.clear();
            for (items) |ix| {
                const was_inside = if (rule == .non_zero) (winding != 0) else inside;
                winding += ix.dir;
                inside = !inside;
                const is_inside = if (rule == .non_zero) (winding != 0) else inside;

                if (!was_inside and is_inside) {
                    span_start = ix.x;
                } else if (was_inside and !is_inside) {
                    const x0 = std.math.clamp(span_start, 0.0, w_f);
                    const x1 = std.math.clamp(ix.x, 0.0, w_f);
                    if (x1 > x0) {
                        try spans_a.append(arena_alloc, .{ .x0 = x0, .x1 = x1 });
                    }
                }
            }
            if (spans_a.len > 0) {
                try clipSpansWithClips(spans_a, spans_b, clip_spans, clip_intersections, clips, y_f + SUB_Y_OFFSETS[k], w_f, arena_alloc);
                for (spans_a.slice()) |sp| {
                    accumulateSpan(cov, width, sp.x0, sp.x1, 32);
                    const x0_int = @as(usize, @intFromFloat(sp.x0));
                    const x1_ceil = @min(@as(usize, width), @as(usize, @intFromFloat(@ceil(sp.x1))));
                    if (x0_int < min_mod_x) min_mod_x = x0_int;
                    if (x1_ceil > max_mod_x) max_mod_x = x1_ceil;
                }
            }
        }
    }

    return .{ .min_x = min_mod_x, .max_x = max_mod_x };
}

pub fn renderScanlineRange(
    ctx: *WorkerContext,
    width: u32,
    height: u32,
    y_start: u32,
    y_end: u32,
    commands: []const DrawCommand,
    dest_pixels: []u8,
    base_y: u32,
) !void {
    const y_start_f: f64 = @floatFromInt(y_start);
    const y_end_f: f64 = @floatFromInt(y_end);
    const w_f: f64 = @floatFromInt(width);
    const h_f: f64 = @floatFromInt(height);
    const cov = ctx.cov;
    const arena_alloc = ctx.arena.allocator();

    // Clear our assigned rows in dest_pixels to white
    const start_row_offset = @min(dest_pixels.len, @as(usize, y_start - base_y) * @as(usize, width) * 3);
    const end_row_offset = @min(dest_pixels.len, @as(usize, y_end - base_y) * @as(usize, width) * 3);
    if (end_row_offset > start_row_offset) {
        @memset(dest_pixels[start_row_offset..end_row_offset], 255);
    }

    const spans_a = &ctx.spans_a;
    const spans_b = &ctx.spans_b;
    const clip_spans = &ctx.clip_spans;
    const clip_intersections = &ctx.clip_intersections;

    for (commands) |cmd| {
        switch (cmd) {
            .fill => |f| {
                var eff_bbox = f.bbox;
                for (f.clips) |c| eff_bbox = eff_bbox.intersect(c.bbox);
                if (eff_bbox.isEmpty() or !eff_bbox.overlapsY(y_start_f, y_end_f)) continue;

                const y_min = @max(y_start, @as(u32, @intFromFloat(std.math.clamp(@floor(eff_bbox.min_y), 0.0, h_f))));
                const y_max = @min(y_end, @as(u32, @intFromFloat(std.math.clamp(@ceil(eff_bbox.max_y), 0.0, h_f))));

                var y = y_min;
                while (y < y_max) : (y += 1) {
                    const y_f = @as(f64, @floatFromInt(y));
                    const mod = try rasterizeEdgesToCoverage(ctx, f.edges, f.rule, f.clips, y_f, width, w_f, arena_alloc);

                    if (mod.min_x < mod.max_x) {
                        const row_in_dest = y - base_y;
                        const row_offset = @as(usize, row_in_dest) * @as(usize, width) * 3;
                        const row_pixels = dest_pixels[row_offset .. row_offset + @as(usize, width) * 3];
                        if (f.smask) |sm| {
                            blendCoverageWithSoftMask(cov, width, row_pixels, mod.min_x, mod.max_x, f.color, y_f + 0.5, sm);
                        } else {
                            blendCoverage(cov, width, row_pixels, mod.min_x, mod.max_x, f.color);
                        }
                    }
                }
            },
            .image => |img| {
                var eff_bbox = img.bbox;
                for (img.clips) |c| eff_bbox = eff_bbox.intersect(c.bbox);
                if (eff_bbox.isEmpty() or !eff_bbox.overlapsY(y_start_f, y_end_f)) continue;

                const y_min = @max(y_start, @as(u32, @intFromFloat(std.math.clamp(@floor(eff_bbox.min_y), 0.0, h_f))));
                const y_max = @min(y_end, @as(u32, @intFromFloat(std.math.clamp(@ceil(eff_bbox.max_y), 0.0, h_f))));

                const init_x0 = std.math.clamp(eff_bbox.min_x, 0.0, w_f);
                const init_x1 = std.math.clamp(eff_bbox.max_x, 0.0, w_f);
                if (init_x1 <= init_x0) continue;

                var y = y_min;
                while (y < y_max) : (y += 1) {
                    const row_in_dest = y - base_y;
                    const row_offset = @as(usize, row_in_dest) * @as(usize, width) * 3;
                    const row_pixels = dest_pixels[row_offset .. row_offset + @as(usize, width) * 3];
                    const y_f = @as(f64, @floatFromInt(y));
                    const scan_y = y_f + 0.5;

                    if (img.clips.len == 0) {
                        const min_x_i: usize = @intFromFloat(init_x0);
                        const max_x_i: usize = @min(@as(usize, width), @as(usize, @intFromFloat(@ceil(init_x1))));
                        var x = min_x_i;
                        while (x < max_x_i) : (x += 1) {
                            compositeImagePixel(img, x, scan_y, 256, row_pixels);
                        }
                    } else {
                        // 8x sub-pixel anti-aliased clip coverage for clipped images
                        var min_mod_x: usize = width;
                        var max_mod_x: usize = 0;

                        for (SUB_Y_OFFSETS) |off| {
                            spans_a.clear();
                            try spans_a.append(arena_alloc, .{ .x0 = init_x0, .x1 = init_x1 });
                            try clipSpansWithClips(spans_a, spans_b, clip_spans, clip_intersections, img.clips, y_f + off, w_f, arena_alloc);
                            for (spans_a.slice()) |sp| {
                                accumulateSpan(cov, width, sp.x0, sp.x1, 32);
                                const x0_int = @as(usize, @intFromFloat(sp.x0));
                                const x1_ceil = @min(@as(usize, width), @as(usize, @intFromFloat(@ceil(sp.x1))));
                                if (x0_int < min_mod_x) min_mod_x = x0_int;
                                if (x1_ceil > max_mod_x) max_mod_x = x1_ceil;
                            }
                        }

                        if (min_mod_x < max_mod_x) {
                            const end = @min(@as(usize, width), max_mod_x);
                            var x = min_mod_x;
                            while (x < end) : (x += 1) {
                                const raw_cov = cov[x];
                                cov[x] = 0;
                                if (raw_cov == 0) continue;
                                compositeImagePixel(img, x, scan_y, @min(256, raw_cov), row_pixels);
                            }
                        }
                    }
                }
            },
            .shading => |s| {
                var eff_bbox = s.bbox;
                for (s.clips) |c| eff_bbox = eff_bbox.intersect(c.bbox);
                if (eff_bbox.isEmpty() or !eff_bbox.overlapsY(y_start_f, y_end_f)) continue;

                const y_min = @max(y_start, @as(u32, @intFromFloat(std.math.clamp(@floor(eff_bbox.min_y), 0.0, h_f))));
                const y_max = @min(y_end, @as(u32, @intFromFloat(std.math.clamp(@ceil(eff_bbox.max_y), 0.0, h_f))));

                const vx = s.p1.x - s.p0.x;
                const vy = s.p1.y - s.p0.y;
                const v_len_sq = vx * vx + vy * vy;
                const inv_v_len_sq = if (v_len_sq > 1e-12) 1.0 / v_len_sq else 0.0;

                var y = y_min;
                while (y < y_max) : (y += 1) {
                    const y_f = @as(f64, @floatFromInt(y));
                    var min_mod_x: usize = width;
                    var max_mod_x: usize = 0;

                    if (s.edges.len > 0) {
                        const mod = try rasterizeEdgesToCoverage(ctx, s.edges, s.rule, s.clips, y_f, width, w_f, arena_alloc);
                        min_mod_x = mod.min_x;
                        max_mod_x = mod.max_x;
                    } else if (s.clips.len > 0) {
                        for (SUB_Y_OFFSETS) |off| {
                            const sy = y_f + off;
                            try computeSpansFromEdges(s.clips[0].edges, s.clips[0].rule, sy, w_f, clip_intersections, spans_a, arena_alloc);
                            if (spans_a.len > 0) {
                                if (s.clips.len > 1) {
                                    try clipSpansWithClips(spans_a, spans_b, clip_spans, clip_intersections, s.clips[1..], sy, w_f, arena_alloc);
                                }
                                for (spans_a.slice()) |sp| {
                                    accumulateSpan(cov, width, sp.x0, sp.x1, 32);
                                    const x0_int = @as(usize, @intFromFloat(sp.x0));
                                    const x1_ceil = @min(@as(usize, width), @as(usize, @intFromFloat(@ceil(sp.x1))));
                                    if (x0_int < min_mod_x) min_mod_x = x0_int;
                                    if (x1_ceil > max_mod_x) max_mod_x = x1_ceil;
                                }
                            }
                        }
                    } else {
                        const init_x0 = std.math.clamp(eff_bbox.min_x, 0.0, w_f);
                        const init_x1 = std.math.clamp(eff_bbox.max_x, 0.0, w_f);
                        if (init_x1 > init_x0) {
                            accumulateSpan(cov, width, init_x0, init_x1, 256);
                            min_mod_x = @intFromFloat(init_x0);
                            max_mod_x = @min(@as(usize, width), @as(usize, @intFromFloat(@ceil(init_x1))));
                        }
                    }

                    if (min_mod_x < max_mod_x) {
                        const row_in_dest = y - base_y;
                        const row_offset = @as(usize, row_in_dest) * @as(usize, width) * 3;
                        const row_pixels = dest_pixels[row_offset .. row_offset + @as(usize, width) * 3];

                        const end = @min(@as(usize, width), max_mod_x);
                        var x = min_mod_x;
                        const py = y_f + 0.5;
                        const dpy = py - s.p0.y;

                        while (x < end) : (x += 1) {
                            const raw_cov = cov[x];
                            cov[x] = 0;
                            if (raw_cov == 0) continue;

                            const px = @as(f64, @floatFromInt(x)) + 0.5;
                            const dpx = px - s.p0.x;
                            const t = (dpx * vx + dpy * vy) * inv_v_len_sq;
                            if (!std.math.isFinite(t)) continue;

                            if (t < 0.0 and !s.extend0) continue;
                            if (t > 1.0 and !s.extend1) continue;

                            const t_clamped = std.math.clamp(t, 0.0, 1.0);
                            const pal_idx: usize = @intFromFloat(t_clamped * 255.0 + 0.5);
                            const rgb = s.palette[pal_idx];

                            const cov_clamped: u32 = @min(256, raw_cov);
                            var a: u8 = @truncate((@as(u32, s.alpha) * cov_clamped + 128) >> 8);
                            if (s.smask) |sm| {
                                const sm_lum = sm.sample(Point.init(px, py));
                                a = geom.mulAlpha255(a, sm_lum);
                            }
                            blendPixelRgb(row_pixels, x, rgb[0], rgb[1], rgb[2], a);
                        }
                    }
                }
            },
        }
    }
}

pub const Rasterizer = struct {
    width: u32,
    height: u32,
    band_height: u32,
    band_pixels: []u8,
    cov: []u16,
    sub_intersections: [8]SmallList(Intersection, 64),

    pub fn init(allocator: std.mem.Allocator, width: u32, height: u32, band_height: u32) !Rasterizer {
        const band_pixels_count = std.math.mul(usize, @as(usize, width), @as(usize, band_height)) catch return error.ImageTooLarge;
        const band_bytes = std.math.mul(usize, band_pixels_count, 3) catch return error.ImageTooLarge;
        const pixels = try allocator.alloc(u8, band_bytes);
        errdefer allocator.free(pixels);

        const cov = try allocator.alloc(u16, width);
        errdefer allocator.free(cov);
        @memset(cov, 0);

        return .{
            .width = width,
            .height = height,
            .band_height = band_height,
            .band_pixels = pixels,
            .cov = cov,
            .sub_intersections = @splat(SmallList(Intersection, 64){}),
        };
    }

    pub fn deinit(self: *Rasterizer, allocator: std.mem.Allocator) void {
        allocator.free(self.band_pixels);
        allocator.free(self.cov);
    }

    pub fn renderBand(
        self: *Rasterizer,
        band_y_start: u32,
        band_y_end: u32,
        commands: []const DrawCommand,
        allocator: std.mem.Allocator,
    ) !void {
        var wctx = WorkerContext{
            .cov = self.cov,
            .sub_intersections = self.sub_intersections,
            .arena = std.heap.ArenaAllocator.init(allocator),
        };
        defer wctx.arena.deinit();
        errdefer @memset(self.cov, 0);

        try renderScanlineRange(
            &wctx,
            self.width,
            self.height,
            band_y_start,
            band_y_end,
            commands,
            self.band_pixels,
            band_y_start,
        );
    }

    pub fn getScanline(self: *Rasterizer, row_in_band: usize) []const u8 {
        const offset = row_in_band * @as(usize, self.width) * 3;
        return self.band_pixels[offset .. offset + @as(usize, self.width) * 3];
    }
};

pub const JobDesc = struct {
    dispatcher: *WorkDispatcher,
    commands: []const DrawCommand,
    dest_pixels: []u8,
    base_y: u32,
    total_scanlines: u32,
    tile_h: u32,
    err_mutex: std.Io.Mutex = std.Io.Mutex.init,
    io: std.Io,
    first_err: ?anyerror = null,
    has_err: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
};

pub const PersistentPool = struct {
    mutex: std.Io.Mutex = std.Io.Mutex.init,
    cond: std.Io.Condition = std.Io.Condition.init,
    done_cond: std.Io.Condition = std.Io.Condition.init,
    current_job: ?*JobDesc = null,
    job_generation: u64 = 0,
    remaining_workers: usize = 0,
    shutdown: bool = false,
    threads: []?std.Thread,
    workers: []align(64) WorkerContext,
    total_workers: usize,
    width: u32,
    height: u32,
    allocator: std.mem.Allocator,
    io: std.Io,

    pub fn init(
        allocator: std.mem.Allocator,
        io: std.Io,
        width: u32,
        height: u32,
        num_cpu_threads: usize,
    ) !*PersistentPool {
        const self = try allocator.create(PersistentPool);
        errdefer allocator.destroy(self);

        const total_workers = @max(1, num_cpu_threads);
        const workers = try allocator.alignedAlloc(WorkerContext, std.mem.Alignment.@"64", total_workers);
        var workers_initialized: usize = 0;
        errdefer {
            for (0..workers_initialized) |idx| {
                workers[idx].deinit(allocator);
            }
            allocator.free(workers);
        }

        for (workers) |*w| {
            w.* = try WorkerContext.init(allocator, width);
            workers_initialized += 1;
        }

        const threads = try allocator.alloc(?std.Thread, total_workers);
        errdefer allocator.free(threads);
        @memset(threads, null);

        self.* = PersistentPool{
            .workers = workers,
            .threads = threads,
            .total_workers = total_workers,
            .width = width,
            .height = height,
            .allocator = allocator,
            .io = io,
        };

        // Spawn persistent background threads (indices 1 .. total_workers - 1)
        for (1..total_workers) |i| {
            self.threads[i] = std.Thread.spawn(.{}, workerThreadMain, .{ self, i, io }) catch |err| {
                self.mutex.lockUncancelable(self.io);
                self.shutdown = true;
                self.cond.broadcast(self.io);
                self.mutex.unlock(self.io);
                for (1..i) |j| {
                    if (self.threads[j]) |t| {
                        t.join();
                        self.threads[j] = null;
                    }
                }
                return err;
            };
        }

        return self;
    }

    pub fn deinit(self: *PersistentPool) void {
        self.mutex.lockUncancelable(self.io);
        self.shutdown = true;
        self.cond.broadcast(self.io);
        self.mutex.unlock(self.io);

        for (1..self.total_workers) |i| {
            if (self.threads[i]) |t| {
                t.join();
                self.threads[i] = null;
            }
        }

        for (self.workers) |*w| {
            w.deinit(self.allocator);
        }
        self.allocator.free(self.workers);
        self.allocator.free(self.threads);

        const alloc = self.allocator;
        alloc.destroy(self);
    }

    pub fn ensureDimensions(self: *PersistentPool, new_width: u32, new_height: u32) !void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        self.width = new_width;
        self.height = new_height;
        for (self.workers) |*w| {
            try w.ensureWidth(self.allocator, new_width);
            w.resetScratchpad();
        }
    }

    fn workerThreadMain(self: *PersistentPool, worker_idx: usize, io: std.Io) void {
        var last_gen: u64 = 0;
        while (true) {
            self.mutex.lockUncancelable(io);
            while (self.job_generation == last_gen and !self.shutdown) {
                self.cond.waitUncancelable(io, &self.mutex);
            }
            if (self.shutdown) {
                self.mutex.unlock(io);
                break;
            }
            last_gen = self.job_generation;
            const job = self.current_job.?;
            self.mutex.unlock(io);

            self.executeWork(worker_idx, job);

            self.mutex.lockUncancelable(io);
            self.remaining_workers -= 1;
            if (self.remaining_workers == 0) {
                self.done_cond.signal(io);
            }
            self.mutex.unlock(io);
        }
    }

    pub fn dispatch(self: *PersistentPool, job: *JobDesc) !void {
        if (self.total_workers <= 1) {
            self.executeWork(0, job);
            if (job.first_err) |e| return e;
            return;
        }

        self.mutex.lockUncancelable(self.io);
        self.current_job = job;
        self.job_generation +%= 1;
        self.remaining_workers = self.total_workers - 1;
        self.cond.broadcast(self.io);
        self.mutex.unlock(self.io);

        // Calling thread executes as worker 0
        self.executeWork(0, job);

        // Wait for all persistent workers to finish
        self.mutex.lockUncancelable(self.io);
        while (self.remaining_workers > 0) {
            self.done_cond.waitUncancelable(self.io, &self.mutex);
        }
        self.current_job = null;
        self.mutex.unlock(self.io);

        if (job.first_err) |e| return e;
    }

    pub fn executeWork(self: *PersistentPool, worker_idx: usize, job: *JobDesc) void {
        const ctx = &self.workers[worker_idx];
        defer ctx.resetScratchpad();

        const disp = job.dispatcher;
        const tot_scan = job.total_scanlines;
        const b_y = job.base_y;
        const t_h = job.tile_h;
        const cmds = job.commands;
        const dest = job.dest_pixels;
        const w = self.width;
        const h = self.height;

        while (!job.has_err.load(.acquire)) {
            const batch = disp.claimDynamic(self.total_workers) orelse break;
            var t_idx: u32 = batch.start;
            const t_end = batch.start + batch.count;
            while (t_idx < t_end) : (t_idx += 1) {
                if (job.has_err.load(.acquire)) break;
                const y_rel_start = t_idx * t_h;
                if (y_rel_start >= tot_scan) break;
                const y_rel_end = @min(tot_scan, y_rel_start + t_h);
                const abs_y_start = b_y + y_rel_start;
                const abs_y_end = b_y + y_rel_end;

                renderScanlineRange(
                    ctx,
                    w,
                    h,
                    abs_y_start,
                    abs_y_end,
                    cmds,
                    dest,
                    b_y,
                ) catch |err| {
                    @memset(ctx.cov, 0);
                    job.err_mutex.lockUncancelable(job.io);
                    if (job.first_err == null) job.first_err = err;
                    job.err_mutex.unlock(job.io);
                    job.has_err.store(true, .release);
                    return;
                };
            }
        }
    }
};

pub const ParallelRasterizer = struct {
    width: u32,
    height: u32,
    num_threads: usize,
    pool: *PersistentPool,
    io: std.Io,

    pub fn init(allocator: std.mem.Allocator, io: std.Io, width: u32, height: u32) !ParallelRasterizer {
        const cpus = std.Thread.getCpuCount() catch 1;
        const num_cpu_threads = @max(1, cpus);

        const pool = try PersistentPool.init(allocator, io, width, height, num_cpu_threads);

        return .{
            .width = width,
            .height = height,
            .num_threads = num_cpu_threads,
            .pool = pool,
            .io = io,
        };
    }

    pub fn ensureDimensions(self: *ParallelRasterizer, new_width: u32, new_height: u32) !void {
        self.width = new_width;
        self.height = new_height;
        try self.pool.ensureDimensions(new_width, new_height);
    }

    pub fn deinit(self: *ParallelRasterizer) void {
        self.pool.deinit();
    }

    pub fn renderPageRange(
        self: *ParallelRasterizer,
        commands: []const DrawCommand,
        dest_pixels: []u8,
        base_y: u32,
        total_scanlines: u32,
    ) !void {
        const TILE_H: u32 = 16;
        const total_tiles: u32 = if (total_scanlines == 0) 0 else ((total_scanlines - 1) / TILE_H) + 1;
        var dispatcher = WorkDispatcher.init(total_tiles);

        var job = JobDesc{
            .dispatcher = &dispatcher,
            .commands = commands,
            .dest_pixels = dest_pixels,
            .base_y = base_y,
            .total_scanlines = total_scanlines,
            .tile_h = TILE_H,
            .io = self.io,
        };

        try self.pool.dispatch(&job);
    }
};

const BilinearSample = struct {
    c_x0: usize,
    c_x1: usize,
    c_y0: usize,
    c_y1: usize,
    w00: f64,
    w10: f64,
    w01: f64,
    w11: f64,
};

inline fn computeBilinearSample(width: u32, height: u32, u: f64, v: f64) BilinearSample {
    const uc = geom.safeClamp01(u);
    const vc = geom.safeClamp01(v);
    const fx = uc * @as(f64, @floatFromInt(width)) - 0.5;
    const fy = vc * @as(f64, @floatFromInt(height)) - 0.5;

    const fl_x = @floor(fx);
    const fl_y = @floor(fy);
    const x0: i64 = @intFromFloat(fl_x);
    const y0: i64 = @intFromFloat(fl_y);
    const x1 = x0 + 1;
    const y1 = y0 + 1;

    const sx = fx - fl_x;
    const sy = fy - fl_y;

    const w_max: i64 = @as(i64, @max(1, width)) - 1;
    const h_max: i64 = @as(i64, @max(1, height)) - 1;

    return .{
        .c_x0 = @intCast(std.math.clamp(x0, 0, w_max)),
        .c_x1 = @intCast(std.math.clamp(x1, 0, w_max)),
        .c_y0 = @intCast(std.math.clamp(y0, 0, h_max)),
        .c_y1 = @intCast(std.math.clamp(y1, 0, h_max)),
        .w00 = (1.0 - sx) * (1.0 - sy),
        .w10 = sx * (1.0 - sy),
        .w01 = (1.0 - sx) * sy,
        .w11 = sx * sy,
    };
}

inline fn safePlaneIndex(y: usize, x: usize, stride: usize, comps: usize, max_len: usize) ?usize {
    const row_off = std.math.mul(usize, y, stride) catch return null;
    const col_off = std.math.mul(usize, x, comps) catch return null;
    const idx = std.math.add(usize, row_off, col_off) catch return null;
    return if (idx < max_len) idx else null;
}

inline fn samplePlaneChannel(data: []const u8, maybe_idx: ?usize, c: usize) f64 {
    const idx = maybe_idx orelse return 255.0;
    return if (data.len - idx > c) @as(f64, @floatFromInt(data[idx + c])) else 255.0;
}

pub inline fn sampleBilinear(img_data: []const u8, width: u32, height: u32, components: u8, u: f64, v: f64) [3]u8 {
    if (img_data.len == 0 or width == 0 or height == 0 or components == 0) return .{ 255, 255, 255 };
    const s = computeBilinearSample(width, height, u, v);
    const comps: usize = components;
    const stride = std.math.mul(usize, @as(usize, width), comps) catch return .{ 255, 255, 255 };

    const idx00 = safePlaneIndex(s.c_y0, s.c_x0, stride, comps, img_data.len);
    const idx10 = safePlaneIndex(s.c_y0, s.c_x1, stride, comps, img_data.len);
    const idx01 = safePlaneIndex(s.c_y1, s.c_x0, stride, comps, img_data.len);
    const idx11 = safePlaneIndex(s.c_y1, s.c_x1, stride, comps, img_data.len);

    var result: [3]u8 = undefined;
    if (components == 1) {
        const v00 = samplePlaneChannel(img_data, idx00, 0);
        const v10 = samplePlaneChannel(img_data, idx10, 0);
        const v01 = samplePlaneChannel(img_data, idx01, 0);
        const v11 = samplePlaneChannel(img_data, idx11, 0);

        const val = v00 * s.w00 + v10 * s.w10 + v01 * s.w01 + v11 * s.w11;
        const b = @as(u8, @intFromFloat(std.math.clamp(val + 0.5, 0.0, 255.0)));
        result[0] = b;
        result[1] = b;
        result[2] = b;
    } else {
        inline for (0..3) |c| {
            const v00 = samplePlaneChannel(img_data, idx00, c);
            const v10 = samplePlaneChannel(img_data, idx10, c);
            const v01 = samplePlaneChannel(img_data, idx01, c);
            const v11 = samplePlaneChannel(img_data, idx11, c);

            const val = v00 * s.w00 + v10 * s.w10 + v01 * s.w01 + v11 * s.w11;
            result[c] = @as(u8, @intFromFloat(std.math.clamp(val + 0.5, 0.0, 255.0)));
        }
    }
    return result;
}

pub inline fn sampleAlphaBilinear(alpha_data: []const u8, width: u32, height: u32, u: f64, v: f64) u8 {
    if (alpha_data.len == 0 or width == 0 or height == 0) return 255;
    const s = computeBilinearSample(width, height, u, v);
    const stride = @as(usize, width);

    const idx00 = safePlaneIndex(s.c_y0, s.c_x0, stride, 1, alpha_data.len);
    const idx10 = safePlaneIndex(s.c_y0, s.c_x1, stride, 1, alpha_data.len);
    const idx01 = safePlaneIndex(s.c_y1, s.c_x0, stride, 1, alpha_data.len);
    const idx11 = safePlaneIndex(s.c_y1, s.c_x1, stride, 1, alpha_data.len);

    const v00 = samplePlaneChannel(alpha_data, idx00, 0);
    const v10 = samplePlaneChannel(alpha_data, idx10, 0);
    const v01 = samplePlaneChannel(alpha_data, idx01, 0);
    const v11 = samplePlaneChannel(alpha_data, idx11, 0);

    const val = v00 * s.w00 + v10 * s.w10 + v01 * s.w01 + v11 * s.w11;
    return @as(u8, @intFromFloat(std.math.clamp(val + 0.5, 0.0, 255.0)));
}

test "rasterize red rectangle" {
    var rast = try Rasterizer.init(std.testing.allocator, 10, 10, 10);
    defer rast.deinit(std.testing.allocator);

    // Rectangle (2, 2) to (8, 8)
    const e0 = Edge.init(Point.init(2, 2), Point.init(8, 2));
    const e1 = Edge.init(Point.init(8, 2), Point.init(8, 8)).?;
    const e2 = Edge.init(Point.init(8, 8), Point.init(2, 8));
    const e3 = Edge.init(Point.init(2, 8), Point.init(2, 2)).?;

    var edges = [_]Edge{ e3, e1 }; // Sorted by y0
    _ = e0;
    _ = e2;

    var bbox = BoundingBox{};
    bbox.includePoint(Point.init(2, 2));
    bbox.includePoint(Point.init(8, 8));

    const cmd = DrawCommand{
        .fill = .{
            .edges = &edges,
            .color = Color.fromRgb(255, 0, 0),
            .rule = .non_zero,
            .bbox = bbox,
        },
    };

    try rast.renderBand(0, 10, &.{cmd}, std.testing.allocator);

    // Interior pixel at (5, 5) should be 100% solid red
    const scanline5 = rast.getScanline(5);
    try std.testing.expectEqual(@as(u8, 255), scanline5[5 * 3]);
    try std.testing.expectEqual(@as(u8, 0), scanline5[5 * 3 + 1]);
    try std.testing.expectEqual(@as(u8, 0), scanline5[5 * 3 + 2]);

    // Background pixel at (0, 0) should remain white
    const scanline0 = rast.getScanline(0);
    try std.testing.expectEqual(@as(u8, 255), scanline0[0]);
    try std.testing.expectEqual(@as(u8, 255), scanline0[1]);
    try std.testing.expectEqual(@as(u8, 255), scanline0[2]);
}

test "rasterize smooth anti-aliased edge" {
    var rast = try Rasterizer.init(std.testing.allocator, 10, 10, 10);
    defer rast.deinit(std.testing.allocator);

    // Diagonal triangle (1, 1) -> (9, 9) -> (1, 9)
    const e0 = Edge.init(Point.init(1, 1), Point.init(9, 9)).?;
    const e1 = Edge.init(Point.init(9, 9), Point.init(1, 9));
    const e2 = Edge.init(Point.init(1, 9), Point.init(1, 1)).?;
    _ = e1;

    var edges = [_]Edge{ e0, e2 };
    std.mem.sort(Edge, &edges, {}, Edge.lessThanY0);

    var bbox = BoundingBox{};
    bbox.includePoint(Point.init(1, 1));
    bbox.includePoint(Point.init(9, 9));

    const cmd = DrawCommand{
        .fill = .{
            .edges = &edges,
            .color = Color.black,
            .rule = .non_zero,
            .bbox = bbox,
        },
    };

    try rast.renderBand(0, 10, &.{cmd}, std.testing.allocator);

    // Diagonal boundary pixel at (5, 5) should be partially covered (anti-aliased)
    // Red component will be strictly between 0 and 255
    const scanline5 = rast.getScanline(5);
    const px_r = scanline5[5 * 3];
    try std.testing.expect(px_r > 0 and px_r < 255);
}

test "rasterize image with alpha mask blending" {
    var rast = try Rasterizer.init(std.testing.allocator, 4, 4, 4);
    defer rast.deinit(std.testing.allocator);

    // 2x2 solid blue image (0, 0, 255)
    const img_data = [_]u8{
        0, 0, 255, 0, 0, 255,
        0, 0, 255, 0, 0, 255,
    };
    // 2x2 alpha mask: top-left transparent (0), top-right opaque (255)
    const alpha_data = [_]u8{
        0,   255,
        255, 128,
    };

    var bbox = BoundingBox{};
    bbox.includePoint(Point.init(0, 0));
    bbox.includePoint(Point.init(4, 4));

    // Map [0, 4] pixel coords to [0, 1] texture coords -> inv_matrix scales by 0.25
    const inv_mat = Matrix.init(0.25, 0.0, 0.0, 0.25, 0.0, 0.0);

    const cmd = DrawCommand{
        .image = .{
            .data = &img_data,
            .width = 2,
            .height = 2,
            .components = 3,
            .alpha_data = &alpha_data,
            .alpha_width = 2,
            .alpha_height = 2,
            .inv_matrix = inv_mat,
            .bbox = bbox,
        },
    };

    try rast.renderBand(0, 4, &.{cmd}, std.testing.allocator);

    // Top-left pixel (0, 0) should remain white (255, 255, 255) because alpha is 0
    const row0 = rast.getScanline(0);
    try std.testing.expectEqual(@as(u8, 255), row0[0]);
    try std.testing.expectEqual(@as(u8, 255), row0[1]);
    try std.testing.expectEqual(@as(u8, 255), row0[2]);

    // Pixel (3, 0) should be solid blue (0, 0, 255) because alpha is 255
    try std.testing.expectEqual(@as(u8, 0), row0[3 * 3 + 0]);
    try std.testing.expectEqual(@as(u8, 0), row0[3 * 3 + 1]);
    try std.testing.expectEqual(@as(u8, 255), row0[3 * 3 + 2]);
}

test "rasterize axial shading" {
    var rast = try Rasterizer.init(std.testing.allocator, 4, 4, 4);
    defer rast.deinit(std.testing.allocator);

    var palette: [256][3]u8 = undefined;
    for (0..256) |i| {
        palette[i] = .{ @intCast(255 - i), @intCast(i), 0 };
    }

    var edges = try std.testing.allocator.alloc(Edge, 2);
    defer std.testing.allocator.free(edges);

    edges[0] = Edge.init(Point.init(0, 4), Point.init(0, 0)).?;
    edges[1] = Edge.init(Point.init(4, 0), Point.init(4, 4)).?;
    std.mem.sort(Edge, edges, {}, Edge.lessThanY0);

    var bbox = BoundingBox{};
    bbox.includePoint(Point.init(0, 0));
    bbox.includePoint(Point.init(4, 4));

    const cmd = DrawCommand{
        .shading = .{
            .p0 = Point.init(0, 0),
            .p1 = Point.init(4, 0),
            .extend0 = true,
            .extend1 = true,
            .palette = palette,
            .alpha = 255,
            .edges = edges,
            .rule = .non_zero,
            .bbox = bbox,
        },
    };

    try rast.renderBand(0, 4, &.{cmd}, std.testing.allocator);

    const row0 = rast.getScanline(0);
    // At x=0 (sample center 0.5/4.0 = 0.125): red is dominant, green is small
    try std.testing.expect(row0[0] > 200);
    try std.testing.expect(row0[1] < 50);
    // At x=3 (sample center 3.5/4.0 = 0.875): green is dominant, red is small
    try std.testing.expect(row0[3 * 3 + 1] > 200);
    try std.testing.expect(row0[3 * 3 + 0] < 50);
}

test "parallel rasterizer matches single-threaded rasterizer exactly" {
    const w: u32 = 64;
    const h: u32 = 64;

    const e0 = Edge.init(Point.init(10, 10), Point.init(50, 10));
    const e1 = Edge.init(Point.init(50, 10), Point.init(50, 50)).?;
    const e2 = Edge.init(Point.init(50, 50), Point.init(10, 50));
    const e3 = Edge.init(Point.init(10, 50), Point.init(10, 10)).?;
    var edges = [_]Edge{ e3, e1 };
    _ = e0;
    _ = e2;

    var bbox = BoundingBox{};
    bbox.includePoint(Point.init(10, 10));
    bbox.includePoint(Point.init(50, 50));

    const cmd = DrawCommand{
        .fill = .{
            .edges = &edges,
            .color = Color.fromRgb(42, 128, 200),
            .rule = .non_zero,
            .bbox = bbox,
        },
    };

    // Single-threaded Rasterizer
    var rast = try Rasterizer.init(std.testing.allocator, w, h, h);
    defer rast.deinit(std.testing.allocator);
    try rast.renderBand(0, h, &.{cmd}, std.testing.allocator);

    // Parallel Rasterizer
    var prast = try ParallelRasterizer.init(std.testing.allocator, std.testing.io, w, h);
    defer prast.deinit();

    const par_pixels = try std.testing.allocator.alloc(u8, w * h * 3);
    defer std.testing.allocator.free(par_pixels);

    try prast.renderPageRange(&.{cmd}, par_pixels, 0, h);

    // Verify 100% byte-for-byte exact match across all pixels
    try std.testing.expectEqualSlices(u8, rast.band_pixels, par_pixels);
}

test "worker context 64-byte cache line alignment" {
    try std.testing.expectEqual(@as(usize, 64), @alignOf(WorkerContext));
    try std.testing.expectEqual(@as(usize, 0), @sizeOf(WorkerContext) % 64);
}

test "persistent worker thread pool multiple sequential dispatches" {
    const w: u32 = 32;
    const h: u32 = 32;

    var prast = try ParallelRasterizer.init(std.testing.allocator, std.testing.io, w, h);
    defer prast.deinit();

    const pixels = try std.testing.allocator.alloc(u8, w * h * 3);
    defer std.testing.allocator.free(pixels);

    const e0 = Edge.init(Point.init(2, 2), Point.init(30, 2));
    const e1 = Edge.init(Point.init(30, 2), Point.init(30, 30)).?;
    const e2 = Edge.init(Point.init(30, 30), Point.init(2, 30));
    const e3 = Edge.init(Point.init(2, 30), Point.init(2, 2)).?;
    _ = e0;
    _ = e2;
    var edges = [_]Edge{ e3, e1 };

    var bbox = BoundingBox{};
    bbox.includePoint(Point.init(2, 2));
    bbox.includePoint(Point.init(30, 30));

    const cmd = DrawCommand{
        .fill = .{
            .edges = &edges,
            .color = Color.fromRgb(10, 20, 30),
            .rule = .non_zero,
            .bbox = bbox,
        },
    };

    // Multiple sequential dispatches to ensure worker threads park, wake up, and complete cleanly
    for (0..5) |_| {
        try prast.renderPageRange(&.{cmd}, pixels, 0, h);
        // Check pixel (16, 16) inside rectangle
        const off = (16 * w + 16) * 3;
        try std.testing.expectEqual(@as(u8, 10), pixels[off + 0]);
        try std.testing.expectEqual(@as(u8, 20), pixels[off + 1]);
        try std.testing.expectEqual(@as(u8, 30), pixels[off + 2]);
    }
}

test "work dispatcher dynamic work-stealing claimDynamic" {
    // 1. Empty tasks
    var disp_empty = WorkDispatcher.init(0);
    try std.testing.expect(disp_empty.claimDynamic(4) == null);

    // 2. Dynamic sizing and full coverage test across CPU workers
    const total: u32 = 250;
    var disp = WorkDispatcher.init(total);
    var claimed_total: u32 = 0;

    while (disp.claimDynamic(8)) |batch| {
        try std.testing.expect(batch.count > 0);
        try std.testing.expectEqual(claimed_total, batch.start);
        claimed_total += batch.count;
    }

    try std.testing.expectEqual(total, claimed_total);
    try std.testing.expectEqual(total, disp.next_task_idx.load(.monotonic));
}

test "worker context and pool ensureDimensions resize across pages" {
    var prast = try ParallelRasterizer.init(std.testing.allocator, std.testing.io, 0, 0);
    defer prast.deinit();

    // Page 1: 32x32
    try prast.ensureDimensions(32, 32);
    try std.testing.expect(prast.width == 32);

    const pix32 = try std.testing.allocator.alloc(u8, 32 * 32 * 3);
    defer std.testing.allocator.free(pix32);
    try prast.renderPageRange(&[_]DrawCommand{}, pix32, 0, 32);

    // Page 2: 128x64 (growth)
    try prast.ensureDimensions(128, 64);
    try std.testing.expect(prast.width == 128);

    const pix128 = try std.testing.allocator.alloc(u8, 128 * 64 * 3);
    defer std.testing.allocator.free(pix128);
    try prast.renderPageRange(&[_]DrawCommand{}, pix128, 0, 64);

    // Page 3: 16x16 (smaller, should not realloc)
    try prast.ensureDimensions(16, 16);
    try std.testing.expect(prast.width == 16);

    const pix16 = try std.testing.allocator.alloc(u8, 16 * 16 * 3);
    defer std.testing.allocator.free(pix16);
    try prast.renderPageRange(&[_]DrawCommand{}, pix16, 0, 16);
}

test "persistent pool multi-worker dispatch, shading edges+clips intersection, and clipped image AA" {
    const alloc = std.testing.allocator;
    var pool = try PersistentPool.init(alloc, std.testing.io, 64, 64, 4);
    defer pool.deinit();

    try std.testing.expectEqual(@as(usize, 4), pool.total_workers);

    const pixels = try alloc.alloc(u8, 64 * 64 * 3);
    defer alloc.free(pixels);

    for (0..3) |_| {
        var disp = WorkDispatcher.init(100);
        var job = JobDesc{
            .dispatcher = &disp,
            .commands = &[_]DrawCommand{},
            .dest_pixels = pixels,
            .base_y = 0,
            .total_scanlines = 64,
            .tile_h = 4,
            .io = std.testing.io,
        };
        try pool.dispatch(&job);
        try std.testing.expectEqual(@as(u32, 100), disp.next_task_idx.load(.monotonic));
    }

    // Verify shading respects BOTH s.edges and s.clips (disjoint edges vs clip => untouched white)
    var rast = try Rasterizer.init(alloc, 16, 16, 16);
    defer rast.deinit(alloc);
    var sh_edges = [_]Edge{
        Edge.init(Point.init(0, 0), Point.init(0, 16)).?,
        Edge.init(Point.init(8, 16), Point.init(8, 0)).?,
    };
    var clip_edges = [_]Edge{
        Edge.init(Point.init(8, 0), Point.init(8, 16)).?,
        Edge.init(Point.init(16, 16), Point.init(16, 0)).?,
    };
    const clips = [_]ClipPath{.{
        .edges = &clip_edges,
        .rule = .non_zero,
        .bbox = .{ .min_x = 8, .min_y = 0, .max_x = 16, .max_y = 16 },
    }};
    const pal = @as([256][3]u8, @splat([3]u8{ 255, 0, 0 }));
    const sh_cmd = DrawCommand{
        .shading = .{
            .p0 = Point.init(0, 0),
            .p1 = Point.init(16, 0),
            .palette = pal,
            .edges = &sh_edges,
            .bbox = .{ .min_x = 0, .min_y = 0, .max_x = 16, .max_y = 16 },
            .clips = &clips,
        },
    };
    try rast.renderBand(0, 16, &.{sh_cmd}, alloc);
    // Pixels in [8..16) are inside clip but outside s.edges ([0..8)) -> must remain white!
    const row8 = rast.getScanline(8);
    try std.testing.expectEqual(@as(u8, 255), row8[12 * 3 + 0]);
    try std.testing.expectEqual(@as(u8, 255), row8[12 * 3 + 1]);
    try std.testing.expectEqual(@as(u8, 255), row8[12 * 3 + 2]);
}

test "image per-pixel soft mask preserves full gradient on 1x1 stretched image" {
    const alloc = std.testing.allocator;
    var rast = try Rasterizer.init(alloc, 100, 10, 10);
    defer rast.deinit(alloc);

    var sm_pal: [256]u8 = undefined;
    for (0..256) |i| sm_pal[i] = @intCast(i);
    const red_1x1 = [_]u8{ 255, 0, 0 };
    const img_cmd = DrawCommand{
        .image = .{
            .data = &red_1x1,
            .width = 1,
            .height = 1,
            .components = 3,
            .inv_matrix = Matrix.init(1.0 / 100.0, 0.0, 0.0, 1.0 / 10.0, 0.0, 0.0),
            .bbox = .{ .min_x = 0, .min_y = 0, .max_x = 100, .max_y = 10 },
            .smask = geom.SoftMask{
                .p0 = Point.init(0, 0),
                .p1 = Point.init(100, 0),
                .palette = sm_pal,
                .ext0 = true,
                .ext1 = true,
            },
        },
    };
    try rast.renderBand(0, 10, &.{img_cmd}, alloc);
    const row = rast.getScanline(5);
    // At x=5 alpha~14 -> nearly white (G high); at x=50 alpha~128 -> mid pink; at x=95 alpha~243 -> nearly pure red (G low)
    const g_left = row[5 * 3 + 1];
    const g_mid = row[50 * 3 + 1];
    const g_right = row[95 * 3 + 1];
    try std.testing.expect(g_left > 220);
    try std.testing.expect(g_mid > 100 and g_mid < 155);
    try std.testing.expect(g_right < 30);
}

test "rasterizer crash guards: Edge.init NaN/Inf/huge and bilinear width > maxInt(i32)" {
    const nan = std.math.nan(f64);
    const inf = std.math.inf(f64);
    try std.testing.expect(Edge.init(Point.init(nan, 0), Point.init(10, 10)) == null);
    try std.testing.expect(Edge.init(Point.init(0, nan), Point.init(10, 10)) == null);
    try std.testing.expect(Edge.init(Point.init(inf, 0), Point.init(10, 10)) == null);
    try std.testing.expect(Edge.init(Point.init(-1e308, 0), Point.init(1e308, 10)) == null);
    try std.testing.expect(Edge.init(Point.init(0, -1e308), Point.init(10, 1e308)) == null);

    // Directly constructed NaN edge must still not panic in intersectX
    const bogus_edge = Edge{ .x0 = nan, .y0 = 0, .x1 = 10, .y1 = 10, .dir = 1, .inv_slope = nan };
    try std.testing.expectEqual(@as(f64, 0.0), bogus_edge.intersectX(5.0));

    // Bilinear sampling with width > maxInt(i32) must not panic on i32 cast
    const tiny = [_]u8{ 10, 20, 30 };
    const huge_dim: u32 = std.math.maxInt(u32);
    const rgb = sampleBilinear(&tiny, huge_dim, huge_dim, 3, 0.5, 0.5);
    try std.testing.expectEqual(@as(u8, 255), rgb[0]);
    const a = sampleAlphaBilinear(&tiny, huge_dim, huge_dim, 0.5, 0.5);
    try std.testing.expectEqual(@as(u8, 255), a);
    // Zero dims / NaN UV must also not panic
    _ = sampleBilinear(&tiny, 0, 0, 3, nan, inf);
    _ = sampleAlphaBilinear(&tiny, 0, 0, nan, inf);

    // Exact idx == maxInt(usize) boundary: idx + c (c=1,2) must NOT overflow usize!
    // width=4294967295, stride=12884901885, y=1431655765, x=2863311530 => row_off + col_off == maxInt(u64)
    const u_edge: f64 = 2863311530.5 / 4294967295.0;
    const rgb_edge = sampleBilinear(&tiny, 4294967295, 1431655766, 3, u_edge, 1.0);
    try std.testing.expectEqual(@as(u8, 255), rgb_edge[0]);

    // Rasterizer.init must reject usize multiplication overflow instead of panicking with SIGABRT
    try std.testing.expectError(error.ImageTooLarge, Rasterizer.init(std.testing.allocator, 4_000_000_000, 4_000_000_000, 4_000_000_000));

    // Unclipped direct shading command (edges.len == 0 and clips.len == 0) must still render across eff_bbox
    {
        var rast = try Rasterizer.init(std.testing.allocator, 8, 8, 8);
        defer rast.deinit(std.testing.allocator);
        const pal = @as([256][3]u8, @splat([3]u8{ 0, 128, 255 }));
        const cmd = DrawCommand{
            .shading = .{
                .p0 = Point.init(0, 0),
                .p1 = Point.init(8, 0),
                .palette = pal,
                .edges = &.{},
                .clips = &.{},
                .bbox = .{ .min_x = 2, .min_y = 2, .max_x = 6, .max_y = 6 },
            },
        };
        try rast.renderBand(0, 8, &.{cmd}, std.testing.allocator);
        const row4 = rast.getScanline(4);
        try std.testing.expectEqual(@as(u8, 0), row4[4 * 3 + 0]);
        try std.testing.expectEqual(@as(u8, 128), row4[4 * 3 + 1]);
        try std.testing.expectEqual(@as(u8, 255), row4[4 * 3 + 2]);
        try std.testing.expectEqual(@as(u8, 255), row4[0]); // Outside bbox stays white
    }
}

test "persistent pool 16-worker contention stress matches single-threaded output" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;
    const w: u32 = 64;
    const h: u32 = 64;

    var edges = [_]Edge{
        Edge.init(Point.init(32, 6), Point.init(58, 30)).?,
        Edge.init(Point.init(58, 30), Point.init(34, 58)).?,
        Edge.init(Point.init(34, 58), Point.init(6, 34)).?,
        Edge.init(Point.init(6, 34), Point.init(32, 6)).?,
    };
    const cmd = DrawCommand{ .fill = .{
        .edges = &edges,
        .color = .{ .r = 30, .g = 120, .b = 210, .a = 255 },
        .rule = .non_zero,
        .bbox = .{ .min_x = 6, .min_y = 6, .max_x = 58, .max_y = 58 },
    } };

    var ref = try Rasterizer.init(alloc, w, h, h);
    defer ref.deinit(alloc);
    try ref.renderBand(0, h, &.{cmd}, alloc);

    var pool = try PersistentPool.init(alloc, io, w, h, 16);
    defer pool.deinit();
    try std.testing.expectEqual(@as(usize, 16), pool.total_workers);

    const out = try alloc.alloc(u8, @as(usize, w) * h * 3);
    defer alloc.free(out);

    for (0..8) |_| {
        @memset(out, 0);
        var disp = WorkDispatcher.init(16);
        var job = JobDesc{
            .dispatcher = &disp,
            .commands = &.{cmd},
            .dest_pixels = out,
            .base_y = 0,
            .total_scanlines = h,
            .tile_h = 4,
            .io = io,
        };
        try pool.dispatch(&job);
        try std.testing.expectEqualSlices(u8, ref.band_pixels, out);
    }
}
