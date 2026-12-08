const std = @import("std");
const geom = @import("geom.zig");
const Point = geom.Point;
const Color = geom.Color;
const Matrix = geom.Matrix;
const BoundingBox = geom.BoundingBox;
const curve = @import("curve.zig");
const Segment = curve.Segment;
const gpu = @import("gpu.zig");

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
        if (@abs(p0.y - p1.y) < 1e-6) return null; // Horizontal edge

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

        const inv_slope = (x1 - x0) / (y1 - y0);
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
        const ix = self.x0 + (y - self.y0) * self.inv_slope;
        return std.math.clamp(ix, @min(self.x0, self.x1), @max(self.x0, self.x1));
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
    },
    image: struct {
        data: []const u8,
        width: u32,
        height: u32,
        components: u8,
        alpha_data: ?[]const u8 = null,
        alpha_width: u32 = 0,
        alpha_height: u32 = 0,
        inv_matrix: Matrix,
        bbox: BoundingBox,
        clips: []const ClipPath = &.{},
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
        overflow: std.ArrayListUnmanaged(T) = .{},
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

        pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
            self.overflow.deinit(allocator);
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
            const pat24: [24]u8 = rgb3 ** 8;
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
        const a: u32 = color.a;
        const inv_a: u32 = 255 - a;
        const cr: u32 = color.r;
        const cg: u32 = color.g;
        const cb: u32 = color.b;

        var x = x0;
        while (x < x1) : (x += 1) {
            const off = x * 3;
            row[off] = @truncate((cr * a + @as(u32, row[off]) * inv_a + 128) / 255);
            row[off + 1] = @truncate((cg * a + @as(u32, row[off + 1]) * inv_a + 128) / 255);
            row[off + 2] = @truncate((cb * a + @as(u32, row[off + 2]) * inv_a + 128) / 255);
        }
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
        const eff_a: u32 = (@as(u32, ca) * cov_clamped + 128) >> 8;
        if (eff_a == 0) continue;

        const off = x * 3;
        if (eff_a >= 255) {
            row[off] = cr;
            row[off + 1] = cg;
            row[off + 2] = cb;
        } else {
            const inv_a: u32 = 255 - eff_a;
            row[off] = @truncate((@as(u32, cr) * eff_a + @as(u32, row[off]) * inv_a + 128) / 255);
            row[off + 1] = @truncate((@as(u32, cg) * eff_a + @as(u32, row[off + 1]) * inv_a + 128) / 255);
            row[off + 2] = @truncate((@as(u32, cb) * eff_a + @as(u32, row[off + 2]) * inv_a + 128) / 255);
        }
    }
}

pub const CACHE_LINE_SIZE: usize = 64;

pub const WorkerType = enum {
    cpu,
    gpu,
};

pub const WorkerContext = struct {
    cov: []u16,
    sub_intersections: [8]SmallList(Intersection, 64),
    arena: std.heap.ArenaAllocator,
    thread_id: usize,
    _align_pad: [CACHE_LINE_SIZE]u8 align(CACHE_LINE_SIZE) = undefined,

    pub fn init(allocator: std.mem.Allocator, width: u32, thread_id: usize) !WorkerContext {
        const initial_w = @max(width, 1);
        const cov = try allocator.alloc(u16, initial_w);
        @memset(cov, 0);
        return .{
            .cov = cov,
            .sub_intersections = [_]SmallList(Intersection, 64){.{}} ** 8,
            .arena = std.heap.ArenaAllocator.init(allocator),
            .thread_id = thread_id,
        };
    }

    pub fn deinit(self: *WorkerContext, allocator: std.mem.Allocator) void {
        allocator.free(self.cov);
        self.arena.deinit();
    }

    pub inline fn resetScratchpad(self: *WorkerContext) void {
        for (&self.sub_intersections) |*list| {
            list.overflow = .{};
            list.len = 0;
        }
        _ = self.arena.reset(.retain_capacity);
    }

    pub fn ensureWidth(self: *WorkerContext, allocator: std.mem.Allocator, new_width: u32) !void {
        if (new_width > self.cov.len) {
            allocator.free(self.cov);
            self.cov = try allocator.alloc(u16, new_width);
        }
        @memset(self.cov, 0);
    }
};

pub const WorkDispatcher = struct {
    next_task_idx: std.atomic.Value(u32),
    total_tasks: u32,
    batch_size: u32,

    pub fn init(total_tasks: u32, batch_size: u32) WorkDispatcher {
        return .{
            .next_task_idx = std.atomic.Value(u32).init(0),
            .total_tasks = total_tasks,
            .batch_size = batch_size,
        };
    }

    pub fn claimBatch(self: *WorkDispatcher) ?struct { start: u32, count: u32 } {
        return self.claimBatchSize(self.batch_size);
    }

    pub fn claimBatchSize(self: *WorkDispatcher, batch: u32) ?struct { start: u32, count: u32 } {
        const safe_batch = @max(1, batch);
        const start = self.next_task_idx.fetchAdd(safe_batch, .monotonic);
        if (start >= self.total_tasks) return null;
        const count = @min(safe_batch, self.total_tasks - start);
        return .{ .start = start, .count = count };
    }

    pub fn claimDynamic(
        self: *WorkDispatcher,
        worker_type: WorkerType,
        total_workers: usize,
    ) ?struct { start: u32, count: u32 } {
        var cur = self.next_task_idx.load(.monotonic);
        while (cur < self.total_tasks) {
            const remaining = self.total_tasks - cur;
            const batch: u32 = switch (worker_type) {
                .gpu => @min(1024, @max(1, remaining / 2)),
                .cpu => @min(16, @max(1, remaining / @as(u32, @intCast(@max(1, total_workers * 2))))),
            };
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

    var spans_a = SmallList(Span, 32){};
    var spans_b = SmallList(Span, 32){};
    var clip_spans = SmallList(Span, 32){};
    var clip_intersections = SmallList(Intersection, 64){};

    for (commands) |cmd| {
        switch (cmd) {
            .fill => |f| {
                var eff_bbox = f.bbox;
                for (f.clips) |c| eff_bbox = eff_bbox.intersect(c.bbox);
                if (eff_bbox.isEmpty() or !eff_bbox.overlapsY(y_start_f, y_end_f)) continue;

                const y_min = @max(y_start, @as(u32, @intFromFloat(@max(0.0, @floor(eff_bbox.min_y)))));
                const y_max = @min(y_end, @as(u32, @intFromFloat(@min(h_f, @ceil(eff_bbox.max_y)))));

                var y = y_min;
                while (y < y_max) : (y += 1) {
                    const y_f = @as(f64, @floatFromInt(y));
                    const y_next_f = @as(f64, @floatFromInt(y + 1));

                    for (&ctx.sub_intersections) |*list| {
                        list.clear();
                    }

                    const sub_y = [_]f64{
                        y_f + (1.0 / 16.0),
                        y_f + (3.0 / 16.0),
                        y_f + (5.0 / 16.0),
                        y_f + (7.0 / 16.0),
                        y_f + (9.0 / 16.0),
                        y_f + (11.0 / 16.0),
                        y_f + (13.0 / 16.0),
                        y_f + (15.0 / 16.0),
                    };

                    for (f.edges) |edge| {
                        if (edge.y0 >= y_next_f) break;
                        if (edge.y1 <= y_f) continue;

                        inline for (sub_y, 0..) |sy, k| {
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

                        if (f.clips.len == 0) {
                            for (items) |ix| {
                                const was_inside = if (f.rule == .non_zero) (winding != 0) else inside;
                                winding += ix.dir;
                                inside = !inside;
                                const is_inside = if (f.rule == .non_zero) (winding != 0) else inside;

                                if (!was_inside and is_inside) {
                                    span_start = ix.x;
                                } else if (was_inside and !is_inside) {
                                    const span_end = ix.x;
                                    const x0 = std.math.clamp(span_start, 0.0, w_f);
                                    const x1 = std.math.clamp(span_end, 0.0, w_f);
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
                                const was_inside = if (f.rule == .non_zero) (winding != 0) else inside;
                                winding += ix.dir;
                                inside = !inside;
                                const is_inside = if (f.rule == .non_zero) (winding != 0) else inside;

                                if (!was_inside and is_inside) {
                                    span_start = ix.x;
                                } else if (was_inside and !is_inside) {
                                    const span_end = ix.x;
                                    const x0 = std.math.clamp(span_start, 0.0, w_f);
                                    const x1 = std.math.clamp(span_end, 0.0, w_f);
                                    if (x1 > x0) {
                                        try spans_a.append(arena_alloc, .{ .x0 = x0, .x1 = x1 });
                                    }
                                }
                            }
                            if (spans_a.len > 0) {
                                try clipSpansWithClips(&spans_a, &spans_b, &clip_spans, &clip_intersections, f.clips, sub_y[k], w_f, arena_alloc);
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

                    if (min_mod_x < max_mod_x) {
                        const row_in_dest = y - base_y;
                        const row_offset = @as(usize, row_in_dest) * @as(usize, width) * 3;
                        const row_pixels = dest_pixels[row_offset .. row_offset + @as(usize, width) * 3];
                        blendCoverage(cov, width, row_pixels, min_mod_x, max_mod_x, f.color);
                    }
                }
            },
            .image => |img| {
                var eff_bbox = img.bbox;
                for (img.clips) |c| eff_bbox = eff_bbox.intersect(c.bbox);
                if (eff_bbox.isEmpty() or !eff_bbox.overlapsY(y_start_f, y_end_f)) continue;

                const y_min = @max(y_start, @as(u32, @intFromFloat(@max(0.0, @floor(eff_bbox.min_y)))));
                const y_max = @min(y_end, @as(u32, @intFromFloat(@min(h_f, @ceil(eff_bbox.max_y)))));

                var y = y_min;
                while (y < y_max) : (y += 1) {
                    const row_in_dest = y - base_y;
                    const row_offset = @as(usize, row_in_dest) * @as(usize, width) * 3;
                    const row_pixels = dest_pixels[row_offset .. row_offset + @as(usize, width) * 3];

                    const scan_y = @as(f64, @floatFromInt(y)) + 0.5;

                    if (img.clips.len == 0) {
                        const min_x_i: usize = @intFromFloat(std.math.clamp(img.bbox.min_x, 0.0, w_f));
                        const max_x_i: usize = @min(@as(usize, width), @as(usize, @intFromFloat(@ceil(std.math.clamp(img.bbox.max_x, 0.0, w_f)))));

                        var x = min_x_i;
                        while (x < max_x_i) : (x += 1) {
                            const p = Point.init(@as(f64, @floatFromInt(x)) + 0.5, scan_y);
                            const tex_p = img.inv_matrix.transformPoint(p);

                            if (tex_p.x >= -1e-6 and tex_p.x <= 1.0 + 1e-6 and tex_p.y >= -1e-6 and tex_p.y <= 1.0 + 1e-6) {
                                const u = std.math.clamp(tex_p.x, 0.0, 1.0);
                                const v = std.math.clamp(tex_p.y, 0.0, 1.0);
                                const sampled = sampleBilinear(img.data, img.width, img.height, img.components, u, v);
                                const alpha: u8 = if (img.alpha_data) |a_buf|
                                    sampleAlphaBilinear(a_buf, img.alpha_width, img.alpha_height, u, v)
                                else
                                    255;

                                const px_offset = x * 3;
                                if (alpha == 255) {
                                    row_pixels[px_offset + 0] = sampled[0];
                                    row_pixels[px_offset + 1] = sampled[1];
                                    row_pixels[px_offset + 2] = sampled[2];
                                } else if (alpha > 1) {
                                    const a = @as(u32, alpha);
                                    const inv_a = 255 - a;
                                    row_pixels[px_offset + 0] = @truncate((@as(u32, sampled[0]) * a + @as(u32, row_pixels[px_offset + 0]) * inv_a + 128) / 255);
                                    row_pixels[px_offset + 1] = @truncate((@as(u32, sampled[1]) * a + @as(u32, row_pixels[px_offset + 1]) * inv_a + 128) / 255);
                                    row_pixels[px_offset + 2] = @truncate((@as(u32, sampled[2]) * a + @as(u32, row_pixels[px_offset + 2]) * inv_a + 128) / 255);
                                }
                            }
                        }
                    } else {
                        spans_a.clear();
                        const init_x0 = std.math.clamp(img.bbox.min_x, 0.0, w_f);
                        const init_x1 = std.math.clamp(img.bbox.max_x, 0.0, w_f);
                        if (init_x1 > init_x0) {
                            try spans_a.append(arena_alloc, .{ .x0 = init_x0, .x1 = init_x1 });
                            try clipSpansWithClips(&spans_a, &spans_b, &clip_spans, &clip_intersections, img.clips, scan_y, w_f, arena_alloc);

                            for (spans_a.slice()) |sp| {
                                const min_x_i: usize = @intFromFloat(sp.x0);
                                const max_x_i: usize = @min(@as(usize, width), @as(usize, @intFromFloat(@ceil(sp.x1))));
                                var x = min_x_i;
                                while (x < max_x_i) : (x += 1) {
                                    const p = Point.init(@as(f64, @floatFromInt(x)) + 0.5, scan_y);
                                    const tex_p = img.inv_matrix.transformPoint(p);

                                    if (tex_p.x >= -1e-6 and tex_p.x <= 1.0 + 1e-6 and tex_p.y >= -1e-6 and tex_p.y <= 1.0 + 1e-6) {
                                        const u = std.math.clamp(tex_p.x, 0.0, 1.0);
                                        const v = std.math.clamp(tex_p.y, 0.0, 1.0);
                                        const sampled = sampleBilinear(img.data, img.width, img.height, img.components, u, v);
                                        const alpha: u8 = if (img.alpha_data) |a_buf|
                                            sampleAlphaBilinear(a_buf, img.alpha_width, img.alpha_height, u, v)
                                        else
                                            255;

                                        const px_offset = x * 3;
                                        if (alpha == 255) {
                                            row_pixels[px_offset + 0] = sampled[0];
                                            row_pixels[px_offset + 1] = sampled[1];
                                            row_pixels[px_offset + 2] = sampled[2];
                                        } else if (alpha > 1) {
                                            const a = @as(u32, alpha);
                                            const inv_a = 255 - a;
                                            row_pixels[px_offset + 0] = @truncate((@as(u32, sampled[0]) * a + @as(u32, row_pixels[px_offset + 0]) * inv_a + 128) / 255);
                                            row_pixels[px_offset + 1] = @truncate((@as(u32, sampled[1]) * a + @as(u32, row_pixels[px_offset + 1]) * inv_a + 128) / 255);
                                            row_pixels[px_offset + 2] = @truncate((@as(u32, sampled[2]) * a + @as(u32, row_pixels[px_offset + 2]) * inv_a + 128) / 255);
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            },
            .shading => |s| {
                var eff_bbox = s.bbox;
                for (s.clips) |c| eff_bbox = eff_bbox.intersect(c.bbox);
                if (eff_bbox.isEmpty() or !eff_bbox.overlapsY(y_start_f, y_end_f)) continue;

                const y_min = @max(y_start, @as(u32, @intFromFloat(@max(0.0, @floor(eff_bbox.min_y)))));
                const y_max = @min(y_end, @as(u32, @intFromFloat(@min(h_f, @ceil(eff_bbox.max_y)))));

                const vx = s.p1.x - s.p0.x;
                const vy = s.p1.y - s.p0.y;
                const v_len_sq = vx * vx + vy * vy;
                const inv_v_len_sq = if (v_len_sq > 1e-12) 1.0 / v_len_sq else 0.0;

                var y = y_min;
                while (y < y_max) : (y += 1) {
                    const y_f = @as(f64, @floatFromInt(y));
                    const y_next_f = @as(f64, @floatFromInt(y + 1));

                    for (&ctx.sub_intersections) |*list| {
                        list.clear();
                    }

                    const sub_y = [_]f64{
                        y_f + (1.0 / 16.0),
                        y_f + (3.0 / 16.0),
                        y_f + (5.0 / 16.0),
                        y_f + (7.0 / 16.0),
                        y_f + (9.0 / 16.0),
                        y_f + (11.0 / 16.0),
                        y_f + (13.0 / 16.0),
                        y_f + (15.0 / 16.0),
                    };

                    var min_mod_x: usize = width;
                    var max_mod_x: usize = 0;

                    if (s.clips.len == 0) {
                        for (s.edges) |edge| {
                            if (edge.y0 >= y_next_f) break;
                            if (edge.y1 <= y_f) continue;

                            inline for (sub_y, 0..) |sy, k| {
                                if (sy >= edge.y0 and sy < edge.y1) {
                                    const ix = edge.intersectX(sy);
                                    try ctx.sub_intersections[k].append(arena_alloc, .{ .x = ix, .dir = edge.dir });
                                }
                            }
                        }

                        for (0..8) |k| {
                            const items = ctx.sub_intersections[k].slice();
                            if (items.len < 2) continue;

                            sortIntersections(items);

                            var winding: i32 = 0;
                            var inside = false;
                            var span_start: f64 = 0.0;

                            for (items) |ix| {
                                const was_inside = if (s.rule == .non_zero) (winding != 0) else inside;
                                winding += ix.dir;
                                inside = !inside;
                                const is_inside = if (s.rule == .non_zero) (winding != 0) else inside;

                                if (!was_inside and is_inside) {
                                    span_start = ix.x;
                                } else if (was_inside and !is_inside) {
                                    const span_end = ix.x;
                                    const x0 = std.math.clamp(span_start, 0.0, w_f);
                                    const x1 = std.math.clamp(span_end, 0.0, w_f);
                                    if (x1 > x0) {
                                        accumulateSpan(cov, width, x0, x1, 32);
                                        const x0_int = @as(usize, @intFromFloat(x0));
                                        const x1_ceil = @min(@as(usize, width), @as(usize, @intFromFloat(@ceil(x1))));
                                        if (x0_int < min_mod_x) min_mod_x = x0_int;
                                        if (x1_ceil > max_mod_x) max_mod_x = x1_ceil;
                                    }
                                }
                            }
                        }
                    } else {
                        for (0..8) |k| {
                            try computeSpansFromEdges(s.clips[0].edges, s.clips[0].rule, sub_y[k], w_f, &clip_intersections, &spans_a, arena_alloc);
                            if (spans_a.len > 0) {
                                if (s.clips.len > 1) {
                                    try clipSpansWithClips(&spans_a, &spans_b, &clip_spans, &clip_intersections, s.clips[1..], sub_y[k], w_f, arena_alloc);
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

                            if (t < 0.0 and !s.extend0) continue;
                            if (t > 1.0 and !s.extend1) continue;

                            const t_clamped = std.math.clamp(t, 0.0, 1.0);
                            const pal_idx: usize = @intFromFloat(t_clamped * 255.0 + 0.5);
                            const rgb = s.palette[pal_idx];

                            const cov_clamped: u32 = @min(256, raw_cov);
                            var a = (@as(u32, s.alpha) * cov_clamped + 128) >> 8;
                            if (s.smask) |sm| {
                                const sm_lum = sm.sample(Point.init(px, py));
                                a = (a * @as(u32, sm_lum) + 128) >> 8;
                            }
                            if (a == 0) continue;

                            const px_offset = x * 3;
                            if (a >= 255) {
                                row_pixels[px_offset + 0] = rgb[0];
                                row_pixels[px_offset + 1] = rgb[1];
                                row_pixels[px_offset + 2] = rgb[2];
                            } else {
                                const inv_a = 256 - a;
                                const dest_r = row_pixels[px_offset + 0];
                                const dest_g = row_pixels[px_offset + 1];
                                const dest_b = row_pixels[px_offset + 2];
                                row_pixels[px_offset + 0] = @truncate((@as(u32, rgb[0]) * a + @as(u32, dest_r) * inv_a + 128) >> 8);
                                row_pixels[px_offset + 1] = @truncate((@as(u32, rgb[1]) * a + @as(u32, dest_g) * inv_a + 128) >> 8);
                                row_pixels[px_offset + 2] = @truncate((@as(u32, rgb[2]) * a + @as(u32, dest_b) * inv_a + 128) >> 8);
                            }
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
        const band_bytes = @as(usize, width) * @as(usize, band_height) * 3;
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
            .sub_intersections = [_]SmallList(Intersection, 64){.{}} ** 8,
        };
    }

    pub fn deinit(self: *Rasterizer, allocator: std.mem.Allocator) void {
        allocator.free(self.band_pixels);
        allocator.free(self.cov);
    }

    pub fn clearBand(self: *Rasterizer) void {
        @memset(self.band_pixels, 255);
    }

    pub fn renderBand(
        self: *Rasterizer,
        band_y_start: u32,
        band_y_end: u32,
        commands: []const DrawCommand,
        allocator: std.mem.Allocator,
    ) !void {
        _ = allocator;
        var wctx = WorkerContext{
            .cov = self.cov,
            .sub_intersections = self.sub_intersections,
            .arena = std.heap.ArenaAllocator.init(std.heap.page_allocator),
            .thread_id = 0,
        };
        defer wctx.arena.deinit();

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

pub const WorkerDesc = struct {
    worker_type: WorkerType,
    gpu_index: usize = 0,
};

pub const JobDesc = struct {
    dispatcher: *WorkDispatcher,
    commands: []const DrawCommand,
    dest_pixels: []u8,
    base_y: u32,
    total_scanlines: u32,
    tile_h: u32,
};

pub const PersistentPool = struct {
    mutex: std.Thread.Mutex = .{},
    cond: std.Thread.Condition = .{},
    done_cond: std.Thread.Condition = .{},
    current_job: ?*const JobDesc = null,
    job_generation: u64 = 0,
    remaining_workers: usize = 0,
    shutdown: bool = false,
    threads: []?std.Thread,
    worker_descs: []WorkerDesc,
    workers: []align(64) WorkerContext,
    total_workers: usize,
    num_cpu_workers: usize,
    num_gpu_workers: usize,
    width: u32,
    height: u32,
    allocator: std.mem.Allocator,

    pub fn init(
        allocator: std.mem.Allocator,
        width: u32,
        height: u32,
        num_cpu_threads: usize,
        num_gpu_devices: usize,
    ) !*PersistentPool {
        const self = try allocator.create(PersistentPool);
        errdefer allocator.destroy(self);

        const total_workers = num_cpu_threads + num_gpu_devices;
        const workers = try allocator.alignedAlloc(WorkerContext, std.mem.Alignment.@"64", total_workers);
        var workers_initialized: usize = 0;
        errdefer {
            for (0..workers_initialized) |idx| {
                workers[idx].deinit(allocator);
            }
            allocator.free(workers);
        }

        for (workers, 0..) |*w, i| {
            w.* = try WorkerContext.init(allocator, width, i);
            workers_initialized += 1;
        }

        const threads = try allocator.alloc(?std.Thread, total_workers);
        errdefer allocator.free(threads);
        @memset(threads, null);

        const worker_descs = try allocator.alloc(WorkerDesc, total_workers);
        errdefer allocator.free(worker_descs);

        self.* = PersistentPool{
            .workers = workers,
            .threads = threads,
            .worker_descs = worker_descs,
            .total_workers = total_workers,
            .num_cpu_workers = num_cpu_threads,
            .num_gpu_workers = num_gpu_devices,
            .width = width,
            .height = height,
            .allocator = allocator,
        };

        self.worker_descs[0] = .{ .worker_type = .cpu };
        for (1..num_cpu_threads) |i| {
            self.worker_descs[i] = .{ .worker_type = .cpu };
        }
        for (0..num_gpu_devices) |g_idx| {
            const w_idx = num_cpu_threads + g_idx;
            self.worker_descs[w_idx] = .{ .worker_type = .gpu, .gpu_index = g_idx };
        }

        // Spawn persistent background threads (indices 1 .. total_workers - 1)
        for (1..total_workers) |i| {
            self.threads[i] = std.Thread.spawn(.{}, workerThreadMain, .{ self, i }) catch |err| {
                self.mutex.lock();
                self.shutdown = true;
                self.cond.broadcast();
                self.mutex.unlock();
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
        self.mutex.lock();
        self.shutdown = true;
        self.cond.broadcast();
        self.mutex.unlock();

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
        self.allocator.free(self.worker_descs);

        const alloc = self.allocator;
        alloc.destroy(self);
    }

    pub fn ensureDimensions(self: *PersistentPool, new_width: u32, new_height: u32) !void {
        self.mutex.lock();
        defer self.mutex.unlock();

        self.width = new_width;
        self.height = new_height;
        for (self.workers) |*w| {
            try w.ensureWidth(self.allocator, new_width);
            w.resetScratchpad();
        }
    }

    fn workerThreadMain(self: *PersistentPool, worker_idx: usize) void {
        var last_gen: u64 = 0;
        while (true) {
            self.mutex.lock();
            while (self.job_generation == last_gen and !self.shutdown) {
                self.cond.wait(&self.mutex);
            }
            if (self.shutdown) {
                self.mutex.unlock();
                break;
            }
            last_gen = self.job_generation;
            const job = self.current_job.?;
            self.mutex.unlock();

            self.executeWork(worker_idx, job);

            self.mutex.lock();
            self.remaining_workers -= 1;
            if (self.remaining_workers == 0) {
                self.done_cond.signal();
            }
            self.mutex.unlock();
        }
    }

    pub fn dispatch(self: *PersistentPool, job: *const JobDesc) void {
        if (self.total_workers <= 1) {
            self.executeWork(0, job);
            return;
        }

        self.mutex.lock();
        self.current_job = job;
        self.job_generation +%= 1;
        self.remaining_workers = self.total_workers - 1;
        self.cond.broadcast();
        self.mutex.unlock();

        // Calling thread executes as worker 0
        self.executeWork(0, job);

        // Wait for all persistent workers to finish
        self.mutex.lock();
        while (self.remaining_workers > 0) {
            self.done_cond.wait(&self.mutex);
        }
        self.current_job = null;
        self.mutex.unlock();
    }

    pub fn executeWork(self: *PersistentPool, worker_idx: usize, job: *const JobDesc) void {
        const ctx = &self.workers[worker_idx];
        const desc = self.worker_descs[worker_idx];

        const disp = job.dispatcher;
        const tot_scan = job.total_scanlines;
        const b_y = job.base_y;
        const t_h = job.tile_h;
        const cmds = job.commands;
        const dest = job.dest_pixels;
        const w = self.width;
        const h = self.height;

        while (disp.claimDynamic(desc.worker_type, self.total_workers)) |batch| {
            var t_idx: u32 = batch.start;
            const t_end = batch.start + batch.count;
            while (t_idx < t_end) : (t_idx += 1) {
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
                ) catch {};
            }
        }

        // Retain scratchpad capacity for zero heap allocation in hot loop
        ctx.resetScratchpad();
    }
};

pub const ParallelRasterizer = struct {
    width: u32,
    height: u32,
    num_threads: usize,
    pool: *PersistentPool,
    pipe: gpu.HeterogeneousPipeline,

    pub fn init(allocator: std.mem.Allocator, width: u32, height: u32) !ParallelRasterizer {
        const cpus = std.Thread.getCpuCount() catch 1;
        const num_cpu_threads = @max(1, cpus);

        var pipe = gpu.HeterogeneousPipeline.init();
        errdefer pipe.deinit();

        const num_gpu_workers = pipe.gpu_count;
        const pool = try PersistentPool.init(allocator, width, height, num_cpu_threads, num_gpu_workers);

        return .{
            .width = width,
            .height = height,
            .num_threads = num_cpu_threads,
            .pool = pool,
            .pipe = pipe,
        };
    }

    pub fn ensureDimensions(self: *ParallelRasterizer, new_width: u32, new_height: u32) !void {
        self.width = new_width;
        self.height = new_height;
        try self.pool.ensureDimensions(new_width, new_height);
    }

    pub fn deinit(self: *ParallelRasterizer) void {
        self.pool.deinit();
        self.pipe.deinit();
    }

    pub fn renderPageRange(
        self: *ParallelRasterizer,
        commands: []const DrawCommand,
        dest_pixels: []u8,
        base_y: u32,
        total_scanlines: u32,
    ) !void {
        const TILE_H: u32 = 16;
        const total_tiles: u32 = (total_scanlines + TILE_H - 1) / TILE_H;
        var dispatcher = WorkDispatcher.init(total_tiles, 2);

        const job = JobDesc{
            .dispatcher = &dispatcher,
            .commands = commands,
            .dest_pixels = dest_pixels,
            .base_y = base_y,
            .total_scanlines = total_scanlines,
            .tile_h = TILE_H,
        };

        self.pool.dispatch(&job);
    }
};

pub inline fn sampleBilinear(img_data: []const u8, width: u32, height: u32, components: u8, u: f64, v: f64) [3]u8 {
    const fx = u * @as(f64, @floatFromInt(width)) - 0.5;
    const fy = v * @as(f64, @floatFromInt(height)) - 0.5;

    const x0 = @as(i32, @intFromFloat(@floor(fx)));
    const y0 = @as(i32, @intFromFloat(@floor(fy)));
    const x1 = x0 + 1;
    const y1 = y0 + 1;

    const sx: f64 = fx - @floor(fx);
    const sy: f64 = fy - @floor(fy);

    const w_max: i32 = @intCast(@max(1, width) - 1);
    const h_max: i32 = @intCast(@max(1, height) - 1);

    const c_x0 = std.math.clamp(x0, 0, w_max);
    const c_x1 = std.math.clamp(x1, 0, w_max);
    const c_y0 = std.math.clamp(y0, 0, h_max);
    const c_y1 = std.math.clamp(y1, 0, h_max);

    const stride = @as(usize, width) * components;
    const idx00 = @as(usize, @intCast(c_y0)) * stride + @as(usize, @intCast(c_x0)) * components;
    const idx10 = @as(usize, @intCast(c_y0)) * stride + @as(usize, @intCast(c_x1)) * components;
    const idx01 = @as(usize, @intCast(c_y1)) * stride + @as(usize, @intCast(c_x0)) * components;
    const idx11 = @as(usize, @intCast(c_y1)) * stride + @as(usize, @intCast(c_x1)) * components;

    const w00 = (1.0 - sx) * (1.0 - sy);
    const w10 = sx * (1.0 - sy);
    const w01 = (1.0 - sx) * sy;
    const w11 = sx * sy;

    var result: [3]u8 = undefined;
    if (components == 1) {
        const v00 = if (idx00 < img_data.len) @as(f64, @floatFromInt(img_data[idx00])) else 255.0;
        const v10 = if (idx10 < img_data.len) @as(f64, @floatFromInt(img_data[idx10])) else 255.0;
        const v01 = if (idx01 < img_data.len) @as(f64, @floatFromInt(img_data[idx01])) else 255.0;
        const v11 = if (idx11 < img_data.len) @as(f64, @floatFromInt(img_data[idx11])) else 255.0;

        const val = v00 * w00 + v10 * w10 + v01 * w01 + v11 * w11;
        const b = @as(u8, @intFromFloat(std.math.clamp(val + 0.5, 0.0, 255.0)));
        result[0] = b;
        result[1] = b;
        result[2] = b;
    } else {
        inline for (0..3) |c| {
            const v00 = if (idx00 + c < img_data.len) @as(f64, @floatFromInt(img_data[idx00 + c])) else 255.0;
            const v10 = if (idx10 + c < img_data.len) @as(f64, @floatFromInt(img_data[idx10 + c])) else 255.0;
            const v01 = if (idx01 + c < img_data.len) @as(f64, @floatFromInt(img_data[idx01 + c])) else 255.0;
            const v11 = if (idx11 + c < img_data.len) @as(f64, @floatFromInt(img_data[idx11 + c])) else 255.0;

            const val = v00 * w00 + v10 * w10 + v01 * w01 + v11 * w11;
            result[c] = @as(u8, @intFromFloat(std.math.clamp(val + 0.5, 0.0, 255.0)));
        }
    }
    return result;
}

pub inline fn sampleAlphaBilinear(alpha_data: []const u8, width: u32, height: u32, u: f64, v: f64) u8 {
    if (alpha_data.len == 0 or width == 0 or height == 0) return 255;
    const fx = u * @as(f64, @floatFromInt(width)) - 0.5;
    const fy = v * @as(f64, @floatFromInt(height)) - 0.5;

    const x0 = @as(i32, @intFromFloat(@floor(fx)));
    const y0 = @as(i32, @intFromFloat(@floor(fy)));
    const x1 = x0 + 1;
    const y1 = y0 + 1;

    const sx: f64 = fx - @floor(fx);
    const sy: f64 = fy - @floor(fy);

    const w_max: i32 = @intCast(@max(1, width) - 1);
    const h_max: i32 = @intCast(@max(1, height) - 1);

    const c_x0 = std.math.clamp(x0, 0, w_max);
    const c_x1 = std.math.clamp(x1, 0, w_max);
    const c_y0 = std.math.clamp(y0, 0, h_max);
    const c_y1 = std.math.clamp(y1, 0, h_max);

    const stride = @as(usize, width);
    const idx00 = @as(usize, @intCast(c_y0)) * stride + @as(usize, @intCast(c_x0));
    const idx10 = @as(usize, @intCast(c_y0)) * stride + @as(usize, @intCast(c_x1));
    const idx01 = @as(usize, @intCast(c_y1)) * stride + @as(usize, @intCast(c_x0));
    const idx11 = @as(usize, @intCast(c_y1)) * stride + @as(usize, @intCast(c_x1));

    const w00 = (1.0 - sx) * (1.0 - sy);
    const w10 = sx * (1.0 - sy);
    const w01 = (1.0 - sx) * sy;
    const w11 = sx * sy;

    const v00 = if (idx00 < alpha_data.len) @as(f64, @floatFromInt(alpha_data[idx00])) else 255.0;
    const v10 = if (idx10 < alpha_data.len) @as(f64, @floatFromInt(alpha_data[idx10])) else 255.0;
    const v01 = if (idx01 < alpha_data.len) @as(f64, @floatFromInt(alpha_data[idx01])) else 255.0;
    const v11 = if (idx11 < alpha_data.len) @as(f64, @floatFromInt(alpha_data[idx11])) else 255.0;

    const val = v00 * w00 + v10 * w10 + v01 * w01 + v11 * w11;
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
        0, 0, 255,   0, 0, 255,
        0, 0, 255,   0, 0, 255,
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
    var prast = try ParallelRasterizer.init(std.testing.allocator, w, h);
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

    var prast = try ParallelRasterizer.init(std.testing.allocator, w, h);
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
    var disp_empty = WorkDispatcher.init(0, 4);
    try std.testing.expect(disp_empty.claimDynamic(.cpu, 4) == null);
    try std.testing.expect(disp_empty.claimDynamic(.gpu, 4) == null);

    // 2. Dynamic sizing and coverage test across CPU and GPU workers
    const total: u32 = 250;
    var disp = WorkDispatcher.init(total, 4);
    var claimed_total: u32 = 0;
    var turn: usize = 0;

    while (true) {
        const wtype: WorkerType = if (turn % 2 == 0) .gpu else .cpu;
        const batch = disp.claimDynamic(wtype, 8) orelse break;
        try std.testing.expect(batch.count > 0);
        try std.testing.expectEqual(claimed_total, batch.start);
        claimed_total += batch.count;
        turn += 1;
    }

    try std.testing.expectEqual(total, claimed_total);
    try std.testing.expectEqual(total, disp.next_task_idx.load(.monotonic));
}

test "worker context and pool ensureDimensions resize across pages" {
    var prast = try ParallelRasterizer.init(std.testing.allocator, 0, 0);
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

test "persistent pool heterogeneous simulated workers" {
    // 4 CPU workers + 2 GPU workers = 6 total workers
    var pool = try PersistentPool.init(std.testing.allocator, 64, 64, 4, 2);
    defer pool.deinit();

    try std.testing.expectEqual(@as(usize, 6), pool.total_workers);
    try std.testing.expectEqual(@as(usize, 4), pool.num_cpu_workers);
    try std.testing.expectEqual(@as(usize, 2), pool.num_gpu_workers);

    const pixels = try std.testing.allocator.alloc(u8, 64 * 64 * 3);
    defer std.testing.allocator.free(pixels);

    for (0..3) |_| {
        var disp = WorkDispatcher.init(100, 2);
        const job = JobDesc{
            .dispatcher = &disp,
            .commands = &[_]DrawCommand{},
            .dest_pixels = pixels,
            .base_y = 0,
            .total_scanlines = 64,
            .tile_h = 4,
        };
        pool.dispatch(&job);
        try std.testing.expectEqual(@as(u32, 100), disp.next_task_idx.load(.monotonic));
    }
}




