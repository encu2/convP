const std = @import("std");

pub const Point = struct {
    x: f64,
    y: f64,

    pub fn init(x: f64, y: f64) Point {
        return .{ .x = x, .y = y };
    }

    pub fn distance(self: Point, other: Point) f64 {
        const dx = self.x - other.x;
        const dy = self.y - other.y;
        return @sqrt(dx * dx + dy * dy);
    }
};

pub inline fn safeClamp01(v: f64) f64 {
    return if (std.math.isFinite(v)) std.math.clamp(v, 0.0, 1.0) else 0.0;
}

pub const Color = struct {
    r: u8 = 0,
    g: u8 = 0,
    b: u8 = 0,
    a: u8 = 255,

    pub const black = Color{ .r = 0, .g = 0, .b = 0, .a = 255 };

    pub fn fromRgb(r: u8, g: u8, b: u8) Color {
        return .{ .r = r, .g = g, .b = b, .a = 255 };
    }

    pub fn fromRgbFloat(r: f64, g: f64, b: f64) Color {
        return .{
            .r = @intFromFloat(safeClamp01(r) * 255.0 + 0.5),
            .g = @intFromFloat(safeClamp01(g) * 255.0 + 0.5),
            .b = @intFromFloat(safeClamp01(b) * 255.0 + 0.5),
            .a = 255,
        };
    }

    pub fn fromCmykFloat(c: f64, m: f64, y: f64, k: f64) Color {
        const rgb = cmykToRgbFloat(c, m, y, k);
        return .{ .r = rgb[0], .g = rgb[1], .b = rgb[2], .a = 255 };
    }
};

/// Exact rounded integer multiply-divide by 255: round(a * b / 255.0).
/// Unlike `(a * b + 128) >> 8` (which gives 254 for 255 * 255), this is exact
/// for all 65,536 pairs in [0, 255] x [0, 255] with zero hardware division.
pub inline fn mulAlpha255(a: u8, b: u8) u8 {
    const t: u32 = @as(u32, a) * @as(u32, b) + 128;
    return @truncate((t + (t >> 8)) >> 8);
}

/// Exact alpha-over blend for a single channel: round((src * alpha + dst * (255 - alpha)) / 255.0).
pub inline fn blendChannel255(src: u8, dst: u8, alpha: u8) u8 {
    const a: u32 = alpha;
    const inv_a: u32 = 255 - a;
    const t: u32 = @as(u32, src) * a + @as(u32, dst) * inv_a + 128;
    return @truncate((t + (t >> 8)) >> 8);
}

pub inline fn cmykToRgbFloat(c: f64, m: f64, y: f64, k: f64) [3]u8 {
    const clamp = std.math.clamp;
    const c_c = safeClamp01(c);
    const m_c = safeClamp01(m);
    const y_c = safeClamp01(y);
    const k_c = safeClamp01(k);

    const r = 255.0 +
        c_c * (-4.387 * c_c + 54.486 * m_c + 18.823 * y_c + 212.257 * k_c - 285.233) +
        m_c * (1.715 * m_c - 5.610 * y_c - 17.874 * k_c - 5.497) +
        y_c * (-2.522 * y_c - 21.249 * k_c + 17.512) +
        k_c * (-21.861 * k_c - 189.482);

    const g = 255.0 +
        c_c * (8.841 * c_c + 60.118 * m_c + 6.871 * y_c + 31.159 * k_c - 79.297) +
        m_c * (-15.310 * m_c + 17.575 * y_c + 131.353 * k_c - 190.945) +
        y_c * (4.444 * y_c + 9.863 * k_c - 24.867) +
        k_c * (-20.737 * k_c - 187.805);

    const b = 255.0 +
        c_c * (0.884 * c_c + 8.079 * m_c + 30.900 * y_c - 0.239 * k_c - 14.184) +
        m_c * (10.496 * m_c + 63.024 * y_c + 50.607 * k_c - 112.239) +
        y_c * (0.033 * y_c + 115.604 * k_c - 193.582) +
        k_c * (-22.338 * k_c - 180.126);

    return .{
        @as(u8, @intFromFloat(clamp(r + 0.5, 0.0, 255.0))),
        @as(u8, @intFromFloat(clamp(g + 0.5, 0.0, 255.0))),
        @as(u8, @intFromFloat(clamp(b + 0.5, 0.0, 255.0))),
    };
}

pub inline fn cmykBytesToRgb(c: u8, m: u8, y: u8, k: u8) [3]u8 {
    const inv255: f64 = 1.0 / 255.0;
    return cmykToRgbFloat(
        @as(f64, @floatFromInt(c)) * inv255,
        @as(f64, @floatFromInt(m)) * inv255,
        @as(f64, @floatFromInt(y)) * inv255,
        @as(f64, @floatFromInt(k)) * inv255,
    );
}

/// 2D Affine Transformation Matrix
/// [ a  b  0 ]
/// [ c  d  0 ]
/// [ e  f  1 ]
pub const Matrix = struct {
    a: f64 = 1.0,
    b: f64 = 0.0,
    c: f64 = 0.0,
    d: f64 = 1.0,
    e: f64 = 0.0,
    f: f64 = 0.0,

    pub const identity = Matrix{};

    pub fn init(a: f64, b: f64, c: f64, d: f64, e: f64, f: f64) Matrix {
        return .{ .a = a, .b = b, .c = c, .d = d, .e = e, .f = f };
    }

    pub fn initTranslate(tx: f64, ty: f64) Matrix {
        return .{ .a = 1.0, .b = 0.0, .c = 0.0, .d = 1.0, .e = tx, .f = ty };
    }

    pub fn multiply(self: Matrix, other: Matrix) Matrix {
        return .{
            .a = self.a * other.a + self.b * other.c,
            .b = self.a * other.b + self.b * other.d,
            .c = self.c * other.a + self.d * other.c,
            .d = self.c * other.b + self.d * other.d,
            .e = self.e * other.a + self.f * other.c + other.e,
            .f = self.e * other.b + self.f * other.d + other.f,
        };
    }

    pub fn transformPoint(self: Matrix, p: Point) Point {
        return .{
            .x = self.a * p.x + self.c * p.y + self.e,
            .y = self.b * p.x + self.d * p.y + self.f,
        };
    }

    pub fn invert(self: Matrix) ?Matrix {
        const det = self.a * self.d - self.b * self.c;
        if (!std.math.isFinite(det) or @abs(det) < 1e-12) return null;
        const inv_det = 1.0 / det;

        const res = Matrix{
            .a = self.d * inv_det,
            .b = -self.b * inv_det,
            .c = -self.c * inv_det,
            .d = self.a * inv_det,
            .e = (self.c * self.f - self.d * self.e) * inv_det,
            .f = (self.b * self.e - self.a * self.f) * inv_det,
        };
        if (!std.math.isFinite(res.a) or !std.math.isFinite(res.b) or
            !std.math.isFinite(res.c) or !std.math.isFinite(res.d) or
            !std.math.isFinite(res.e) or !std.math.isFinite(res.f))
        {
            return null;
        }
        return res;
    }
};

pub const BoundingBox = struct {
    min_x: f64 = std.math.inf(f64),
    min_y: f64 = std.math.inf(f64),
    max_x: f64 = -std.math.inf(f64),
    max_y: f64 = -std.math.inf(f64),

    pub fn includePoint(self: *BoundingBox, p: Point) void {
        if (!std.math.isFinite(p.x) or !std.math.isFinite(p.y)) return;
        if (p.x < self.min_x) self.min_x = p.x;
        if (p.y < self.min_y) self.min_y = p.y;
        if (p.x > self.max_x) self.max_x = p.x;
        if (p.y > self.max_y) self.max_y = p.y;
    }

    pub fn overlapsY(self: BoundingBox, y_start: f64, y_end: f64) bool {
        return self.max_y >= y_start and self.min_y <= y_end;
    }

    pub fn intersect(self: BoundingBox, other: BoundingBox) BoundingBox {
        return .{
            .min_x = @max(self.min_x, other.min_x),
            .min_y = @max(self.min_y, other.min_y),
            .max_x = @min(self.max_x, other.max_x),
            .max_y = @min(self.max_y, other.max_y),
        };
    }

    pub fn isEmpty(self: BoundingBox) bool {
        if (!std.math.isFinite(self.min_x) or !std.math.isFinite(self.min_y) or
            !std.math.isFinite(self.max_x) or !std.math.isFinite(self.max_y))
        {
            return true;
        }
        return self.min_x >= self.max_x or self.min_y >= self.max_y;
    }
};

pub const SoftMask = struct {
    p0: Point,
    p1: Point,
    palette: [256]u8,
    bg_lum: u8 = 0,
    ext0: bool = true,
    ext1: bool = true,

    pub fn sample(self: SoftMask, p_dev: Point) u8 {
        const vx = self.p1.x - self.p0.x;
        const vy = self.p1.y - self.p0.y;
        const len_sq = vx * vx + vy * vy;
        if (!std.math.isFinite(len_sq) or len_sq < 1e-12) return self.bg_lum;

        const t = ((p_dev.x - self.p0.x) * vx + (p_dev.y - self.p0.y) * vy) / len_sq;
        if (!std.math.isFinite(t)) return self.bg_lum;
        if (t < 0.0) {
            return if (self.ext0) self.palette[0] else self.bg_lum;
        } else if (t > 1.0) {
            return if (self.ext1) self.palette[255] else self.bg_lum;
        } else {
            const idx: usize = @intCast(std.math.clamp(@as(i32, @intFromFloat(t * 255.0 + 0.5)), 0, 255));
            return self.palette[idx];
        }
    }
};

test "matrix transformation and non-finite invert guard" {
    const m = Matrix.initTranslate(10.0, 20.0);
    const p = Point.init(5.0, 7.0);
    const res = m.transformPoint(p);
    try std.testing.expectEqual(@as(f64, 15.0), res.x);
    try std.testing.expectEqual(@as(f64, 27.0), res.y);

    const nan = std.math.nan(f64);
    const inf = std.math.inf(f64);
    try std.testing.expect(Matrix.init(nan, 0, 0, 1, 0, 0).invert() == null);
    try std.testing.expect(Matrix.init(1, 0, 0, 1, inf, 0).invert() == null);
    try std.testing.expect(Matrix.init(1e200, 0, 0, 1e200, 0, 0).invert() == null);
}

test "mulAlpha255 exact across all 65536 pairs" {
    try std.testing.expectEqual(@as(u8, 255), mulAlpha255(255, 255));
    try std.testing.expectEqual(@as(u8, 0), mulAlpha255(0, 255));
    for (0..256) |a| {
        for (0..256) |b| {
            const expected: u8 = @intCast((a * b + 127) / 255);
            try std.testing.expectEqual(expected, mulAlpha255(@intCast(a), @intCast(b)));
        }
    }
}
