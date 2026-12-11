const std = @import("std");
const types = @import("types.zig");
const Dict = types.Dict;
const Rect = types.Rect;
const Object = types.Object;
const parser = @import("parser.zig");
const PdfDocument = parser.PdfDocument;
const Page = parser.Page;
const lexer_mod = @import("lexer.zig");
const Lexer = lexer_mod.Lexer;
const Token = lexer_mod.Token;
const geom = @import("../raster/geom.zig");
const Point = geom.Point;
const Color = geom.Color;
const Matrix = geom.Matrix;
const BoundingBox = geom.BoundingBox;
const curve = @import("../raster/curve.zig");
const Segment = curve.Segment;
const CurveFlattener = curve.CurveFlattener;
const stroke = @import("../raster/stroke.zig");
const Stroker = stroke.Stroker;
const LineCap = stroke.LineCap;
const LineJoin = stroke.LineJoin;
const raster = @import("../raster/rasterizer.zig");
const DrawCommand = raster.DrawCommand;
const Edge = raster.Edge;
const standard_glyphs = @import("../font/standard_glyphs.zig");
const truetype = @import("../font/truetype.zig");
const TrueTypeFont = truetype.TrueTypeFont;
const jpx = @import("../image/jpx.zig");

pub const SoftMask = geom.SoftMask;

/// ISO 32000-1 Annex D.2 WinAnsiEncoding (Windows-1252) -> Unicode code points
const WIN_ANSI_ENCODING: [256]u32 = blk: {
    var t: [256]u32 = undefined;
    for (0..256) |i| t[i] = @intCast(i);
    t[0x80] = 0x20AC; // Euro
    t[0x82] = 0x201A; // quotesinglbase
    t[0x83] = 0x0192; // florin
    t[0x84] = 0x201E; // quotedblbase
    t[0x85] = 0x2026; // ellipsis
    t[0x86] = 0x2020; // dagger
    t[0x87] = 0x2021; // daggerdbl
    t[0x88] = 0x02C6; // circumflex
    t[0x89] = 0x2030; // perthousand
    t[0x8A] = 0x0160; // Scaron
    t[0x8B] = 0x2039; // guilsinglleft
    t[0x8C] = 0x0152; // OE
    t[0x8E] = 0x017D; // Zcaron
    t[0x91] = 0x2018; // quoteleft
    t[0x92] = 0x2019; // quoteright
    t[0x93] = 0x201C; // quotedblleft
    t[0x94] = 0x201D; // quotedblright
    t[0x95] = 0x2022; // bullet
    t[0x96] = 0x2013; // endash
    t[0x97] = 0x2014; // emdash
    t[0x98] = 0x02DC; // tilde
    t[0x99] = 0x2122; // trademark
    t[0x9A] = 0x0161; // scaron
    t[0x9B] = 0x203A; // guilsinglright
    t[0x9C] = 0x0153; // oe
    t[0x9E] = 0x017E; // zcaron
    t[0x9F] = 0x0178; // Ydieresis
    break :blk t;
};

/// ISO 32000-1 Annex D.2 MacRomanEncoding -> Unicode code points
const MAC_ROMAN_ENCODING: [256]u32 = blk: {
    var t: [256]u32 = undefined;
    for (0..128) |i| t[i] = @intCast(i);
    const hi = [128]u32{
        0x00C4, 0x00C5, 0x00C7, 0x00C9, 0x00D1, 0x00D6, 0x00DC, 0x00E1,
        0x00E0, 0x00E2, 0x00E4, 0x00E3, 0x00E5, 0x00E7, 0x00E9, 0x00E8,
        0x00EA, 0x00EB, 0x00ED, 0x00EC, 0x00EE, 0x00EF, 0x00F1, 0x00F3,
        0x00F2, 0x00F4, 0x00F6, 0x00F5, 0x00FA, 0x00F9, 0x00FB, 0x00FC,
        0x2020, 0x00B0, 0x00A2, 0x00A3, 0x00A7, 0x2022, 0x00B6, 0x00DF,
        0x00AE, 0x00A9, 0x2122, 0x00B4, 0x00A8, 0x2260, 0x00C6, 0x00D8,
        0x221E, 0x00B1, 0x2264, 0x2265, 0x00A5, 0x00B5, 0x2202, 0x2211,
        0x220F, 0x03C0, 0x222B, 0x00AA, 0x00BA, 0x03A9, 0x00E6, 0x00F8,
        0x00BF, 0x00A1, 0x00AC, 0x221A, 0x0192, 0x2248, 0x2206, 0x00AB,
        0x00BB, 0x2026, 0x00A0, 0x00C0, 0x00C3, 0x00D5, 0x0152, 0x0153,
        0x2013, 0x2014, 0x201C, 0x201D, 0x2018, 0x2019, 0x00F7, 0x25CA,
        0x00FF, 0x0178, 0x2044, 0x20AC, 0x2039, 0x203A, 0xFB01, 0xFB02,
        0x2021, 0x00B7, 0x201A, 0x201E, 0x2030, 0x00C2, 0x00CA, 0x00C1,
        0x00CB, 0x00C8, 0x00CD, 0x00CE, 0x00CF, 0x00CC, 0x00D3, 0x00D4,
        0xF8FF, 0x00D2, 0x00DA, 0x00DB, 0x00D9, 0x0131, 0x02C6, 0x02DC,
        0x00AF, 0x02D8, 0x02D9, 0x02DA, 0x00B8, 0x02DD, 0x02DB, 0x02C7,
    };
    for (0..128) |i| t[128 + i] = hi[i];
    break :blk t;
};

/// ISO 32000-1 Annex D.2 StandardEncoding -> Unicode code points
const STANDARD_ENCODING: [256]u32 = blk: {
    var t: [256]u32 = undefined;
    for (0..256) |i| t[i] = @intCast(i);
    t[0x27] = 0x2019; // quoteright
    t[0x60] = 0x2018; // quoteleft
    t[0xA1] = 0x00A1;
    t[0xA2] = 0x00A2;
    t[0xA3] = 0x00A3;
    t[0xA4] = 0x2044; // fraction
    t[0xA5] = 0x00A5;
    t[0xA6] = 0x0192;
    t[0xA7] = 0x00A7;
    t[0xA8] = 0x00A4;
    t[0xA9] = 0x0027;
    t[0xAA] = 0x201C;
    t[0xAB] = 0x00AB;
    t[0xAC] = 0x2039;
    t[0xAD] = 0x203A;
    t[0xAE] = 0xFB01;
    t[0xAF] = 0xFB02;
    t[0xB1] = 0x2013; // endash
    t[0xB2] = 0x2020;
    t[0xB3] = 0x2021;
    t[0xB4] = 0x00B7;
    t[0xB6] = 0x00B6;
    t[0xB7] = 0x2022; // bullet
    t[0xB8] = 0x201A;
    t[0xB9] = 0x201E;
    t[0xBA] = 0x201D;
    t[0xBB] = 0x00BB;
    t[0xBC] = 0x2026;
    t[0xBD] = 0x2030;
    t[0xBF] = 0x00BF;
    t[0xD0] = 0x2014; // emdash
    t[0xE1] = 0x00C6;
    t[0xE8] = 0x0141;
    t[0xE9] = 0x00D8;
    t[0xEA] = 0x0152;
    t[0xF1] = 0x00E6;
    t[0xF5] = 0x0131;
    t[0xF8] = 0x0142;
    t[0xF9] = 0x00F8;
    t[0xFA] = 0x0153;
    t[0xFB] = 0x00DF;
    break :blk t;
};

fn aglNameToUnicode(name: []const u8) ?u32 {
    if (name.len == 1) return name[0];
    if (std.mem.startsWith(u8, name, "uni") and name.len == 7) {
        return std.fmt.parseInt(u32, name[3..7], 16) catch null;
    }
    if (name.len >= 5 and name[0] == 'u') {
        if (std.fmt.parseInt(u32, name[1..], 16)) |cp| return cp else |_| {}
    }
    const kv = [_]struct { []const u8, u32 }{
        .{ "space", 0x0020 },        .{ "exclam", 0x0021 },       .{ "quotedbl", 0x0022 },
        .{ "numbersign", 0x0023 },   .{ "dollar", 0x0024 },       .{ "percent", 0x0025 },
        .{ "ampersand", 0x0026 },    .{ "quotesingle", 0x0027 },  .{ "parenleft", 0x0028 },
        .{ "parenright", 0x0029 },   .{ "asterisk", 0x002A },     .{ "plus", 0x002B },
        .{ "comma", 0x002C },        .{ "hyphen", 0x002D },       .{ "period", 0x002E },
        .{ "slash", 0x002F },        .{ "zero", 0x0030 },         .{ "one", 0x0031 },
        .{ "two", 0x0032 },          .{ "three", 0x0033 },        .{ "four", 0x0034 },
        .{ "five", 0x0035 },         .{ "six", 0x0036 },          .{ "seven", 0x0037 },
        .{ "eight", 0x0038 },        .{ "nine", 0x0039 },         .{ "colon", 0x003A },
        .{ "semicolon", 0x003B },    .{ "less", 0x003C },         .{ "equal", 0x003D },
        .{ "greater", 0x003E },      .{ "question", 0x003F },     .{ "at", 0x0040 },
        .{ "bracketleft", 0x005B },  .{ "backslash", 0x005C },    .{ "bracketright", 0x005D },
        .{ "asciicircum", 0x005E },  .{ "underscore", 0x005F },   .{ "grave", 0x0060 },
        .{ "braceleft", 0x007B },    .{ "bar", 0x007C },          .{ "braceright", 0x007D },
        .{ "asciitilde", 0x007E },   .{ "bullet", 0x2022 },       .{ "endash", 0x2013 },
        .{ "emdash", 0x2014 },       .{ "ellipsis", 0x2026 },     .{ "quoteleft", 0x2018 },
        .{ "quoteright", 0x2019 },   .{ "quotedblleft", 0x201C }, .{ "quotedblright", 0x201D },
        .{ "trademark", 0x2122 },    .{ "Euro", 0x20AC },         .{ "degree", 0x00B0 },
        .{ "plusminus", 0x00B1 },    .{ "twosuperior", 0x00B2 },  .{ "threesuperior", 0x00B3 },
        .{ "mu", 0x00B5 },           .{ "micro", 0x00B5 },        .{ "periodcentered", 0x00B7 },
        .{ "multiply", 0x00D7 },     .{ "divide", 0x00F7 },       .{ "registered", 0x00AE },
        .{ "copyright", 0x00A9 },    .{ "nbspace", 0x00A0 },      .{ "minus", 0x2212 },
        .{ "fi", 0xFB01 },           .{ "fl", 0xFB02 },           .{ "Ohm", 0x03A9 },
    };
    for (kv) |entry| {
        if (std.mem.eql(u8, name, entry[0])) return entry[1];
    }
    return null;
}

pub const GraphicsState = struct {
    ctm: Matrix,
    stroke_color: Color = Color.black,
    fill_color: Color = Color.black,
    fill_cs: Interpreter.ResolvedColorSpace = .gray,
    stroke_cs: Interpreter.ResolvedColorSpace = .gray,
    line_width: f64 = 1.0,
    line_cap: LineCap = .butt,
    line_join: LineJoin = .miter,
    miter_limit: f64 = 10.0,
    dash_array: []const f64 = &.{},
    dash_phase: f64 = 0.0,
    ca: u8 = 255,
    CA: u8 = 255,
    group_alpha: u8 = 255,
    group_smask: ?SoftMask = null,

    // Text state
    text_matrix: Matrix = Matrix.identity,
    text_line_matrix: Matrix = Matrix.identity,
    font_size: f64 = 12.0,
    font_name: []const u8 = "Helvetica",
    char_spacing: f64 = 0.0,
    word_spacing: f64 = 0.0,
    leading: f64 = 0.0,
    text_render_mode: u8 = 0,
    text_h_scale: f64 = 100.0,
    text_rise: f64 = 0.0,
    clip_box: ?BoundingBox = null,
    clips: []const raster.ClipPath = &.{},
    smask: ?SoftMask = null,

    pub fn effectiveFillColor(self: GraphicsState) Color {
        var c = self.fill_color;
        if (self.group_alpha < 255) {
            c.a = geom.mulAlpha255(c.a, self.group_alpha);
        }
        return c;
    }

    pub fn effectiveStrokeColor(self: GraphicsState) Color {
        var c = self.stroke_color;
        if (self.group_alpha < 255) {
            c.a = geom.mulAlpha255(c.a, self.group_alpha);
        }
        return c;
    }

    pub fn effectiveSoftMask(self: GraphicsState) ?SoftMask {
        return self.smask orelse self.group_smask;
    }
};

pub const LoadedFont = struct {
    cache_key_id: ?u32 = null,
    res_ptr: usize = 0,
    name: []const u8,
    font: ?TrueTypeFont = null,
    is_cid: bool = false,
    encoding: [256]u32 = WIN_ANSI_ENCODING,
};

const SubpathRange = struct {
    start: Point,
    end: Point,
    closed: bool = false,
    has_segs: bool = false,
};

pub const Interpreter = struct {
    arena: std.heap.ArenaAllocator,
    doc: *PdfDocument,
    page: Page,
    dpi: u32,
    scale: f64,
    pixel_width: u32,
    pixel_height: u32,

    state: GraphicsState,
    state_stack: std.ArrayList(GraphicsState),

    current_path: std.ArrayList(Segment),
    subpaths: std.ArrayList(SubpathRange),
    pending_clip: ?raster.FillRule = null,
    has_current_point: bool = false,
    current_point: Point = Point.init(0, 0),
    subpath_start: Point = Point.init(0, 0),

    commands: std.ArrayList(DrawCommand),
    loaded_fonts: std.ArrayList(LoadedFont),
    active_resources: ?Dict = null,
    resource_stack: [32]Dict = undefined,
    resource_depth: usize = 0,
    form_depth: u32 = 0,
    form_invocations: usize = 0,
    curve_tol_sq: f64,
    scratch_edges: std.ArrayList(Edge),
    scratch_dev_segments: std.ArrayList(Segment),
    scratch_dashed_segments: std.ArrayList(Segment),
    scratch_stroke_polys: std.ArrayList(Segment),
    allocator: std.mem.Allocator,

    pub fn init(
        allocator: std.mem.Allocator,
        doc: *PdfDocument,
        page: Page,
        dpi: u32,
    ) !Interpreter {
        const scale = @as(f64, @floatFromInt(dpi)) / 72.0;
        const raw_w = std.math.round(page.crop_box.width() * scale);
        const raw_h = std.math.round(page.crop_box.height() * scale);
        const max_dim_f: f64 = @floatFromInt(std.math.maxInt(u32));
        if (!std.math.isFinite(raw_w) or !std.math.isFinite(raw_h) or raw_w > max_dim_f or raw_h > max_dim_f) {
            return error.PageTooLarge;
        }
        const p_width: u32 = if (raw_w >= 1.0) @intFromFloat(raw_w) else 1;
        const p_height: u32 = if (raw_h >= 1.0) @intFromFloat(raw_h) else 1;

        // Transform from PDF user space (origin lower-left) to pixel space (origin top-left)
        // x_px = (x_pdf - crop.llx) * scale
        // y_px = (crop.ury - y_pdf) * scale
        const initial_ctm = Matrix.init(
            scale,
            0.0,
            0.0,
            -scale,
            -page.crop_box.llx * scale,
            page.crop_box.ury * scale,
        );

        // Adaptive Bézier flatness tolerance: max 0.05 pixel error at any target DPI
        const curve_tol_sq = @min(0.25, @max(1e-6, 0.0025 / (scale * scale)));

        return .{
            .arena = std.heap.ArenaAllocator.init(allocator),
            .doc = doc,
            .page = page,
            .dpi = dpi,
            .scale = scale,
            .pixel_width = p_width,
            .pixel_height = p_height,
            .state = .{ .ctm = initial_ctm },
            .state_stack = .empty,
            .current_path = .empty,
            .subpaths = .empty,
            .commands = .empty,
            .loaded_fonts = .empty,
            .active_resources = page.resources,
            .form_depth = 0,
            .curve_tol_sq = curve_tol_sq,
            .scratch_edges = .empty,
            .scratch_dev_segments = .empty,
            .scratch_dashed_segments = .empty,
            .scratch_stroke_polys = .empty,
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *Interpreter) void {
        self.state_stack.deinit(self.allocator);
        self.current_path.deinit(self.allocator);
        self.subpaths.deinit(self.allocator);
        self.loaded_fonts.deinit(self.allocator);
        self.commands.deinit(self.allocator);
        self.scratch_edges.deinit(self.allocator);
        self.scratch_dev_segments.deinit(self.allocator);
        self.scratch_dashed_segments.deinit(self.allocator);
        self.scratch_stroke_polys.deinit(self.allocator);
        self.arena.deinit();
    }

    fn clearPath(self: *Interpreter) void {
        self.current_path.clearRetainingCapacity();
        self.subpaths.clearRetainingCapacity();
        self.pending_clip = null;
        self.has_current_point = false;
    }

    fn resolveObjectSoft(self: *Interpreter, obj: Object) !?Object {
        return self.doc.resolveObject(obj) catch |err| switch (err) {
            error.OutOfMemory, error.CircularReference => return err,
            else => null,
        };
    }

    /// ISO 32000-1 §8.5.4: W/W* clip takes effect AFTER the path-painting operator finishes.
    fn applyPendingClipAndClearPath(self: *Interpreter) !void {
        if (self.pending_clip) |rule| {
            var pbox = BoundingBox{};
            try self.buildClosedDevEdges(&pbox);
            if (self.scratch_edges.items.len > 0 and !pbox.isEmpty()) {
                try self.pushClipFromScratchEdges(rule, pbox);
            } else {
                // Empty or zero-area clipping path clips out all subsequent painting until Q
                self.state.clip_box = BoundingBox{ .min_x = 0.0, .min_y = 0.0, .max_x = 0.0, .max_y = 0.0 };
            }
        }
        self.clearPath();
    }

    fn recordSubpathEnd(self: *Interpreter, p: Point) !void {
        if (self.subpaths.items.len == 0) {
            try self.subpaths.append(self.allocator, .{
                .start = self.subpath_start,
                .end = p,
                .closed = false,
                .has_segs = true,
            });
        } else {
            const sp = &self.subpaths.items[self.subpaths.items.len - 1];
            sp.end = p;
            sp.has_segs = true;
            sp.closed = false;
        }
        self.current_point = p;
        self.has_current_point = true;
    }

    fn closeCurrentSubpath(self: *Interpreter) !void {
        if (!self.has_current_point) return;
        try self.current_path.append(self.allocator, Segment.init(self.current_point, self.subpath_start));
        if (self.subpaths.items.len > 0) {
            const sp = &self.subpaths.items[self.subpaths.items.len - 1];
            sp.end = self.subpath_start;
            sp.closed = true;
            sp.has_segs = true;
        }
        self.current_point = self.subpath_start;
    }

    fn evaluateSeparationAlt(
        self: *Interpreter,
        sep: SeparationInfo,
        tint_raw: f64,
        alt_out: *[8]f64,
        fn_cache: *FnStreamCache,
    ) anyerror!bool {
        const tint = geom.safeClamp01(tint_raw);
        const tfn = sep.tint_fn orelse return false;
        const nc: usize = @min(@as(usize, sep.alt_comps), alt_out.len);
        const rfn = (try self.resolveObjectSoft(tfn)) orelse return false;
        const fdict = switch (rfn) {
            .dict => |d| d,
            .stream => |s| s.dict,
            else => return false,
        };
        const ft = fdict.getInt("FunctionType") orelse 2;
        if (ft != 0 and ft != 2 and ft != 3) return false;
        evaluateFunction(self.doc, tfn, tint, alt_out[0..nc], fn_cache, self.allocator, self.arena.allocator()) catch |err| switch (err) {
            error.OutOfMemory, error.CircularReference => return err,
            else => return false,
        };
        return true;
    }

    fn evaluateSeparationColor(
        self: *Interpreter,
        sep: SeparationInfo,
        tint_raw: f64,
        fn_cache: *FnStreamCache,
    ) anyerror!Color {
        const tint = geom.safeClamp01(tint_raw);
        var alt_out: [8]f64 = .{0.0} ** 8;
        if (try self.evaluateSeparationAlt(sep, tint, &alt_out, fn_cache)) {
            const nc: usize = @min(@as(usize, sep.alt_comps), alt_out.len);
            if (sep.alt_is_cmyk or nc == 4) {
                return Color.fromCmykFloat(alt_out[0], alt_out[1], alt_out[2], alt_out[3]);
            } else if (nc == 1) {
                return Color.fromRgbFloat(alt_out[0], alt_out[0], alt_out[0]);
            } else {
                return Color.fromRgbFloat(alt_out[0], alt_out[1], alt_out[2]);
            }
        }
        // Subtractive fallback: tint 0 = white (no ink), tint 1 = black (full ink)
        const gv = 1.0 - tint;
        return Color.fromRgbFloat(gv, gv, gv);
    }

    fn colorFromComponents(self: *Interpreter, cs: ResolvedColorSpace, vals: []const f64, alpha: u8) anyerror!Color {
        var c: Color = switch (cs) {
            .gray => blk: {
                const v = if (vals.len >= 1) vals[0] else 0.0;
                break :blk Color.fromRgbFloat(v, v, v);
            },
            .rgb => blk: {
                const r = if (vals.len >= 1) vals[0] else 0.0;
                const g = if (vals.len >= 2) vals[1] else r;
                const b = if (vals.len >= 3) vals[2] else r;
                break :blk Color.fromRgbFloat(r, g, b);
            },
            .cmyk => blk: {
                const cc = if (vals.len >= 1) vals[0] else 0.0;
                const mm = if (vals.len >= 2) vals[1] else 0.0;
                const yy = if (vals.len >= 3) vals[2] else 0.0;
                const kk = if (vals.len >= 4) vals[3] else 0.0;
                break :blk Color.fromCmykFloat(cc, mm, yy, kk);
            },
            .separation => |sep| blk: {
                const tint = if (vals.len >= 1) vals[0] else 1.0;
                var fn_cache: FnStreamCache = .{};
                defer fn_cache.deinit(self.allocator);
                break :blk try self.evaluateSeparationColor(sep, tint, &fn_cache);
            },
            .indexed => |idx_info| blk: {
                const raw_f = if (vals.len >= 1) vals[0] else 0.0;
                const clamped_f = if (std.math.isFinite(raw_f)) std.math.clamp(raw_f, 0.0, 255.0) else 0.0;
                const idx_i: i64 = @intFromFloat(@round(clamped_f));
                const cl_idx: usize = @intCast(std.math.clamp(idx_i, 0, @as(i64, @intCast(idx_info.hival))));
                if (idx_info.base_sep) |sep| {
                    if (cl_idx < idx_info.palette.len) {
                        const tint = @as(f64, @floatFromInt(idx_info.palette[cl_idx])) / 255.0;
                        var fn_cache: FnStreamCache = .{};
                        defer fn_cache.deinit(self.allocator);
                        break :blk try self.evaluateSeparationColor(sep, tint, &fn_cache);
                    }
                    break :blk Color.black;
                }
                const off = cl_idx * idx_info.base_comps;
                if (idx_info.base_comps == 3 and off + 3 <= idx_info.palette.len) {
                    break :blk Color.fromRgb(idx_info.palette[off], idx_info.palette[off + 1], idx_info.palette[off + 2]);
                } else if (idx_info.base_comps == 4 and off + 4 <= idx_info.palette.len) {
                    const rgb = geom.cmykBytesToRgb(idx_info.palette[off], idx_info.palette[off + 1], idx_info.palette[off + 2], idx_info.palette[off + 3]);
                    break :blk Color.fromRgb(rgb[0], rgb[1], rgb[2]);
                } else if (idx_info.base_comps == 1 and off < idx_info.palette.len) {
                    const gv = idx_info.palette[off];
                    break :blk Color.fromRgb(gv, gv, gv);
                }
                break :blk Color.black;
            },
        };
        c.a = alpha;
        return c;
    }

    /// ISO 32000-1 Table 74 initial color value upon selecting a color space with cs/CS.
    fn defaultColorForCS(self: *Interpreter, cs: ResolvedColorSpace, alpha: u8) anyerror!Color {
        return switch (cs) {
            .gray => try self.colorFromComponents(.gray, &.{0.0}, alpha),
            .rgb => try self.colorFromComponents(.rgb, &.{ 0.0, 0.0, 0.0 }, alpha),
            .cmyk => try self.colorFromComponents(.cmyk, &.{ 0.0, 0.0, 0.0, 1.0 }, alpha),
            .separation => try self.colorFromComponents(cs, &.{1.0}, alpha),
            .indexed => try self.colorFromComponents(cs, &.{0.0}, alpha),
        };
    }

    fn applyGeneralColorOp(self: *Interpreter, args: []const Token, is_stroke: bool) anyerror!void {
        var comps: [8]f64 = undefined;
        var n: usize = 0;
        for (args) |it| {
            if ((it.token_type == .integer or it.token_type == .real) and n < comps.len) {
                comps[n] = it.real_val;
                n += 1;
            }
        }
        if (n == 0) return;
        const cur_cs = if (is_stroke) self.state.stroke_cs else self.state.fill_cs;
        const eff_cs: ResolvedColorSpace = if (cur_cs == .indexed or cur_cs == .separation)
            cur_cs
        else if (n == 1)
            .gray
        else if (n == 3)
            .rgb
        else if (n == 4)
            .cmyk
        else
            cur_cs;
        const alpha = if (is_stroke) self.state.CA else self.state.ca;
        const col = try self.colorFromComponents(eff_cs, comps[0..n], alpha);
        if (is_stroke) {
            self.state.stroke_color = col;
        } else {
            self.state.fill_color = col;
        }
    }

    pub fn interpret(self: *Interpreter) ![]const DrawCommand {
        const contents = if (self.page.contents_data) |cd|
            cd
        else
            try self.doc.loadContentsObjectAlloc(self.page.contents_obj, self.arena.allocator());
        try self.interpretContentStream(contents);
        return self.commands.items;
    }

    pub fn interpretContentStream(self: *Interpreter, content_bytes: []const u8) anyerror!void {
        return self.interpretContentStreamBounded(content_bytes, 0);
    }

    fn interpretContentStreamBounded(self: *Interpreter, content_bytes: []const u8, min_stack_depth: usize) anyerror!void {
        const arena_alloc = self.arena.allocator();
        var lexer = Lexer.init(content_bytes);
        var arg_stack: std.ArrayList(Token) = .empty;
        defer arg_stack.deinit(self.allocator);

        while (true) {
            const tok = try lexer.nextToken(arena_alloc);
            if (tok.token_type == .eof) break;

            if (tok.token_type == .keyword) {
                const op = tok.slice;

                if (std.mem.eql(u8, op, "q")) {
                    try self.state_stack.append(self.allocator, self.state);
                } else if (std.mem.eql(u8, op, "Q")) {
                    if (self.state_stack.items.len > min_stack_depth) {
                        self.state = self.state_stack.pop().?;
                    }
                } else if (std.mem.eql(u8, op, "cm")) {
                    if (arg_stack.items.len >= 6) {
                        const f = arg_stack.pop().?.real_val;
                        const e = arg_stack.pop().?.real_val;
                        const d = arg_stack.pop().?.real_val;
                        const c = arg_stack.pop().?.real_val;
                        const b = arg_stack.pop().?.real_val;
                        const a = arg_stack.pop().?.real_val;
                        const m = Matrix.init(a, b, c, d, e, f);
                        self.state.ctm = m.multiply(self.state.ctm);
                    }
                } else if (std.mem.eql(u8, op, "w")) {
                    if (arg_stack.items.len >= 1) {
                        const lw = arg_stack.pop().?.real_val;
                        if (std.math.isFinite(lw) and lw >= 0.0) {
                            self.state.line_width = lw;
                        }
                    }
                } else if (std.mem.eql(u8, op, "J")) {
                    if (arg_stack.items.len >= 1) {
                        const cap_val = arg_stack.pop().?.int_val;
                        if (cap_val >= 0 and cap_val <= 2) {
                            self.state.line_cap = @enumFromInt(@as(u8, @intCast(cap_val)));
                        }
                    }
                } else if (std.mem.eql(u8, op, "j")) {
                    if (arg_stack.items.len >= 1) {
                        const join_val = arg_stack.pop().?.int_val;
                        if (join_val >= 0 and join_val <= 2) {
                            self.state.line_join = @enumFromInt(@as(u8, @intCast(join_val)));
                        }
                    }
                } else if (std.mem.eql(u8, op, "M")) {
                    if (arg_stack.items.len >= 1) {
                        const ml = arg_stack.pop().?.real_val;
                        if (std.math.isFinite(ml) and ml >= 1.0) {
                            self.state.miter_limit = ml;
                        }
                    }
                } else if (std.mem.eql(u8, op, "d")) {
                    // Line dash pattern: [dash_array] phase d
                    if (arg_stack.items.len >= 3) {
                        const phase_tok = arg_stack.items[arg_stack.items.len - 1];
                        const phase = if (phase_tok.token_type == .integer or phase_tok.token_type == .real) phase_tok.real_val else 0.0;
                        var dashes: std.ArrayListUnmanaged(f64) = .{};
                        var in_arr = false;
                        for (arg_stack.items[0 .. arg_stack.items.len - 1]) |it| {
                            if (it.token_type == .array_begin) {
                                in_arr = true;
                            } else if (it.token_type == .array_end) {
                                break;
                            } else if (in_arr and (it.token_type == .integer or it.token_type == .real)) {
                                if (std.math.isFinite(it.real_val) and it.real_val >= 0.0) {
                                    try dashes.append(arena_alloc, it.real_val);
                                }
                            }
                        }
                        self.state.dash_array = try dashes.toOwnedSlice(arena_alloc);
                        self.state.dash_phase = if (std.math.isFinite(phase)) phase else 0.0;
                    }
                } else if (std.mem.eql(u8, op, "cs")) {
                    if (arg_stack.items.len >= 1) {
                        const cs_tok = arg_stack.pop().?;
                        if (cs_tok.token_type == .name) {
                            self.state.fill_cs = try self.resolveColorSpace(Object{ .name = cs_tok.slice });
                            self.state.fill_color = try self.defaultColorForCS(self.state.fill_cs, self.state.ca);
                        }
                    }
                } else if (std.mem.eql(u8, op, "CS")) {
                    if (arg_stack.items.len >= 1) {
                        const cs_tok = arg_stack.pop().?;
                        if (cs_tok.token_type == .name) {
                            self.state.stroke_cs = try self.resolveColorSpace(Object{ .name = cs_tok.slice });
                            self.state.stroke_color = try self.defaultColorForCS(self.state.stroke_cs, self.state.CA);
                        }
                    }
                } else if (std.mem.eql(u8, op, "sc") or std.mem.eql(u8, op, "scn")) {
                    try self.applyGeneralColorOp(arg_stack.items, false);
                } else if (std.mem.eql(u8, op, "SC") or std.mem.eql(u8, op, "SCN")) {
                    try self.applyGeneralColorOp(arg_stack.items, true);
                } else if (std.mem.eql(u8, op, "rg")) {
                    if (arg_stack.items.len >= 3) {
                        const b = arg_stack.pop().?.real_val;
                        const g = arg_stack.pop().?.real_val;
                        const r = arg_stack.pop().?.real_val;
                        self.state.fill_cs = .rgb;
                        self.state.fill_color = Color.fromRgbFloat(r, g, b);
                        self.state.fill_color.a = self.state.ca;
                    }
                } else if (std.mem.eql(u8, op, "RG")) {
                    if (arg_stack.items.len >= 3) {
                        const b = arg_stack.pop().?.real_val;
                        const g = arg_stack.pop().?.real_val;
                        const r = arg_stack.pop().?.real_val;
                        self.state.stroke_cs = .rgb;
                        self.state.stroke_color = Color.fromRgbFloat(r, g, b);
                        self.state.stroke_color.a = self.state.CA;
                    }
                } else if (std.mem.eql(u8, op, "g")) {
                    if (arg_stack.items.len >= 1) {
                        const v = arg_stack.pop().?.real_val;
                        self.state.fill_cs = .gray;
                        self.state.fill_color = Color.fromRgbFloat(v, v, v);
                        self.state.fill_color.a = self.state.ca;
                    }
                } else if (std.mem.eql(u8, op, "G")) {
                    if (arg_stack.items.len >= 1) {
                        const v = arg_stack.pop().?.real_val;
                        self.state.stroke_cs = .gray;
                        self.state.stroke_color = Color.fromRgbFloat(v, v, v);
                        self.state.stroke_color.a = self.state.CA;
                    }
                } else if (std.mem.eql(u8, op, "k")) {
                    if (arg_stack.items.len >= 4) {
                        const k = arg_stack.pop().?.real_val;
                        const y = arg_stack.pop().?.real_val;
                        const m = arg_stack.pop().?.real_val;
                        const c = arg_stack.pop().?.real_val;
                        self.state.fill_cs = .cmyk;
                        self.state.fill_color = Color.fromCmykFloat(c, m, y, k);
                        self.state.fill_color.a = self.state.ca;
                    }
                } else if (std.mem.eql(u8, op, "K")) {
                    if (arg_stack.items.len >= 4) {
                        const k = arg_stack.pop().?.real_val;
                        const y = arg_stack.pop().?.real_val;
                        const m = arg_stack.pop().?.real_val;
                        const c = arg_stack.pop().?.real_val;
                        self.state.stroke_cs = .cmyk;
                        self.state.stroke_color = Color.fromCmykFloat(c, m, y, k);
                        self.state.stroke_color.a = self.state.CA;
                    }
                } else if (std.mem.eql(u8, op, "m")) {
                    if (arg_stack.items.len >= 2) {
                        const y = arg_stack.pop().?.real_val;
                        const x = arg_stack.pop().?.real_val;
                        self.current_point = Point.init(x, y);
                        self.subpath_start = self.current_point;
                        self.has_current_point = true;
                        try self.subpaths.append(self.allocator, .{
                            .start = self.current_point,
                            .end = self.current_point,
                            .closed = false,
                            .has_segs = false,
                        });
                    }
                } else if (std.mem.eql(u8, op, "l")) {
                    if (arg_stack.items.len >= 2) {
                        const y = arg_stack.pop().?.real_val;
                        const x = arg_stack.pop().?.real_val;
                        const next_p = Point.init(x, y);
                        try self.current_path.append(self.allocator, Segment.init(self.current_point, next_p));
                        try self.recordSubpathEnd(next_p);
                    }
                } else if (std.mem.eql(u8, op, "c")) {
                    if (arg_stack.items.len >= 6) {
                        const y3 = arg_stack.pop().?.real_val;
                        const x3 = arg_stack.pop().?.real_val;
                        const y2 = arg_stack.pop().?.real_val;
                        const x2 = arg_stack.pop().?.real_val;
                        const y1 = arg_stack.pop().?.real_val;
                        const x1 = arg_stack.pop().?.real_val;

                        const p0 = self.current_point;
                        const p1 = Point.init(x1, y1);
                        const p2 = Point.init(x2, y2);
                        const p3 = Point.init(x3, y3);

                        try CurveFlattener.flattenCubic(p0, p1, p2, p3, self.curve_tol_sq, &self.current_path, self.allocator);
                        try self.recordSubpathEnd(p3);
                    }
                } else if (std.mem.eql(u8, op, "v")) {
                    if (arg_stack.items.len >= 4) {
                        const y3 = arg_stack.pop().?.real_val;
                        const x3 = arg_stack.pop().?.real_val;
                        const y2 = arg_stack.pop().?.real_val;
                        const x2 = arg_stack.pop().?.real_val;

                        const p0 = self.current_point;
                        const p2 = Point.init(x2, y2);
                        const p3 = Point.init(x3, y3);

                        try CurveFlattener.flattenCubic(p0, p0, p2, p3, self.curve_tol_sq, &self.current_path, self.allocator);
                        try self.recordSubpathEnd(p3);
                    }
                } else if (std.mem.eql(u8, op, "y")) {
                    if (arg_stack.items.len >= 4) {
                        const y3 = arg_stack.pop().?.real_val;
                        const x3 = arg_stack.pop().?.real_val;
                        const y1 = arg_stack.pop().?.real_val;
                        const x1 = arg_stack.pop().?.real_val;

                        const p0 = self.current_point;
                        const p1 = Point.init(x1, y1);
                        const p3 = Point.init(x3, y3);

                        try CurveFlattener.flattenCubic(p0, p1, p3, p3, self.curve_tol_sq, &self.current_path, self.allocator);
                        try self.recordSubpathEnd(p3);
                    }
                } else if (std.mem.eql(u8, op, "h")) {
                    try self.closeCurrentSubpath();
                } else if (std.mem.eql(u8, op, "re")) {
                    if (arg_stack.items.len >= 4) {
                        const h = arg_stack.pop().?.real_val;
                        const w = arg_stack.pop().?.real_val;
                        const y = arg_stack.pop().?.real_val;
                        const x = arg_stack.pop().?.real_val;

                        const p0 = Point.init(x, y);
                        const p1 = Point.init(x + w, y);
                        const p2 = Point.init(x + w, y + h);
                        const p3 = Point.init(x, y + h);

                        try self.current_path.append(self.allocator, Segment.init(p0, p1));
                        try self.current_path.append(self.allocator, Segment.init(p1, p2));
                        try self.current_path.append(self.allocator, Segment.init(p2, p3));
                        try self.current_path.append(self.allocator, Segment.init(p3, p0));

                        self.current_point = p0;
                        self.subpath_start = p0;
                        self.has_current_point = true;
                        try self.subpaths.append(self.allocator, .{
                            .start = p0,
                            .end = p0,
                            .closed = true,
                            .has_segs = true,
                        });
                    }
                } else if (std.mem.eql(u8, op, "f") or std.mem.eql(u8, op, "F")) {
                    try self.paintPath(.non_zero);
                    try self.applyPendingClipAndClearPath();
                } else if (std.mem.eql(u8, op, "f*")) {
                    try self.paintPath(.even_odd);
                    try self.applyPendingClipAndClearPath();
                } else if (std.mem.eql(u8, op, "S")) {
                    try self.strokeCurrentPath();
                    try self.applyPendingClipAndClearPath();
                } else if (std.mem.eql(u8, op, "s")) {
                    try self.closeCurrentSubpath();
                    try self.strokeCurrentPath();
                    try self.applyPendingClipAndClearPath();
                } else if (std.mem.eql(u8, op, "B")) {
                    try self.paintPath(.non_zero);
                    try self.strokeCurrentPath();
                    try self.applyPendingClipAndClearPath();
                } else if (std.mem.eql(u8, op, "B*")) {
                    try self.paintPath(.even_odd);
                    try self.strokeCurrentPath();
                    try self.applyPendingClipAndClearPath();
                } else if (std.mem.eql(u8, op, "b")) {
                    try self.closeCurrentSubpath();
                    try self.paintPath(.non_zero);
                    try self.strokeCurrentPath();
                    try self.applyPendingClipAndClearPath();
                } else if (std.mem.eql(u8, op, "b*")) {
                    try self.closeCurrentSubpath();
                    try self.paintPath(.even_odd);
                    try self.strokeCurrentPath();
                    try self.applyPendingClipAndClearPath();
                } else if (std.mem.eql(u8, op, "W") or std.mem.eql(u8, op, "W*")) {
                    // Defer clip modification until after the immediately following path-painting operator (ISO 32000-1 §8.5.4)
                    self.pending_clip = if (std.mem.eql(u8, op, "W*")) .even_odd else .non_zero;
                } else if (std.mem.eql(u8, op, "n")) {
                    try self.applyPendingClipAndClearPath();
                } else if (std.mem.eql(u8, op, "BT")) {
                    self.state.text_matrix = Matrix.identity;
                    self.state.text_line_matrix = Matrix.identity;
                } else if (std.mem.eql(u8, op, "ET")) {
                    // end text
                } else if (std.mem.eql(u8, op, "Tf")) {
                    if (arg_stack.items.len >= 2) {
                        self.state.font_size = arg_stack.pop().?.real_val;
                        self.state.font_name = arg_stack.pop().?.slice;
                    }
                } else if (std.mem.eql(u8, op, "Tm")) {
                    if (arg_stack.items.len >= 6) {
                        const f = arg_stack.pop().?.real_val;
                        const e = arg_stack.pop().?.real_val;
                        const d = arg_stack.pop().?.real_val;
                        const c = arg_stack.pop().?.real_val;
                        const b = arg_stack.pop().?.real_val;
                        const a = arg_stack.pop().?.real_val;
                        self.state.text_matrix = Matrix.init(a, b, c, d, e, f);
                        self.state.text_line_matrix = self.state.text_matrix;
                    }
                } else if (std.mem.eql(u8, op, "Td")) {
                    if (arg_stack.items.len >= 2) {
                        const ty = arg_stack.pop().?.real_val;
                        const tx = arg_stack.pop().?.real_val;
                        const trans = Matrix.initTranslate(tx, ty);
                        self.state.text_matrix = trans.multiply(self.state.text_line_matrix);
                        self.state.text_line_matrix = self.state.text_matrix;
                    }
                } else if (std.mem.eql(u8, op, "TD")) {
                    if (arg_stack.items.len >= 2) {
                        const ty = arg_stack.pop().?.real_val;
                        const tx = arg_stack.pop().?.real_val;
                        self.state.leading = -ty;
                        const trans = Matrix.initTranslate(tx, ty);
                        self.state.text_matrix = trans.multiply(self.state.text_line_matrix);
                        self.state.text_line_matrix = self.state.text_matrix;
                    }
                } else if (std.mem.eql(u8, op, "T*")) {
                    const trans = Matrix.initTranslate(0, -self.state.leading);
                    self.state.text_matrix = trans.multiply(self.state.text_line_matrix);
                    self.state.text_line_matrix = self.state.text_matrix;
                } else if (std.mem.eql(u8, op, "TL")) {
                    if (arg_stack.items.len >= 1) {
                        self.state.leading = arg_stack.pop().?.real_val;
                    }
                } else if (std.mem.eql(u8, op, "Tc")) {
                    if (arg_stack.items.len >= 1) {
                        self.state.char_spacing = arg_stack.pop().?.real_val;
                    }
                } else if (std.mem.eql(u8, op, "Tw")) {
                    if (arg_stack.items.len >= 1) {
                        const v = arg_stack.pop().?.real_val;
                        if (std.math.isFinite(v)) self.state.word_spacing = v;
                    }
                } else if (std.mem.eql(u8, op, "Tr")) {
                    if (arg_stack.items.len >= 1) {
                        const mode = arg_stack.pop().?.int_val;
                        if (mode >= 0 and mode <= 7) {
                            self.state.text_render_mode = @intCast(mode);
                        }
                    }
                } else if (std.mem.eql(u8, op, "Tz")) {
                    if (arg_stack.items.len >= 1) {
                        const v = arg_stack.pop().?.real_val;
                        if (std.math.isFinite(v)) self.state.text_h_scale = v;
                    }
                } else if (std.mem.eql(u8, op, "Ts")) {
                    if (arg_stack.items.len >= 1) {
                        const v = arg_stack.pop().?.real_val;
                        if (std.math.isFinite(v)) self.state.text_rise = v;
                    }
                } else if (std.mem.eql(u8, op, "Tj")) {
                    if (arg_stack.items.len >= 1) {
                        const str_tok = arg_stack.pop().?;
                        try self.renderString(str_tok.slice);
                    }
                } else if (std.mem.eql(u8, op, "TJ")) {
                    const th = self.state.text_h_scale / 100.0;
                    for (arg_stack.items) |item_tok| {
                        switch (item_tok.token_type) {
                            .string => try self.renderString(item_tok.slice),
                            .integer, .real => {
                                const adj = (-item_tok.real_val / 1000.0) * self.state.font_size * th;
                                const trans = Matrix.initTranslate(adj, 0.0);
                                self.state.text_matrix = trans.multiply(self.state.text_matrix);
                            },
                            else => {},
                        }
                    }
                } else if (std.mem.eql(u8, op, "'")) {
                    const trans = Matrix.initTranslate(0, -self.state.leading);
                    self.state.text_matrix = trans.multiply(self.state.text_line_matrix);
                    self.state.text_line_matrix = self.state.text_matrix;
                    if (arg_stack.items.len >= 1) {
                        const str_tok = arg_stack.pop().?;
                        try self.renderString(str_tok.slice);
                    }
                } else if (std.mem.eql(u8, op, "\"")) {
                    if (arg_stack.items.len >= 3) {
                        const str_tok = arg_stack.pop().?;
                        self.state.char_spacing = arg_stack.pop().?.real_val;
                        self.state.word_spacing = arg_stack.pop().?.real_val;
                        const trans = Matrix.initTranslate(0, -self.state.leading);
                        self.state.text_matrix = trans.multiply(self.state.text_line_matrix);
                        self.state.text_line_matrix = self.state.text_matrix;
                        try self.renderString(str_tok.slice);
                    }
                } else if (std.mem.eql(u8, op, "Do")) {
                    if (arg_stack.items.len >= 1) {
                        const name_tok = arg_stack.pop().?;
                        try self.renderXObject(name_tok.slice);
                    }
                } else if (std.mem.eql(u8, op, "BI")) {
                    arg_stack.clearRetainingCapacity();
                    try self.renderInlineImage(&lexer);
                } else if (std.mem.eql(u8, op, "gs")) {
                    if (arg_stack.items.len >= 1) {
                        const name_tok = arg_stack.pop().?;
                        try self.applyExtGState(name_tok.slice);
                    }
                } else if (std.mem.eql(u8, op, "sh")) {
                    if (arg_stack.items.len >= 1) {
                        const name_tok = arg_stack.pop().?;
                        try self.renderShading(name_tok.slice);
                    }
                }

                arg_stack.clearRetainingCapacity();
            } else {
                try arg_stack.append(self.allocator, tok);
            }
        }
    }

    fn buildClosedDevEdges(self: *Interpreter, bbox: *BoundingBox) !void {
        self.scratch_edges.clearRetainingCapacity();
        for (self.current_path.items) |seg| {
            const p0_dev = self.state.ctm.transformPoint(seg.p0);
            const p1_dev = self.state.ctm.transformPoint(seg.p1);
            bbox.includePoint(p0_dev);
            bbox.includePoint(p1_dev);
            if (Edge.init(p0_dev, p1_dev)) |e| {
                try self.scratch_edges.append(self.allocator, e);
            }
        }
        // Implicitly close any open subpaths for fill/clip per PDF 1.7 §8.5.3.3.1
        for (self.subpaths.items) |sp| {
            if (sp.has_segs and !sp.closed and sp.end.distance(sp.start) > 1e-6) {
                const p0_dev = self.state.ctm.transformPoint(sp.end);
                const p1_dev = self.state.ctm.transformPoint(sp.start);
                if (Edge.init(p0_dev, p1_dev)) |e| {
                    try self.scratch_edges.append(self.allocator, e);
                }
            }
        }
    }

    fn pushClipFromScratchEdges(self: *Interpreter, rule: raster.FillRule, pbox: BoundingBox) !void {
        std.mem.sort(Edge, self.scratch_edges.items, {}, Edge.lessThanY0);
        const clip_edges = try self.arena.allocator().dupe(Edge, self.scratch_edges.items);
        const new_clip = raster.ClipPath{
            .edges = clip_edges,
            .rule = rule,
            .bbox = pbox,
        };
        var new_clips = try self.arena.allocator().alloc(raster.ClipPath, self.state.clips.len + 1);
        @memcpy(new_clips[0..self.state.clips.len], self.state.clips);
        new_clips[self.state.clips.len] = new_clip;
        self.state.clips = new_clips;

        if (self.state.clip_box) |cb| {
            self.state.clip_box = cb.intersect(pbox);
        } else {
            self.state.clip_box = pbox;
        }
    }

    fn emitEdgesFillCommand(self: *Interpreter, bbox: BoundingBox, color: Color, rule: raster.FillRule) !void {
        if (self.scratch_edges.items.len == 0) return;
        std.mem.sort(Edge, self.scratch_edges.items, {}, Edge.lessThanY0);
        const edges = try self.arena.allocator().dupe(Edge, self.scratch_edges.items);
        var final_bbox = bbox;
        if (self.state.clip_box) |cb| {
            final_bbox = final_bbox.intersect(cb);
        }
        if (!final_bbox.isEmpty()) {
            try self.commands.append(self.allocator, .{
                .fill = .{
                    .edges = edges,
                    .color = color,
                    .rule = rule,
                    .bbox = final_bbox,
                    .clips = self.state.clips,
                    .smask = self.state.effectiveSoftMask(),
                },
            });
        }
    }

    fn buildTransformedRectEdges(self: *Interpreter, bx0: f64, by0: f64, bx1: f64, by1: f64) !BoundingBox {
        const min_bx = @min(bx0, bx1);
        const max_bx = @max(bx0, bx1);
        const min_by = @min(by0, by1);
        const max_by = @max(by0, by1);

        const c0 = self.state.ctm.transformPoint(Point.init(min_bx, min_by));
        const c1 = self.state.ctm.transformPoint(Point.init(max_bx, min_by));
        const c2 = self.state.ctm.transformPoint(Point.init(max_bx, max_by));
        const c3 = self.state.ctm.transformPoint(Point.init(min_bx, max_by));

        var rbox = BoundingBox{};
        rbox.includePoint(c0);
        rbox.includePoint(c1);
        rbox.includePoint(c2);
        rbox.includePoint(c3);

        self.scratch_edges.clearRetainingCapacity();
        if (Edge.init(c0, c1)) |e| try self.scratch_edges.append(self.allocator, e);
        if (Edge.init(c1, c2)) |e| try self.scratch_edges.append(self.allocator, e);
        if (Edge.init(c2, c3)) |e| try self.scratch_edges.append(self.allocator, e);
        if (Edge.init(c3, c0)) |e| try self.scratch_edges.append(self.allocator, e);
        return rbox;
    }

    fn paintPath(self: *Interpreter, rule: raster.FillRule) !void {
        if (self.current_path.items.len == 0) return;

        var bbox = BoundingBox{};
        try self.buildClosedDevEdges(&bbox);
        try self.emitEdgesFillCommand(bbox, self.state.effectiveFillColor(), rule);
    }

    fn strokeCurrentPath(self: *Interpreter) !void {
        if (self.current_path.items.len == 0) return;

        const ctm = self.state.ctm;
        const sx = @sqrt(ctm.a * ctm.a + ctm.b * ctm.b);
        const sy = @sqrt(ctm.c * ctm.c + ctm.d * ctm.d);
        const dot_xy = ctm.a * ctm.c + ctm.b * ctm.d;
        const max_s = @max(sx, sy);
        const is_isotropic = (sx > 1e-12 and sy > 1e-12 and
            @abs(sx - sy) <= 1e-3 * max_s and
            @abs(dot_xy) <= 1e-3 * sx * sy);

        // Apply line dash pattern in user space when active
        const user_segs: []const Segment = if (self.state.dash_array.len > 0) blk: {
            self.scratch_dashed_segments.clearRetainingCapacity();
            const user_tol = 1e-4 / @max(1e-6, max_s);
            try Stroker.dashSegments(
                self.current_path.items,
                self.state.dash_array,
                self.state.dash_phase,
                user_tol,
                &self.scratch_dashed_segments,
                self.allocator,
            );
            break :blk self.scratch_dashed_segments.items;
        } else self.current_path.items;

        if (user_segs.len == 0) return;

        self.scratch_stroke_polys.clearRetainingCapacity();
        self.scratch_edges.clearRetainingCapacity();
        var bbox = BoundingBox{};

        if (self.state.line_width == 0.0 or is_isotropic) {
            // Transform segments to device space and stroke at true geometric width.
            // PDF 1.7 §8.4.3.2: line_width == 0 renders as 1 device pixel hairline;
            // positive widths (e.g. 0.25pt CAD lines) render at true width with 0.15px visibility floor.
            self.scratch_dev_segments.clearRetainingCapacity();
            for (user_segs) |seg| {
                try self.scratch_dev_segments.append(self.allocator, Segment.init(
                    ctm.transformPoint(seg.p0),
                    ctm.transformPoint(seg.p1),
                ));
            }
            const scale_factor = if (sx > 1e-12) sx else self.scale;
            const dev_line_width = if (self.state.line_width == 0.0)
                1.0
            else
                @max(0.15, self.state.line_width * scale_factor);

            try Stroker.strokeSegments(
                self.scratch_dev_segments.items,
                dev_line_width,
                self.state.line_cap,
                self.state.line_join,
                self.state.miter_limit,
                &self.scratch_stroke_polys,
                self.allocator,
            );

            for (self.scratch_stroke_polys.items) |seg| {
                bbox.includePoint(seg.p0);
                bbox.includePoint(seg.p1);
                if (Edge.init(seg.p0, seg.p1)) |e| {
                    try self.scratch_edges.append(self.allocator, e);
                }
            }
        } else {
            // Anisotropic / sheared CTM: stroke in user space then transform outline to device space
            const safe_max_s = @max(1e-6, max_s);
            const user_tol = 1e-4 / safe_max_s;
            try Stroker.strokeSegmentsScaled(
                user_segs,
                self.state.line_width,
                self.state.line_cap,
                self.state.line_join,
                self.state.miter_limit,
                user_tol,
                safe_max_s,
                &self.scratch_stroke_polys,
                self.allocator,
            );

            for (self.scratch_stroke_polys.items) |seg| {
                const p0_dev = ctm.transformPoint(seg.p0);
                const p1_dev = ctm.transformPoint(seg.p1);
                bbox.includePoint(p0_dev);
                bbox.includePoint(p1_dev);
                if (Edge.init(p0_dev, p1_dev)) |e| {
                    try self.scratch_edges.append(self.allocator, e);
                }
            }
        }

        try self.emitEdgesFillCommand(bbox, self.state.effectiveStrokeColor(), .non_zero);
    }

    fn resolveFontEncoding(self: *Interpreter, fdict: Dict) anyerror![256]u32 {
        var enc = WIN_ANSI_ENCODING;
        const enc_entry = fdict.get("Encoding") orelse return enc;
        const resolved = (try self.resolveObjectSoft(enc_entry)) orelse return enc;
        switch (resolved) {
            .name => |n| {
                if (std.mem.eql(u8, n, "MacRomanEncoding")) {
                    enc = MAC_ROMAN_ENCODING;
                } else if (std.mem.eql(u8, n, "StandardEncoding")) {
                    enc = STANDARD_ENCODING;
                } else {
                    enc = WIN_ANSI_ENCODING;
                }
            },
            .dict => |ed| {
                if (ed.getName("BaseEncoding")) |base_name| {
                    if (std.mem.eql(u8, base_name, "MacRomanEncoding")) {
                        enc = MAC_ROMAN_ENCODING;
                    } else if (std.mem.eql(u8, base_name, "StandardEncoding")) {
                        enc = STANDARD_ENCODING;
                    } else {
                        enc = WIN_ANSI_ENCODING;
                    }
                }
                if (ed.get("Differences")) |diff_obj| {
                    if (try self.resolveObjectSoft(diff_obj)) |rdiff| {
                        if (rdiff == .array) {
                            var code: usize = 0;
                            for (rdiff.array) |item| {
                                const r_item = (try self.resolveObjectSoft(item)) orelse item;
                                switch (r_item) {
                                    .int => |iv| {
                                        if (iv >= 0 and iv <= 255) code = @intCast(iv);
                                    },
                                    .name => |gname| {
                                        if (code < 256) {
                                            if (aglNameToUnicode(gname)) |cp| {
                                                enc[code] = cp;
                                            }
                                            code += 1;
                                        }
                                    },
                                    else => {},
                                }
                            }
                        }
                    }
                }
            },
            else => {},
        }
        return enc;
    }

    fn extractFontFile2(self: *Interpreter, dict: Dict) anyerror!?TrueTypeFont {
        const fd_obj = dict.get("FontDescriptor") orelse return null;
        const fd_res = (try self.resolveObjectSoft(fd_obj)) orelse return null;
        if (fd_res != .dict) return null;
        const ff2_obj = fd_res.dict.get("FontFile2") orelse return null;
        const ff2_res = (try self.resolveObjectSoft(ff2_obj)) orelse return null;
        if (ff2_res != .stream) return null;
        const font_data = self.doc.decompressStreamAlloc(ff2_res.stream, self.arena.allocator()) catch |err| switch (err) {
            error.OutOfMemory, error.CircularReference => return err,
            else => return null,
        };
        return TrueTypeFont.init(font_data);
    }

    pub fn getOrLoadFont(self: *Interpreter, font_name: []const u8) anyerror!?*const LoadedFont {
        const clean_name = if (std.mem.startsWith(u8, font_name, "/")) font_name[1..] else font_name;

        // Look up raw font object in active_resources, enclosing ancestor Form resources, then page.resources
        var raw_font_obj: ?Object = null;
        var res_ptr: usize = 0;
        var check_list: [34]?Dict = undefined;
        var check_len: usize = 0;
        check_list[check_len] = self.active_resources;
        check_len += 1;
        var ridx = self.resource_depth;
        while (ridx > 0) {
            ridx -= 1;
            check_list[check_len] = self.resource_stack[ridx];
            check_len += 1;
        }
        check_list[check_len] = self.page.resources;
        check_len += 1;

        for (check_list[0..check_len]) |maybe_res| {
            const res = maybe_res orelse continue;
            const fonts_dict = (self.doc.resolveDictEntry(res, "Font") catch |err| switch (err) {
                error.OutOfMemory, error.CircularReference => return err,
                else => null,
            }) orelse continue;
            if (fonts_dict.get(clean_name)) |fobj| {
                raw_font_obj = fobj;
                res_ptr = @intFromPtr(fonts_dict.entries.ptr);
                break;
            }
        }
        const font_obj = raw_font_obj orelse return null;
        const cache_key_id: ?u32 = if (font_obj == .ref) font_obj.ref.id else null;

        // Collision-free cache lookup by indirect object ID (or resource dict pointer + name)
        for (self.loaded_fonts.items) |*entry| {
            if (cache_key_id) |kid| {
                if (entry.cache_key_id == kid) return entry;
            } else {
                if (entry.cache_key_id == null and entry.res_ptr == res_ptr and std.mem.eql(u8, entry.name, clean_name)) {
                    return entry;
                }
            }
        }

        const resolved = (try self.resolveObjectSoft(font_obj)) orelse return null;
        if (resolved != .dict) return null;

        const fdict = resolved.dict;
        const subtype = fdict.getName("Subtype") orelse "";
        const enc_name = fdict.getName("Encoding") orelse "";
        var is_cid = std.mem.eql(u8, subtype, "Type0") or std.mem.startsWith(u8, enc_name, "Identity");
        const encoding = try self.resolveFontEncoding(fdict);

        var maybe_ttf: ?TrueTypeFont = null;

        // 1. Check DescendantFonts for Type0 / CID fonts
        if (fdict.get("DescendantFonts")) |df_obj| {
            if (try self.resolveObjectSoft(df_obj)) |df_res| {
                var target_dict: ?Dict = null;
                if (df_res == .array and df_res.array.len > 0) {
                    if (try self.resolveObjectSoft(df_res.array[0])) |first_df| {
                        if (first_df == .dict) target_dict = first_df.dict;
                    }
                } else if (df_res == .dict) {
                    target_dict = df_res.dict;
                }
                if (target_dict) |desc_dict| {
                    is_cid = true;
                    maybe_ttf = try self.extractFontFile2(desc_dict);
                }
            }
        }

        // 2. Direct FontDescriptor on font dictionary
        if (maybe_ttf == null) {
            maybe_ttf = try self.extractFontFile2(fdict);
        }

        try self.loaded_fonts.append(self.allocator, .{
            .cache_key_id = cache_key_id,
            .res_ptr = res_ptr,
            .name = clean_name,
            .font = maybe_ttf,
            .is_cid = is_cid,
            .encoding = encoding,
        });
        return &self.loaded_fonts.items[self.loaded_fonts.items.len - 1];
    }

    fn renderString(self: *Interpreter, text: []const u8) !void {
        const maybe_loaded = try self.getOrLoadFont(self.state.font_name);

        const th = self.state.text_h_scale / 100.0;

        if (maybe_loaded) |loaded| {
            if (loaded.is_cid) {
                if (loaded.font) |*ttf| {
                    // Type0 / 2-byte Identity CID string
                    const glyph_scale = self.state.font_size / ttf.units_per_em;
                    var i: usize = 0;
                    while (i + 1 < text.len) : (i += 2) {
                        const cid = (@as(u16, text[i]) << 8) | text[i + 1];
                        const outline = ttf.getGlyphForIndex(cid, self.allocator) catch |err| switch (err) {
                            error.OutOfMemory => return err,
                            else => standard_glyphs.GlyphOutline{
                                .advance = ttf.units_per_em * 0.6,
                                .segments = &.{},
                            },
                        };
                        defer self.allocator.free(outline.segments);

                        try self.drawGlyphOutline(outline, glyph_scale);

                        const adv = (outline.advance * glyph_scale + self.state.char_spacing) * th;
                        const advance_trans = Matrix.initTranslate(adv, 0.0);
                        self.state.text_matrix = advance_trans.multiply(self.state.text_matrix);
                    }
                    return;
                }
            }
        }

        // Standard 1-byte character string with full /Encoding mapping & exact UPEM scaling
        const encoding_tbl = if (maybe_loaded) |l| &l.encoding else &WIN_ANSI_ENCODING;
        const maybe_ttf: ?*const TrueTypeFont = if (maybe_loaded) |l| (if (l.font) |*f| f else null) else null;

        for (text) |ch| {
            const unicode_cp = encoding_tbl[ch];

            var ttf_outline: ?standard_glyphs.GlyphOutline = null;
            if (maybe_ttf) |ttf| {
                ttf_outline = try ttf.tryGetGlyphForUnicode(unicode_cp, self.allocator);
                if (ttf_outline == null and unicode_cp != ch) {
                    ttf_outline = try ttf.tryGetGlyphForUnicode(ch, self.allocator);
                }
                if (ttf_outline == null) {
                    // Microsoft Symbol private-use encoding fallback (0xF000 + byte)
                    ttf_outline = try ttf.tryGetGlyphForUnicode(0xF000 + @as(u32, ch), self.allocator);
                }
            }

            const outline = if (ttf_outline) |o| o else try standard_glyphs.StandardFont.getGlyphForUnicode(unicode_cp, self.allocator);
            defer self.allocator.free(outline.segments);

            const font_upem: f64 = if (ttf_outline != null) maybe_ttf.?.units_per_em else 1000.0;
            const glyph_scale = self.state.font_size / font_upem;

            try self.drawGlyphOutline(outline, glyph_scale);

            // Advance text matrix
            const adv = (outline.advance * glyph_scale + self.state.char_spacing + (if (ch == ' ') self.state.word_spacing else 0.0)) * th;
            const advance_trans = Matrix.initTranslate(adv, 0.0);
            self.state.text_matrix = advance_trans.multiply(self.state.text_matrix);
        }
    }

    fn drawGlyphOutline(self: *Interpreter, outline: standard_glyphs.GlyphOutline, glyph_scale: f64) !void {
        if (outline.segments.len == 0) return;

        // ISO 32000-1 Table 106 Text Rendering Modes:
        // 0=fill, 1=stroke, 2=fill+stroke, 3=invisible, 4=fill+clip, 5=stroke+clip, 6=fill+stroke+clip, 7=clip-only
        const tr = self.state.text_render_mode;
        if (tr == 3 or tr == 7) return;
        const do_fill = (tr == 0 or tr == 2 or tr == 4 or tr == 6);
        const do_stroke = (tr == 1 or tr == 2 or tr == 5 or tr == 6);

        const th = self.state.text_h_scale / 100.0;
        const trise = self.state.text_rise;
        const render_mat = Matrix.init(th, 0.0, 0.0, 1.0, 0.0, trise);
        const glyph_matrix = render_mat.multiply(self.state.text_matrix).multiply(self.state.ctm);

        if (do_fill) {
            self.scratch_edges.clearRetainingCapacity();
            var bbox = BoundingBox{};

            for (outline.segments) |seg| {
                const p0_local = Point.init(seg.p0.x * glyph_scale, seg.p0.y * glyph_scale);
                const p1_local = Point.init(seg.p1.x * glyph_scale, seg.p1.y * glyph_scale);

                const p0_dev = glyph_matrix.transformPoint(p0_local);
                const p1_dev = glyph_matrix.transformPoint(p1_local);

                bbox.includePoint(p0_dev);
                bbox.includePoint(p1_dev);

                if (Edge.init(p0_dev, p1_dev)) |e| {
                    try self.scratch_edges.append(self.allocator, e);
                }
            }

            try self.emitEdgesFillCommand(bbox, self.state.effectiveFillColor(), .non_zero);
        }

        if (do_stroke) {
            self.scratch_dev_segments.clearRetainingCapacity();
            for (outline.segments) |seg| {
                const p0_local = Point.init(seg.p0.x * glyph_scale, seg.p0.y * glyph_scale);
                const p1_local = Point.init(seg.p1.x * glyph_scale, seg.p1.y * glyph_scale);
                try self.scratch_dev_segments.append(self.allocator, Segment.init(
                    glyph_matrix.transformPoint(p0_local),
                    glyph_matrix.transformPoint(p1_local),
                ));
            }
            const sx = @sqrt(self.state.ctm.a * self.state.ctm.a + self.state.ctm.b * self.state.ctm.b);
            const scale_factor = if (sx > 1e-12) sx else self.scale;
            const dev_line_width = if (self.state.line_width == 0.0) 1.0 else @max(0.15, self.state.line_width * scale_factor);

            self.scratch_stroke_polys.clearRetainingCapacity();
            try Stroker.strokeSegments(
                self.scratch_dev_segments.items,
                dev_line_width,
                self.state.line_cap,
                self.state.line_join,
                self.state.miter_limit,
                &self.scratch_stroke_polys,
                self.allocator,
            );

            self.scratch_edges.clearRetainingCapacity();
            var sbox = BoundingBox{};
            for (self.scratch_stroke_polys.items) |seg| {
                sbox.includePoint(seg.p0);
                sbox.includePoint(seg.p1);
                if (Edge.init(seg.p0, seg.p1)) |e| {
                    try self.scratch_edges.append(self.allocator, e);
                }
            }
            try self.emitEdgesFillCommand(sbox, self.state.effectiveStrokeColor(), .non_zero);
        }
    }

    fn lookupResourceIn(self: *Interpreter, maybe_res: ?Dict, category: []const u8, name: []const u8) anyerror!?Object {
        const res = maybe_res orelse return null;
        const cat_entry = res.get(category) orelse return null;
        const cat_resolved = (try self.resolveObjectSoft(cat_entry)) orelse return null;
        if (cat_resolved != .dict) return null;
        const ref_obj = cat_resolved.dict.get(name) orelse return null;
        return try self.resolveObjectSoft(ref_obj);
    }

    fn lookupResource(self: *Interpreter, category: []const u8, name: []const u8) anyerror!?Object {
        if (try self.lookupResourceIn(self.active_resources, category, name)) |obj| return obj;
        var ridx = self.resource_depth;
        while (ridx > 0) {
            ridx -= 1;
            if (try self.lookupResourceIn(self.resource_stack[ridx], category, name)) |obj| return obj;
        }
        if (try self.lookupResourceIn(self.page.resources, category, name)) |obj| return obj;
        return null;
    }

    pub const SeparationInfo = struct {
        alt_comps: u8,
        alt_is_cmyk: bool,
        tint_fn: ?Object,
    };

    pub const ResolvedColorSpace = union(enum) {
        gray,
        rgb,
        cmyk,
        separation: SeparationInfo,
        indexed: struct {
            base_comps: u8,
            base_sep: ?SeparationInfo = null,
            hival: u32,
            palette: []const u8,
        },
    };

    fn resolveColorSpace(self: *Interpreter, cs_obj: ?Object) anyerror!ResolvedColorSpace {
        return self.resolveColorSpaceDepth(cs_obj, 0);
    }

    fn resolveColorSpaceDepth(self: *Interpreter, cs_obj: ?Object, depth: u32) anyerror!ResolvedColorSpace {
        if (cs_obj == null or depth >= 16) return .rgb;

        return switch (cs_obj.?) {
            .name => |name| {
                if (std.mem.eql(u8, name, "DeviceRGB") or std.mem.eql(u8, name, "RGB")) {
                    return .rgb;
                } else if (std.mem.eql(u8, name, "DeviceGray") or std.mem.eql(u8, name, "G")) {
                    return .gray;
                } else if (std.mem.eql(u8, name, "DeviceCMYK") or std.mem.eql(u8, name, "CMYK")) {
                    return .cmyk;
                } else {
                    const res_cs = self.lookupResource("ColorSpace", name) catch |err| switch (err) {
                        error.OutOfMemory, error.CircularReference => return err,
                        else => null,
                    };
                    if (res_cs) |rcs| {
                        return try self.resolveColorSpaceDepth(rcs, depth + 1);
                    }
                    return .rgb;
                }
            },
            .ref => |r| {
                const resolved = self.doc.getObjectById(r.id) catch |err| switch (err) {
                    error.OutOfMemory, error.CircularReference => return err,
                    else => return .rgb,
                };
                return try self.resolveColorSpaceDepth(resolved, depth + 1);
            },
            .array => |arr| {
                if (arr.len == 0) return .rgb;
                const tag_obj = (try self.resolveObjectSoft(arr[0])) orelse return .rgb;
                const tag = switch (tag_obj) {
                    .name => |n| n,
                    else => return .rgb,
                };

                if (std.mem.eql(u8, tag, "Indexed") or std.mem.eql(u8, tag, "I")) {
                    if (arr.len < 4) return .rgb;
                    const base_obj = (try self.resolveObjectSoft(arr[1])) orelse return .rgb;
                    const base_cs = try self.resolveColorSpaceDepth(base_obj, depth + 1);
                    const hival_obj = (try self.resolveObjectSoft(arr[2])) orelse Object{ .int = 255 };
                    const hival_int = hival_obj.asInt() orelse 255;
                    const hival: u32 = @intCast(std.math.clamp(hival_int, 0, 255));

                    var base_sep: ?SeparationInfo = null;
                    const base_comps: u8 = switch (base_cs) {
                        .gray => 1,
                        .rgb => 3,
                        .cmyk => 4,
                        .separation => |sep| blk: {
                            // ISO 32000-1 §8.6.6.3: Separation / 1-colorant DeviceN base has 1 tint byte per entry
                            base_sep = sep;
                            break :blk 1;
                        },
                        .indexed => |idx_info| idx_info.base_comps,
                    };

                    const lookup_obj = (try self.resolveObjectSoft(arr[3])) orelse return .rgb;
                    var palette_data: []const u8 = &.{};
                    switch (lookup_obj) {
                        .string => |s| palette_data = s,
                        .stream => |stm| {
                            palette_data = self.doc.decompressStreamAlloc(stm, self.arena.allocator()) catch |err| switch (err) {
                                error.OutOfMemory, error.CircularReference => return err,
                                else => &.{},
                            };
                        },
                        else => {},
                    }

                    return ResolvedColorSpace{
                        .indexed = .{
                            .base_comps = base_comps,
                            .base_sep = base_sep,
                            .hival = hival,
                            .palette = palette_data,
                        },
                    };
                } else if (std.mem.eql(u8, tag, "ICCBased")) {
                    if (arr.len >= 2) {
                        const icc_stream_obj = (try self.resolveObjectSoft(arr[1])) orelse return .rgb;
                        if (icc_stream_obj == .stream) {
                            const n = icc_stream_obj.stream.dict.getInt("N") orelse 3;
                            if (n == 1) return .gray;
                            if (n == 4) return .cmyk;
                            return .rgb;
                        }
                    }
                    return .rgb;
                } else if (std.mem.eql(u8, tag, "Separation")) {
                    var alt_comps: u8 = 3;
                    var alt_is_cmyk = false;
                    if (arr.len >= 3) {
                        const alt_obj = (try self.resolveObjectSoft(arr[2])) orelse Object{ .name = "DeviceRGB" };
                        const alt_cs = try self.resolveColorSpaceDepth(alt_obj, depth + 1);
                        switch (alt_cs) {
                            .gray => alt_comps = 1,
                            .rgb => alt_comps = 3,
                            .cmyk => {
                                alt_comps = 4;
                                alt_is_cmyk = true;
                            },
                            .separation => |s| {
                                alt_comps = s.alt_comps;
                                alt_is_cmyk = s.alt_is_cmyk;
                            },
                            .indexed => |idx_info| alt_comps = idx_info.base_comps,
                        }
                    }
                    return ResolvedColorSpace{
                        .separation = .{
                            .alt_comps = alt_comps,
                            .alt_is_cmyk = alt_is_cmyk,
                            .tint_fn = if (arr.len >= 4) arr[3] else null,
                        },
                    };
                } else if (std.mem.eql(u8, tag, "DeviceN")) {
                    // Single-colorant DeviceN behaves identically to Separation with tintTransform
                    if (arr.len >= 4) {
                        const names_obj = (try self.resolveObjectSoft(arr[1])) orelse Object.null;
                        if (names_obj == .array and names_obj.array.len == 1) {
                            const alt_obj = (try self.resolveObjectSoft(arr[2])) orelse Object{ .name = "DeviceCMYK" };
                            const alt_cs = try self.resolveColorSpaceDepth(alt_obj, depth + 1);
                            const alt_comps: u8 = switch (alt_cs) {
                                .gray => 1,
                                .rgb => 3,
                                .cmyk => 4,
                                .separation => |s| s.alt_comps,
                                .indexed => |idx_info| idx_info.base_comps,
                            };
                            return ResolvedColorSpace{
                                .separation = .{
                                    .alt_comps = alt_comps,
                                    .alt_is_cmyk = if (alt_cs == .separation) alt_cs.separation.alt_is_cmyk else (alt_cs == .cmyk),
                                    .tint_fn = arr[3],
                                },
                            };
                        }
                    }
                    if (arr.len >= 3) {
                        const alt_obj = (try self.resolveObjectSoft(arr[2])) orelse return .cmyk;
                        return try self.resolveColorSpaceDepth(alt_obj, depth + 1);
                    }
                    return .cmyk;
                } else if (std.mem.eql(u8, tag, "CalRGB")) {
                    return .rgb;
                } else if (std.mem.eql(u8, tag, "CalGray")) {
                    return .gray;
                }
                return .rgb;
            },
            else => .rgb,
        };
    }

    fn resolveBoolEntry(self: *Interpreter, dict: Dict, key: []const u8) anyerror!bool {
        const obj = dict.get(key) orelse return false;
        const resolved = (try self.resolveObjectSoft(obj)) orelse return false;
        return switch (resolved) {
            .bool => |b| b,
            else => false,
        };
    }

    fn resolveIntEntry(self: *Interpreter, dict: Dict, key: []const u8) anyerror!?i64 {
        const obj = dict.get(key) orelse return null;
        const resolved = (try self.resolveObjectSoft(obj)) orelse return null;
        return resolved.asInt();
    }

    fn resolveRealEntry(self: *Interpreter, dict: Dict, key: []const u8) anyerror!?f64 {
        const obj = dict.get(key) orelse return null;
        const resolved = (try self.resolveObjectSoft(obj)) orelse return null;
        return resolved.asReal();
    }

    fn resolveArrayEntry(self: *Interpreter, dict: Dict, key: []const u8) anyerror!?[]Object {
        const obj = dict.get(key) orelse return null;
        const resolved = (try self.resolveObjectSoft(obj)) orelse return null;
        return switch (resolved) {
            .array => |a| a,
            else => null,
        };
    }

    fn streamHasFilter(self: *Interpreter, dict: Dict, long_name: []const u8, short_name: []const u8) anyerror!bool {
        const fobj = dict.get("Filter") orelse dict.get("F") orelse return false;
        const rf = (try self.resolveObjectSoft(fobj)) orelse return false;
        switch (rf) {
            .name => |n| return std.mem.eql(u8, n, long_name) or std.mem.eql(u8, n, short_name),
            .array => |arr| {
                for (arr) |item| {
                    const r_item = (try self.resolveObjectSoft(item)) orelse item;
                    if (r_item == .name and (std.mem.eql(u8, r_item.name, long_name) or std.mem.eql(u8, r_item.name, short_name))) {
                        return true;
                    }
                }
            },
            else => {},
        }
        return false;
    }

    fn hasInvertedDecode(self: *Interpreter, dict: Dict) anyerror!bool {
        const d_arr = (try self.resolveArrayEntry(dict, "Decode")) orelse (try self.resolveArrayEntry(dict, "D")) orelse return false;
        if (d_arr.len >= 2) {
            const d0 = d_arr[0].asReal() orelse 0.0;
            const d1 = d_arr[1].asReal() orelse 1.0;
            return d0 > d1;
        }
        return false;
    }

    /// Applies ISO 32000-1 Table 90 linear /Decode mapping per component (zero-copy fast path for [0 1 ...]).
    fn applyDecodeArray(
        self: *Interpreter,
        dict: Dict,
        data: []const u8,
        total_pixels: usize,
        comps: u8,
    ) ![]const u8 {
        const d_arr = (try self.resolveArrayEntry(dict, "Decode")) orelse (try self.resolveArrayEntry(dict, "D")) orelse return data;
        if (d_arr.len < @as(usize, comps) * 2) return data;

        var dmin: [4]f64 = .{ 0.0, 0.0, 0.0, 0.0 };
        var dmax: [4]f64 = .{ 1.0, 1.0, 1.0, 1.0 };
        var is_identity = true;
        const nc: usize = @min(@as(usize, comps), 4);
        for (0..nc) |c| {
            const lo = d_arr[c * 2].asReal() orelse 0.0;
            const hi = d_arr[c * 2 + 1].asReal() orelse 1.0;
            dmin[c] = if (std.math.isFinite(lo)) lo else 0.0;
            dmax[c] = if (std.math.isFinite(hi)) hi else 1.0;
            if (@abs(dmin[c] - 0.0) > 1e-6 or @abs(dmax[c] - 1.0) > 1e-6) {
                is_identity = false;
            }
        }
        if (is_identity) return data;

        const out_len = std.math.mul(usize, total_pixels, @as(usize, comps)) catch return data;
        const out = try self.arena.allocator().alloc(u8, out_len);
        const inv255: f64 = 1.0 / 255.0;
        for (0..total_pixels) |p| {
            const base = p * @as(usize, comps);
            for (0..nc) |c| {
                const raw: f64 = if (base + c < data.len) @floatFromInt(data[base + c]) else 0.0;
                const mapped = dmin[c] + (raw * inv255) * (dmax[c] - dmin[c]);
                out[base + c] = @intFromFloat(geom.safeClamp01(mapped) * 255.0 + 0.5);
            }
        }
        return out;
    }

    inline fn safeFloatToIndex(mapped: f64, hival: u32) usize {
        if (!std.math.isFinite(mapped)) {
            if (std.math.isNan(mapped) or mapped < 0.0) return 0;
            return @intCast(hival);
        }
        return @intFromFloat(std.math.clamp(@round(mapped), 0.0, @as(f64, @floatFromInt(hival))));
    }

    fn unpackStencilMaskAlpha(
        alloc: std.mem.Allocator,
        data: []const u8,
        w: u32,
        h: u32,
        invert: bool,
    ) !?[]u8 {
        const total_pixels = std.math.mul(usize, @as(usize, w), @as(usize, h)) catch return null;
        if (total_pixels == 0) return null;
        const row_stride: usize = ((@as(usize, w) - 1) / 8) + 1;
        const alpha_buf = try alloc.alloc(u8, total_pixels);
        for (0..h) |y| {
            const row_off = y * row_stride;
            const row_src = if (row_off < data.len) data[row_off..@min(data.len, row_off + row_stride)] else &.{};
            for (0..w) |x| {
                const byte_idx = x >> 3;
                const bit_idx = @as(u3, @truncate(7 - (x & 7)));
                const bit = if (byte_idx < row_src.len) (row_src[byte_idx] >> bit_idx) & 1 else 1;
                const is_painted = if (invert) (bit == 1) else (bit == 0);
                alpha_buf[y * w + x] = if (is_painted) 255 else 0;
            }
        }
        return alpha_buf;
    }

    fn unpackImageSamples(
        alloc: std.mem.Allocator,
        decomp: []const u8,
        w: u32,
        h: u32,
        comps: u8,
        bpc: u32,
        is_indexed: bool,
    ) !?[]const u8 {
        const total_pixels = std.math.mul(usize, @as(usize, w), @as(usize, h)) catch return null;
        const total_samples = std.math.mul(usize, total_pixels, @as(usize, comps)) catch return null;

        switch (bpc) {
            1, 2, 4 => {
                const w_comps = std.math.mul(usize, @as(usize, w), @as(usize, comps)) catch return null;
                const bits_per_row = std.math.mul(usize, w_comps, bpc) catch return null;
                const row_stride: usize = if (bits_per_row == 0) 0 else ((bits_per_row - 1) / 8) + 1;
                const up = try alloc.alloc(u8, total_samples);
                const mask: u8 = (@as(u8, 1) << @intCast(bpc)) - 1;

                for (0..h) |y| {
                    const row_off = y * row_stride;
                    const row_src = if (row_off < decomp.len) decomp[row_off..@min(decomp.len, row_off + row_stride)] else &.{};
                    for (0..w) |x| {
                        for (0..comps) |c| {
                            const bit_pos = (x * comps + c) * bpc;
                            const byte_idx = bit_pos >> 3;
                            const bit_offset: u3 = @intCast(8 - bpc - (bit_pos & 7));
                            const raw_sample = if (byte_idx < row_src.len) (row_src[byte_idx] >> bit_offset) & mask else 0;

                            const sample_val: u8 = if (is_indexed)
                                raw_sample
                            else switch (bpc) {
                                1 => raw_sample * 255,
                                2 => raw_sample * 85,
                                4 => (raw_sample << 4) | raw_sample,
                                else => unreachable,
                            };
                            up[(y * w + x) * comps + c] = sample_val;
                        }
                    }
                }
                return up;
            },
            8 => return decomp,
            16 => {
                const up = try alloc.alloc(u8, total_samples);
                for (0..total_samples) |k| {
                    up[k] = if (k * 2 < decomp.len) decomp[k * 2] else 0;
                }
                return up;
            },
            else => return null,
        }
    }

    fn renderInlineImage(self: *Interpreter, lexer: *Lexer) !void {
        const arena_alloc = self.arena.allocator();
        var entries: std.ArrayListUnmanaged(types.DictEntry) = .{};

        // 1. Read key-value pairs until "ID" (allocated in per-page arena, not doc.arena)
        while (true) {
            lexer.skipWhitespaceAndComments();
            if (lexer.cursor >= lexer.buffer.len) return;

            const tok = try lexer.nextToken(arena_alloc);
            if (tok.token_type == .eof) return;
            if (tok.token_type == .keyword and std.mem.eql(u8, tok.slice, "ID")) break;

            const key = tok.slice;
            const val_obj = try self.doc.parseObjectAtAlloc(lexer, arena_alloc);
            try entries.append(arena_alloc, .{ .key = key, .val = val_obj });
        }

        // 2. Consume single whitespace after "ID" (per PDF 1.7 §8.9.7: CRLF, CR, or LF counts as single whitespace)
        if (lexer.cursor < lexer.buffer.len) {
            if (lexer.cursor + 1 < lexer.buffer.len and lexer.buffer[lexer.cursor] == '\r' and lexer.buffer[lexer.cursor + 1] == '\n') {
                lexer.cursor += 2;
            } else if (lexer_mod.isWhitespace(lexer.buffer[lexer.cursor])) {
                lexer.cursor += 1;
            }
        }

        const inline_dict = Dict{ .entries = try entries.toOwnedSlice(arena_alloc) };
        const w_val = (try self.resolveIntEntry(inline_dict, "Width")) orelse (try self.resolveIntEntry(inline_dict, "W"));
        const h_val = (try self.resolveIntEntry(inline_dict, "Height")) orelse (try self.resolveIntEntry(inline_dict, "H"));
        const is_mask = (try self.resolveBoolEntry(inline_dict, "ImageMask")) or (try self.resolveBoolEntry(inline_dict, "IM"));
        // ISO 32000-1 §8.9.6.2 & §8.9.7: /ImageMask defaults /BPC to 1
        const bpc_raw = (try self.resolveIntEntry(inline_dict, "BitsPerComponent")) orelse
            ((try self.resolveIntEntry(inline_dict, "BPC")) orelse if (is_mask) @as(i64, 1) else @as(i64, 8));
        const has_filter = inline_dict.get("Filter") != null or inline_dict.get("F") != null;

        var expected_len: ?usize = null;
        if (!has_filter and w_val != null and h_val != null and w_val.? > 0 and h_val.? > 0 and bpc_raw > 0) {
            if (std.math.cast(usize, w_val.?)) |w_u| {
                if (std.math.cast(usize, h_val.?)) |h_u| {
                    if (std.math.cast(usize, bpc_raw)) |bpc_u| {
                        const c_count: usize = if (is_mask)
                            1
                        else if (inline_dict.get("ColorSpace") orelse inline_dict.get("CS")) |cs_val| blk: {
                            const rcs = try self.resolveColorSpace(cs_val);
                            break :blk switch (rcs) {
                                .gray, .indexed, .separation => 1,
                                .rgb => 3,
                                .cmyk => 4,
                            };
                        } else 3;

                        if (std.math.mul(usize, w_u, c_count)) |wc| {
                            if (std.math.mul(usize, wc, bpc_u)) |bits| {
                                const b_per_row: usize = if (bits == 0) 0 else ((bits - 1) / 8) + 1;
                                expected_len = std.math.mul(usize, h_u, b_per_row) catch null;
                            } else |_| {}
                        } else |_| {}
                    }
                }
            }
        }

        // 3. Scan for "EI" (always advancing cursor past EI or to EOF so raw bytes are never misparsed)
        const data_start = lexer.cursor;
        var data_end = data_start;
        var found_ei = false;

        if (expected_len) |exp| {
            if (exp <= lexer.buffer.len - data_start) {
                var scan = data_start + exp;
                while (scan < lexer.buffer.len and lexer_mod.isWhitespace(lexer.buffer[scan])) : (scan += 1) {}
                if (scan + 2 <= lexer.buffer.len and lexer.buffer[scan] == 'E' and lexer.buffer[scan + 1] == 'I') {
                    const next_ok = (scan + 2 >= lexer.buffer.len) or lexer_mod.isWhitespace(lexer.buffer[scan + 2]) or lexer_mod.isDelimiter(lexer.buffer[scan + 2]);
                    if (next_ok) {
                        data_end = data_start + exp;
                        lexer.cursor = scan + 2;
                        found_ei = true;
                    }
                }
            }
        }

        if (!found_ei) {
            var scan = data_start;
            while (scan + 2 <= lexer.buffer.len) : (scan += 1) {
                if (lexer.buffer[scan] == 'E' and lexer.buffer[scan + 1] == 'I') {
                    // ISO 32000-1 §8.9.7: EI must be preceded by PDF white-space and followed by white-space or delimiter
                    const prev_ws = (scan == data_start) or lexer_mod.isWhitespace(lexer.buffer[scan - 1]);
                    const next_del = (scan + 2 >= lexer.buffer.len) or lexer_mod.isWhitespace(lexer.buffer[scan + 2]) or lexer_mod.isDelimiter(lexer.buffer[scan + 2]);
                    if (prev_ws and next_del) {
                        // ISO 32000-1 §8.9.7: strip only the single whitespace delimiter (or CRLF)
                        // before EI so binary streams ending in 0x20/0x0A/0x0D/0x09 are not truncated.
                        data_end = scan;
                        if (data_end >= data_start + 2 and lexer.buffer[data_end - 2] == '\r' and lexer.buffer[data_end - 1] == '\n') {
                            data_end -= 2;
                        } else if (data_end > data_start and lexer_mod.isWhitespace(lexer.buffer[data_end - 1])) {
                            data_end -= 1;
                        }
                        lexer.cursor = scan + 2; // consume "EI"
                        found_ei = true;
                        break;
                    }
                }
            }
            if (!found_ei) {
                data_end = lexer.buffer.len;
                lexer.cursor = lexer.buffer.len;
            }
        }

        const inline_data = lexer.buffer[data_start..data_end];
        try self.renderImageStream(types.Stream{ .dict = inline_dict, .data = inline_data });
    }

    fn renderImageStream(self: *Interpreter, stm: types.Stream) !void {
        const arena_alloc = self.arena.allocator();

        const raw_w = (try self.resolveIntEntry(stm.dict, "Width")) orelse ((try self.resolveIntEntry(stm.dict, "W")) orelse 0);
        const raw_h = (try self.resolveIntEntry(stm.dict, "Height")) orelse ((try self.resolveIntEntry(stm.dict, "H")) orelse 0);
        var w: u32 = std.math.cast(u32, @max(0, raw_w)) orelse 0;
        var h: u32 = std.math.cast(u32, @max(0, raw_h)) orelse 0;

        const is_mask = (try self.resolveBoolEntry(stm.dict, "ImageMask")) or (try self.resolveBoolEntry(stm.dict, "IM"));
        const is_jpx = try self.streamHasFilter(stm.dict, "JPXDecode", "JPX");
        const raw_bpc = (try self.resolveIntEntry(stm.dict, "BitsPerComponent")) orelse
            ((try self.resolveIntEntry(stm.dict, "BPC")) orelse if (is_mask) @as(i64, 1) else @as(i64, 8));
        const bpc: u32 = std.math.cast(u32, raw_bpc) orelse return;
        if (!is_mask and !is_jpx and bpc != 1 and bpc != 2 and bpc != 4 and bpc != 8 and bpc != 16) return;

        // 1. Resolve ColorSpace
        const cs_obj = stm.dict.get("ColorSpace") orelse stm.dict.get("CS");
        const resolved_cs = if (is_mask) ResolvedColorSpace.gray else try self.resolveColorSpace(cs_obj);

        // 2. Decompress stream into per-page arena (skip single corrupt/unsupported image instead of aborting page)
        const decoded = self.doc.decompressImageStreamAlloc(stm, arena_alloc) catch |err| switch (err) {
            error.OutOfMemory, error.CircularReference => return err,
            else => return,
        };
        const decomp = decoded.data;

        // Prefer authoritative decoded dimensions from JPEG/JPX headers over potentially stale/bogus dict entries
        if (decoded.image_width) |dw| {
            if (decoded.image_height) |dh| {
                w = dw;
                h = dh;
            }
        } else if (jpx.parseJpxHeader(stm.data)) |jhdr| {
            if (w <= 1 or h <= 1) {
                w = jhdr.width;
                h = jhdr.height;
            }
        }
        if (w == 0 or h == 0 or w > std.math.maxInt(i32) or h > std.math.maxInt(i32)) return;

        const total_pixels = std.math.mul(usize, @as(usize, w), @as(usize, h)) catch return;

        var final_data: []const u8 = undefined;
        var final_comps: u8 = 3;
        var embedded_alpha: ?[]const u8 = null;

        if (is_mask) {
            // 1-bit ImageMask stencil per ISO 32000-1 §8.9.6.2
            const rgb_len = std.math.mul(usize, total_pixels, 3) catch return;
            const rgb_buf = try arena_alloc.alloc(u8, rgb_len);
            const invert = try self.hasInvertedDecode(stm.dict);
            const alpha_buf: []u8 = if (decoded.image_channels) |mask_ch| blk: {
                // DCTDecode / JPXDecode already yield 8-bit unpacked samples (0..255)
                const ch_stride: usize = @max(@as(usize, 1), @as(usize, mask_ch));
                const ab = try arena_alloc.alloc(u8, total_pixels);
                for (0..total_pixels) |p| {
                    const off = p * ch_stride;
                    const v: u8 = if (off < decomp.len) decomp[off] else 255;
                    const bit_is_one = v >= 128;
                    const is_painted = if (invert) bit_is_one else !bit_is_one;
                    ab[p] = if (is_painted) 255 else 0;
                }
                break :blk ab;
            } else (try unpackStencilMaskAlpha(arena_alloc, decomp, w, h, invert)) orelse return;

            const fc = self.state.fill_color;
            for (0..total_pixels) |p| {
                rgb_buf[p * 3 + 0] = fc.r;
                rgb_buf[p * 3 + 1] = fc.g;
                rgb_buf[p * 3 + 2] = fc.b;
            }

            try self.emitImageCommand(rgb_buf, w, h, 3, alpha_buf, w, h);
            return;
        } else {
            // DCTDecode & JPXDecode already yield 8-bit unpacked interleaved samples
            const already_8bit = (decoded.image_channels != null);
            const eff_bpc: u32 = if (already_8bit) 8 else bpc;

            var eff_cs = resolved_cs;
            var src_samples: []const u8 = decomp;
            var split_alpha = false;

            if (decoded.image_channels) |dec_ch| {
                const declared_ch: u8 = switch (resolved_cs) {
                    .indexed, .gray, .separation => 1,
                    .rgb => 3,
                    .cmyk => 4,
                };
                if (cs_obj == null or dec_ch != declared_ch) {
                    switch (dec_ch) {
                        1 => eff_cs = .gray,
                        2 => {
                            if (decoded.jpx_has_alpha) {
                                // JP2 2-channel Gray + Alpha (explicit opacity channel via cdef)
                                const gray_tmp = try arena_alloc.alloc(u8, total_pixels);
                                const a_tmp = try arena_alloc.alloc(u8, total_pixels);
                                for (0..total_pixels) |p| {
                                    const off = p * 2;
                                    gray_tmp[p] = if (off + 0 < decomp.len) decomp[off + 0] else 0;
                                    a_tmp[p] = if (off + 1 < decomp.len) decomp[off + 1] else 255;
                                }
                                src_samples = gray_tmp;
                                embedded_alpha = a_tmp;
                                eff_cs = .gray;
                                split_alpha = true;
                            } else {
                                return;
                            }
                        },
                        3 => eff_cs = .rgb,
                        4 => {
                            if (decoded.jpx_has_alpha) {
                                // JP2 4-channel RGBA (explicit opacity channel via cdef)
                                const rgb_len = std.math.mul(usize, total_pixels, 3) catch return;
                                const rgb_tmp = try arena_alloc.alloc(u8, rgb_len);
                                const a_tmp = try arena_alloc.alloc(u8, total_pixels);
                                for (0..total_pixels) |p| {
                                    const off = p * 4;
                                    rgb_tmp[p * 3 + 0] = if (off + 0 < decomp.len) decomp[off + 0] else 0;
                                    rgb_tmp[p * 3 + 1] = if (off + 1 < decomp.len) decomp[off + 1] else 0;
                                    rgb_tmp[p * 3 + 2] = if (off + 2 < decomp.len) decomp[off + 2] else 0;
                                    a_tmp[p] = if (off + 3 < decomp.len) decomp[off + 3] else 255;
                                }
                                src_samples = rgb_tmp;
                                embedded_alpha = a_tmp;
                                eff_cs = .rgb;
                                split_alpha = true;
                            } else {
                                eff_cs = .cmyk;
                            }
                        },
                        else => return,
                    }
                }
            }

            const raw_comps: u8 = switch (eff_cs) {
                .indexed, .gray, .separation => 1,
                .rgb => 3,
                .cmyk => 4,
            };

            const unpacked_samples = if (split_alpha)
                src_samples
            else
                (try unpackImageSamples(arena_alloc, src_samples, w, h, raw_comps, eff_bpc, eff_cs == .indexed)) orelse return;

            switch (eff_cs) {
                .gray => {
                    final_data = try self.applyDecodeArray(stm.dict, unpacked_samples, total_pixels, 1);
                    final_comps = 1;
                },
                .rgb => {
                    final_data = try self.applyDecodeArray(stm.dict, unpacked_samples, total_pixels, 3);
                    final_comps = 3;
                },
                .cmyk => {
                    const decoded_cmyk = try self.applyDecodeArray(stm.dict, unpacked_samples, total_pixels, 4);
                    const rgb_len = std.math.mul(usize, total_pixels, 3) catch return;
                    const rgb_buf = try arena_alloc.alloc(u8, rgb_len);
                    for (0..total_pixels) |p| {
                        const off = p * 4;
                        const c = if (off < decoded_cmyk.len) decoded_cmyk[off] else 0;
                        const m = if (off + 1 < decoded_cmyk.len) decoded_cmyk[off + 1] else 0;
                        const y_col = if (off + 2 < decoded_cmyk.len) decoded_cmyk[off + 2] else 0;
                        const k = if (off + 3 < decoded_cmyk.len) decoded_cmyk[off + 3] else 0;

                        const rgb = geom.cmykBytesToRgb(c, m, y_col, k);
                        rgb_buf[p * 3 + 0] = rgb[0];
                        rgb_buf[p * 3 + 1] = rgb[1];
                        rgb_buf[p * 3 + 2] = rgb[2];
                    }
                    final_data = rgb_buf;
                    final_comps = 3;
                },
                .separation => |sep| {
                    const decoded_tints = try self.applyDecodeArray(stm.dict, unpacked_samples, total_pixels, 1);
                    var lut: [256][3]u8 = undefined;
                    var fn_cache: FnStreamCache = .{};
                    defer fn_cache.deinit(self.allocator);
                    for (0..256) |ti| {
                        const tint_f = @as(f64, @floatFromInt(ti)) / 255.0;
                        const col = try self.evaluateSeparationColor(sep, tint_f, &fn_cache);
                        lut[ti] = .{ col.r, col.g, col.b };
                    }
                    const rgb_len = std.math.mul(usize, total_pixels, 3) catch return;
                    const rgb_buf = try arena_alloc.alloc(u8, rgb_len);
                    for (0..total_pixels) |p| {
                        const t_byte = if (p < decoded_tints.len) decoded_tints[p] else 0;
                        const rgb = lut[t_byte];
                        rgb_buf[p * 3 + 0] = rgb[0];
                        rgb_buf[p * 3 + 1] = rgb[1];
                        rgb_buf[p * 3 + 2] = rgb[2];
                    }
                    final_data = rgb_buf;
                    final_comps = 3;
                },
                .indexed => |idx_info| {
                    const rgb_len = std.math.mul(usize, total_pixels, 3) catch return;
                    const rgb_buf = try arena_alloc.alloc(u8, rgb_len);
                    const pal = idx_info.palette;
                    const b_comps = idx_info.base_comps;
                    const hival = idx_info.hival;

                    // Precompute 256-entry RGB palette LUT (evaluates Separation tintTransform once per entry)
                    var pal_rgb: [256][3]u8 = [_][3]u8{.{ 0, 0, 0 }} ** 256;
                    var fn_cache: FnStreamCache = .{};
                    defer fn_cache.deinit(self.allocator);
                    for (0..@min(hival + 1, 256)) |pi| {
                        if (idx_info.base_sep) |sep| {
                            if (pi < pal.len) {
                                const tint_f = @as(f64, @floatFromInt(pal[pi])) / 255.0;
                                const col = try self.evaluateSeparationColor(sep, tint_f, &fn_cache);
                                pal_rgb[pi] = .{ col.r, col.g, col.b };
                            }
                        } else {
                            const pal_off = pi * b_comps;
                            if (b_comps == 3 and pal_off + 3 <= pal.len) {
                                pal_rgb[pi] = .{ pal[pal_off], pal[pal_off + 1], pal[pal_off + 2] };
                            } else if (b_comps == 4 and pal_off + 4 <= pal.len) {
                                pal_rgb[pi] = geom.cmykBytesToRgb(pal[pal_off], pal[pal_off + 1], pal[pal_off + 2], pal[pal_off + 3]);
                            } else if (b_comps == 1 and pal_off < pal.len) {
                                const gv = pal[pal_off];
                                pal_rgb[pi] = .{ gv, gv, gv };
                            }
                        }
                    }

                    // ISO 32000-1 Table 90: /Decode [Dmin Dmax] on Indexed maps raw [0, 2^bpc - 1] -> [Dmin, Dmax]
                    var has_decode = false;
                    var d0: f64 = 0.0;
                    var d1: f64 = @floatFromInt((@as(u32, 1) << @intCast(@min(eff_bpc, 16))) - 1);
                    if ((try self.resolveArrayEntry(stm.dict, "Decode")) orelse (try self.resolveArrayEntry(stm.dict, "D"))) |d_arr| {
                        if (d_arr.len >= 2) {
                            const lo = d_arr[0].asReal() orelse d0;
                            const hi = d_arr[1].asReal() orelse d1;
                            if (std.math.isFinite(lo) and std.math.isFinite(hi)) {
                                d0 = lo;
                                d1 = hi;
                                has_decode = true;
                            }
                        }
                    }

                    if (eff_bpc == 16) {
                        for (0..total_pixels) |p| {
                            const raw16: u16 = if (p * 2 + 1 < src_samples.len)
                                (@as(u16, src_samples[p * 2]) << 8) | src_samples[p * 2 + 1]
                            else
                                0;
                            const idx_clamped: usize = if (has_decode) blk: {
                                const mapped = d0 + (@as(f64, @floatFromInt(raw16)) / 65535.0) * (d1 - d0);
                                break :blk safeFloatToIndex(mapped, hival);
                            } else @min(@as(usize, raw16), hival);
                            const rgb = pal_rgb[idx_clamped];
                            rgb_buf[p * 3 + 0] = rgb[0];
                            rgb_buf[p * 3 + 1] = rgb[1];
                            rgb_buf[p * 3 + 2] = rgb[2];
                        }
                    } else {
                        var sample_to_idx: [256]u8 = undefined;
                        const max_raw_f: f64 = @floatFromInt((@as(u32, 1) << @intCast(@min(eff_bpc, 8))) - 1);
                        const jpx_sub8_max_f: ?f64 = if (decoded.jpx_bpc) |jb|
                            (if (jb >= 1 and jb < 8) @as(f64, @floatFromInt((@as(u32, 1) << @intCast(jb)) - 1)) else null)
                        else
                            null;
                        for (0..256) |sv| {
                            const idx_val: usize = if (has_decode) blk: {
                                const mapped = d0 + (@as(f64, @floatFromInt(sv)) / max_raw_f) * (d1 - d0);
                                break :blk safeFloatToIndex(mapped, hival);
                            } else if (jpx_sub8_max_f) |jmax| blk: {
                                // Invert jpx.decode's 0..(2^bpc-1) -> 0..255 scaling to recover exact palette index
                                const unscaled: usize = @intFromFloat(@round(@as(f64, @floatFromInt(sv)) * jmax / 255.0));
                                break :blk @min(unscaled, hival);
                            } else @min(sv, hival);
                            sample_to_idx[sv] = @intCast(idx_val);
                        }
                        for (0..total_pixels) |p| {
                            const raw_idx = if (p < unpacked_samples.len) unpacked_samples[p] else 0;
                            const rgb = pal_rgb[sample_to_idx[raw_idx]];
                            rgb_buf[p * 3 + 0] = rgb[0];
                            rgb_buf[p * 3 + 1] = rgb[1];
                            rgb_buf[p * 3 + 2] = rgb[2];
                        }
                    }
                    final_data = rgb_buf;
                    final_comps = 3;
                },
            }
        }

        // 3. Extract Soft Mask (/SMask) or Mask (/Mask), falling back to JP2 embedded alpha if present
        var alpha_data: ?[]const u8 = embedded_alpha;
        var alpha_w: u32 = if (embedded_alpha != null) w else 0;
        var alpha_h: u32 = if (embedded_alpha != null) h else 0;

        if (stm.dict.get("SMask")) |smask_obj| {
            if (try self.resolveObjectSoft(smask_obj)) |sm_obj| {
                if (sm_obj == .stream) {
                    const sm_stm = sm_obj.stream;
                    const sm_raw_w = (try self.resolveIntEntry(sm_stm.dict, "Width")) orelse ((try self.resolveIntEntry(sm_stm.dict, "W")) orelse 0);
                    const sm_raw_h = (try self.resolveIntEntry(sm_stm.dict, "Height")) orelse ((try self.resolveIntEntry(sm_stm.dict, "H")) orelse 0);
                    var sm_w = std.math.cast(u32, @max(0, sm_raw_w)) orelse 0;
                    var sm_h = std.math.cast(u32, @max(0, sm_raw_h)) orelse 0;
                    const sm_bpc_raw = (try self.resolveIntEntry(sm_stm.dict, "BitsPerComponent")) orelse ((try self.resolveIntEntry(sm_stm.dict, "BPC")) orelse 8);
                    const sm_bpc = std.math.cast(u32, sm_bpc_raw) orelse 0;
                    const sm_decoded: ?parser.DecodedStream = self.doc.decompressImageStreamAlloc(sm_stm, arena_alloc) catch |err| switch (err) {
                        error.OutOfMemory, error.CircularReference => return err,
                        else => null,
                    };
                    if (sm_decoded) |smd_info| {
                        if (smd_info.image_width) |sw| {
                            if (smd_info.image_height) |sh| {
                                sm_w = sw;
                                sm_h = sh;
                            }
                        } else if (jpx.parseJpxHeader(sm_stm.data)) |jhdr| {
                            if (sm_w <= 1 or sm_h <= 1) {
                                sm_w = jhdr.width;
                                sm_h = jhdr.height;
                            }
                        }
                        const sm_eff_bpc: u32 = if (smd_info.image_channels != null) 8 else sm_bpc;
                        if (sm_w > 0 and sm_h > 0 and sm_w <= std.math.maxInt(i32) and sm_h <= std.math.maxInt(i32) and
                            (smd_info.image_channels == null or smd_info.image_channels.? == 1) and
                            (sm_eff_bpc == 1 or sm_eff_bpc == 2 or sm_eff_bpc == 4 or sm_eff_bpc == 8 or sm_eff_bpc == 16))
                        {
                            const expected_alpha_len = std.math.mul(usize, @as(usize, sm_w), @as(usize, sm_h)) catch 0;
                            if (expected_alpha_len > 0) {
                                const unpacked_sm = try unpackImageSamples(arena_alloc, smd_info.data, sm_w, sm_h, 1, sm_eff_bpc, false);
                                if (unpacked_sm) |va_raw| {
                                    if (va_raw.len >= expected_alpha_len) {
                                        const va = va_raw[0..expected_alpha_len];
                                        // General /Decode [d0 d1] support (handles [0 1], [1 0], and arbitrary ranges)
                                        alpha_data = try self.applyDecodeArray(sm_stm.dict, va, expected_alpha_len, 1);
                                        alpha_w = sm_w;
                                        alpha_h = sm_h;
                                    }
                                }
                            }
                        }
                    }
                }
            }
        } else if (stm.dict.get("Mask")) |mask_obj| {
            if (try self.resolveObjectSoft(mask_obj)) |m_obj| {
                if (m_obj == .stream) {
                    // Explicit stencil mask per ISO 32000-1 §8.9.6.3
                    const m_stm = m_obj.stream;
                    const m_w = std.math.cast(u32, @max(0, (try self.resolveIntEntry(m_stm.dict, "Width")) orelse ((try self.resolveIntEntry(m_stm.dict, "W")) orelse 0))) orelse 0;
                    const m_h = std.math.cast(u32, @max(0, (try self.resolveIntEntry(m_stm.dict, "Height")) orelse ((try self.resolveIntEntry(m_stm.dict, "H")) orelse 0))) orelse 0;
                    if (m_w > 0 and m_h > 0 and m_w <= std.math.maxInt(i32) and m_h <= std.math.maxInt(i32)) {
                        const m_decomp: ?[]const u8 = self.doc.decompressStreamAlloc(m_stm, arena_alloc) catch |err| switch (err) {
                            error.OutOfMemory, error.CircularReference => return err,
                            else => null,
                        };
                        if (m_decomp) |md| {
                            const m_invert = try self.hasInvertedDecode(m_stm.dict);
                            if (try unpackStencilMaskAlpha(arena_alloc, md, m_w, m_h, m_invert)) |abuf| {
                                alpha_data = abuf;
                                alpha_w = m_w;
                                alpha_h = m_h;
                            }
                        }
                    }
                }
            }
        }

        try self.emitImageCommand(final_data, w, h, final_comps, alpha_data, alpha_w, alpha_h);
    }

    fn emitImageCommand(
        self: *Interpreter,
        data: []const u8,
        w: u32,
        h: u32,
        comps: u8,
        alpha_data: ?[]const u8,
        alpha_w: u32,
        alpha_h: u32,
    ) !void {
        const img_to_pdf = Matrix.init(1.0, 0.0, 0.0, -1.0, 0.0, 1.0);
        const img_to_dev = img_to_pdf.multiply(self.state.ctm);

        const inv = img_to_dev.invert() orelse return;

        var bbox = BoundingBox{};
        bbox.includePoint(img_to_dev.transformPoint(Point.init(0, 0)));
        bbox.includePoint(img_to_dev.transformPoint(Point.init(1, 0)));
        bbox.includePoint(img_to_dev.transformPoint(Point.init(1, 1)));
        bbox.includePoint(img_to_dev.transformPoint(Point.init(0, 1)));

        var final_bbox = bbox;
        if (self.state.clip_box) |cb| {
            final_bbox = final_bbox.intersect(cb);
        }
        if (final_bbox.isEmpty()) {
            return;
        }

        try self.commands.append(self.allocator, .{
            .image = .{
                .data = data,
                .width = w,
                .height = h,
                .components = comps,
                .alpha_data = alpha_data,
                .alpha_width = alpha_w,
                .alpha_height = alpha_h,
                .opacity = geom.mulAlpha255(self.state.ca, self.state.group_alpha),
                .inv_matrix = inv,
                .bbox = final_bbox,
                .clips = self.state.clips,
                .smask = self.state.effectiveSoftMask(),
            },
        });
    }

    fn renderXObject(self: *Interpreter, name: []const u8) anyerror!void {
        const obj = (try self.lookupResource("XObject", name)) orelse return;
        if (obj != .stream) return;
        const stm = obj.stream;
        const subtype = stm.dict.getName("Subtype") orelse "";
        if (std.mem.eql(u8, subtype, "Image")) {
            try self.renderImageStream(stm);
        } else if (std.mem.eql(u8, subtype, "Form")) {
            try self.renderFormXObject(stm);
        }
    }

    fn renderFormXObject(self: *Interpreter, stm: types.Stream) anyerror!void {
        const MAX_FORM_INVOCATIONS: usize = 4096;
        if (self.form_depth >= 16 or self.form_invocations >= MAX_FORM_INVOCATIONS) return;
        self.form_invocations += 1;
        self.form_depth += 1;
        defer self.form_depth -= 1;

        // 1. Save graphics state with unbalanced q/Q isolation
        const saved_stack_len = self.state_stack.items.len;
        const saved_state = self.state;
        defer {
            self.state_stack.shrinkRetainingCapacity(saved_stack_len);
            self.state = saved_state;
        }

        // If this Form is a Transparency Group XObject, initialize group opacity & soft mask
        if (stm.dict.get("Group") != null) {
            self.state.group_alpha = geom.mulAlpha255(self.state.group_alpha, self.state.ca);
            if (self.state.smask != null) {
                self.state.group_smask = self.state.smask;
            }
            self.state.ca = 255;
            self.state.CA = 255;
            self.state.fill_color.a = 255;
            self.state.stroke_color.a = 255;
            self.state.smask = null;
        }

        const prev_path = self.current_path;
        const prev_subpaths = self.subpaths;
        const prev_pending_clip = self.pending_clip;
        const prev_cur_pt = self.current_point;
        const prev_sp_start = self.subpath_start;
        const prev_has_pt = self.has_current_point;
        self.current_path = .empty;
        self.subpaths = .empty;
        self.pending_clip = null;
        self.has_current_point = false;
        defer {
            self.current_path.deinit(self.allocator);
            self.subpaths.deinit(self.allocator);
            self.current_path = prev_path;
            self.subpaths = prev_subpaths;
            self.pending_clip = prev_pending_clip;
            self.current_point = prev_cur_pt;
            self.subpath_start = prev_sp_start;
            self.has_current_point = prev_has_pt;
        }

        // 2. Concatenate Matrix if present
        if (try self.resolveArrayEntry(stm.dict, "Matrix")) |m_arr| {
            if (m_arr.len >= 6) {
                const a = m_arr[0].asReal() orelse 1.0;
                const b = m_arr[1].asReal() orelse 0.0;
                const c = m_arr[2].asReal() orelse 0.0;
                const d = m_arr[3].asReal() orelse 1.0;
                const e = m_arr[4].asReal() orelse 0.0;
                const f = m_arr[5].asReal() orelse 0.0;
                const form_matrix = Matrix.init(a, b, c, d, e, f);
                self.state.ctm = form_matrix.multiply(self.state.ctm);
            }
        }

        // Implicit clip to Form BBox per PDF 1.7 §8.10.1 (pushed as full ClipPath so fills cannot leak horizontally)
        if (try self.resolveArrayEntry(stm.dict, "BBox")) |bbox_arr| {
            if (bbox_arr.len >= 4) {
                const bx0 = bbox_arr[0].asReal() orelse 0.0;
                const by0 = bbox_arr[1].asReal() orelse 0.0;
                const bx1 = bbox_arr[2].asReal() orelse 0.0;
                const by1 = bbox_arr[3].asReal() orelse 0.0;
                const f_bbox = try self.buildTransformedRectEdges(bx0, by0, bx1, by1);

                if (self.scratch_edges.items.len > 0) {
                    try self.pushClipFromScratchEdges(.non_zero, f_bbox);
                } else if (self.state.clip_box) |cb| {
                    self.state.clip_box = cb.intersect(f_bbox);
                } else {
                    self.state.clip_box = f_bbox;
                }
            }
        }

        // 3. Switch active resources (preserving full ancestor stack for arbitrarily nested Forms)
        const prev_res = self.active_resources;
        const prev_res_depth = self.resource_depth;
        defer {
            self.active_resources = prev_res;
            self.resource_depth = prev_res_depth;
        }
        if (stm.dict.get("Resources")) |res_obj| {
            if (try self.resolveObjectSoft(res_obj)) |resolved_res| {
                if (resolved_res == .dict) {
                    if (prev_res) |pr| {
                        if (self.resource_depth < self.resource_stack.len) {
                            self.resource_stack[self.resource_depth] = pr;
                            self.resource_depth += 1;
                        }
                    }
                    self.active_resources = resolved_res.dict;
                }
            }
        }

        // 4. Decompress into per-page arena and interpret form stream (bounded so unbalanced Q cannot escape Form)
        const form_data = self.doc.decompressStreamAlloc(stm, self.arena.allocator()) catch |err| switch (err) {
            error.OutOfMemory, error.CircularReference => return err,
            else => return,
        };
        try self.interpretContentStreamBounded(form_data, saved_stack_len);
    }

    fn applyExtGState(self: *Interpreter, name: []const u8) anyerror!void {
        const gs_obj = (try self.lookupResource("ExtGState", name)) orelse return;
        if (gs_obj != .dict) return;
        const gs_dict = gs_obj.dict;
        if (try self.resolveRealEntry(gs_dict, "ca")) |ca| {
            if (std.math.isFinite(ca)) {
                self.state.ca = @intFromFloat(geom.safeClamp01(ca) * 255.0 + 0.5);
                self.state.fill_color.a = self.state.ca;
            }
        }
        if (try self.resolveRealEntry(gs_dict, "CA")) |ca| {
            if (std.math.isFinite(ca)) {
                self.state.CA = @intFromFloat(geom.safeClamp01(ca) * 255.0 + 0.5);
                self.state.stroke_color.a = self.state.CA;
            }
        }
        if (try self.resolveRealEntry(gs_dict, "LW")) |lw| {
            if (std.math.isFinite(lw) and lw >= 0.0) {
                self.state.line_width = lw;
            }
        }
        if (try self.resolveIntEntry(gs_dict, "LC")) |lc| {
            if (lc >= 0 and lc <= 2) {
                self.state.line_cap = @enumFromInt(@as(u8, @intCast(lc)));
            }
        }
        if (try self.resolveIntEntry(gs_dict, "LJ")) |lj| {
            if (lj >= 0 and lj <= 2) {
                self.state.line_join = @enumFromInt(@as(u8, @intCast(lj)));
            }
        }
        if (try self.resolveRealEntry(gs_dict, "ML")) |ml| {
            if (std.math.isFinite(ml) and ml >= 1.0) {
                self.state.miter_limit = ml;
            }
        }
        if (try self.resolveArrayEntry(gs_dict, "D")) |d_arr| {
            // /D [dashArray dashPhase]
            if (d_arr.len >= 2) {
                const dash_obj = (try self.resolveObjectSoft(d_arr[0])) orelse d_arr[0];
                if (dash_obj == .array) {
                    const arena_alloc = self.arena.allocator();
                    var dashes: std.ArrayListUnmanaged(f64) = .{};
                    for (dash_obj.array) |item| {
                        if (item.asReal()) |v| {
                            if (std.math.isFinite(v) and v >= 0.0) {
                                try dashes.append(arena_alloc, v);
                            }
                        }
                    }
                    self.state.dash_array = try dashes.toOwnedSlice(arena_alloc);
                    const phase = d_arr[1].asReal() orelse 0.0;
                    self.state.dash_phase = if (std.math.isFinite(phase)) phase else 0.0;
                }
            }
        }
        if (gs_dict.get("SMask")) |sm_entry| {
            if (try self.resolveObjectSoft(sm_entry)) |sm_obj| {
                switch (sm_obj) {
                    .name => |n| {
                        if (std.mem.eql(u8, n, "None")) {
                            self.state.smask = null;
                        }
                    },
                    .dict => |smd| {
                        const new_sm: ?SoftMask = self.resolveSoftMask(smd) catch |err| switch (err) {
                            error.OutOfMemory, error.CircularReference => return err,
                            else => null,
                        };
                        self.state.smask = new_sm;
                    },
                    else => {},
                }
            }
        }
    }

    const FnStreamCache = std.AutoHashMapUnmanaged(usize, []const u8);

    fn readSampleBits(data: []const u8, bit_start: usize, bps: u32) u32 {
        var val: u32 = 0;
        var remaining: u32 = bps;
        var bit_pos: usize = bit_start;
        while (remaining > 0) {
            const byte_idx = bit_pos >> 3;
            if (byte_idx >= data.len) break;
            const bit_in_byte: u3 = @truncate(bit_pos & 7);
            const avail: u32 = 8 - @as(u32, bit_in_byte);
            const take: u32 = @min(remaining, avail);
            const shift: u3 = @intCast(avail - take);
            const mask: u8 = if (take == 8) 0xFF else (@as(u8, 1) << @intCast(take)) - 1;
            const bits: u32 = (data[byte_idx] >> shift) & mask;
            val = (val << @intCast(take)) | bits;
            bit_pos += take;
            remaining -= take;
        }
        return val;
    }

    fn evaluateFunction(
        doc: *PdfDocument,
        fn_obj: Object,
        t: f64,
        out: []f64,
        cache: ?*FnStreamCache,
        cache_alloc: std.mem.Allocator,
        stream_alloc: std.mem.Allocator,
    ) anyerror!void {
        return evaluateFunctionDepth(doc, fn_obj, t, out, cache, cache_alloc, stream_alloc, 0);
    }

    fn evaluateFunctionDepth(
        doc: *PdfDocument,
        fn_obj: Object,
        t: f64,
        out: []f64,
        cache: ?*FnStreamCache,
        cache_alloc: std.mem.Allocator,
        stream_alloc: std.mem.Allocator,
        depth: u32,
    ) anyerror!void {
        if (depth >= 16) return;
        const rfn = try doc.resolveObject(fn_obj);
        if (rfn != .dict and rfn != .stream) return;
        const dict = if (rfn == .dict) rfn.dict else rfn.stream.dict;
        const ftype = dict.getInt("FunctionType") orelse 2;

        var d0: f64 = 0.0;
        var d1: f64 = 1.0;
        if (dict.get("Domain")) |d_obj| {
            const rd = try doc.resolveObject(d_obj);
            if (rd == .array and rd.array.len >= 2) {
                d0 = rd.array[0].asReal() orelse 0.0;
                d1 = rd.array[1].asReal() orelse 1.0;
            }
        }
        const d_lo = @min(d0, d1);
        const d_hi = @max(d0, d1);
        const t_clamped = std.math.clamp(if (std.math.isFinite(t)) t else d_lo, d_lo, d_hi);

        var range_arr: ?[]Object = null;
        if (dict.get("Range")) |r_obj| {
            const rr = try doc.resolveObject(r_obj);
            if (rr == .array) range_arr = rr.array;
        }

        if (ftype == 0) {
            // ISO 32000-1 §7.10.2: 1D Sampled function
            if (rfn != .stream) return;
            const size_obj = dict.get("Size") orelse return;
            const r_size = try doc.resolveObject(size_obj);
            if (r_size != .array or r_size.array.len < 1) return;
            const size0_i = r_size.array[0].asInt() orelse return;
            if (size0_i < 1 or size0_i > 1_048_576) return;
            const size0: usize = @intCast(size0_i);

            const bps_i = dict.getInt("BitsPerSample") orelse 8;
            const bps: u32 = switch (bps_i) {
                1, 2, 4, 8, 12, 16, 24, 32 => @intCast(bps_i),
                else => return,
            };

            const n_out: usize = if (range_arr) |ra| @max(@as(usize, 1), ra.len / 2) else out.len;
            if (n_out == 0 or n_out > 32) return;

            const key = @intFromPtr(rfn.stream.data.ptr);
            const sample_bytes = blk: {
                if (cache) |c| {
                    if (c.get(key)) |cached| break :blk cached;
                }
                const dec = try doc.decompressStreamAlloc(rfn.stream, stream_alloc);
                if (cache) |c| {
                    try c.put(cache_alloc, key, dec);
                }
                break :blk dec;
            };

            var enc0: f64 = 0.0;
            var enc1: f64 = @floatFromInt(size0 - 1);
            if (dict.get("Encode")) |e_obj| {
                const re = try doc.resolveObject(e_obj);
                if (re == .array and re.array.len >= 2) {
                    enc0 = re.array[0].asReal() orelse enc0;
                    enc1 = re.array[1].asReal() orelse enc1;
                }
            }

            var decode_arr: ?[]Object = range_arr;
            if (dict.get("Decode")) |dec_obj| {
                const rdec = try doc.resolveObject(dec_obj);
                if (rdec == .array) decode_arr = rdec.array;
            }

            const denom = d1 - d0;
            const e_raw = if (@abs(denom) > 1e-12) enc0 + ((t_clamped - d0) / denom) * (enc1 - enc0) else enc0;
            const max_idx_f: f64 = @floatFromInt(size0 - 1);
            const e = std.math.clamp(if (std.math.isFinite(e_raw)) e_raw else 0.0, 0.0, max_idx_f);

            const idx0: usize = @intFromFloat(@floor(e));
            const idx1: usize = @min(idx0 + 1, size0 - 1);
            const frac = e - @as(f64, @floatFromInt(idx0));
            const max_sample: f64 = if (bps == 32) 4294967295.0 else @floatFromInt((@as(u64, 1) << @intCast(bps)) - 1);

            const comps_to_write = @min(out.len, n_out);
            for (0..comps_to_write) |j| {
                const bit0 = std.math.mul(usize, idx0 * n_out + j, bps) catch break;
                const bit1 = std.math.mul(usize, idx1 * n_out + j, bps) catch break;
                const s0: f64 = @floatFromInt(readSampleBits(sample_bytes, bit0, bps));
                const s1: f64 = @floatFromInt(readSampleBits(sample_bytes, bit1, bps));
                const s = s0 + frac * (s1 - s0);

                var dec_lo: f64 = 0.0;
                var dec_hi: f64 = 1.0;
                if (decode_arr) |da| {
                    if (j * 2 + 1 < da.len) {
                        dec_lo = da[j * 2].asReal() orelse 0.0;
                        dec_hi = da[j * 2 + 1].asReal() orelse 1.0;
                    }
                }
                var val = dec_lo + (s / max_sample) * (dec_hi - dec_lo);
                if (range_arr) |ra| {
                    if (j * 2 + 1 < ra.len) {
                        const r0 = ra[j * 2].asReal() orelse 0.0;
                        const r1 = ra[j * 2 + 1].asReal() orelse 1.0;
                        val = std.math.clamp(val, @min(r0, r1), @max(r0, r1));
                    }
                }
                out[j] = val;
            }
        } else if (ftype == 2) {
            // ISO 32000-1 §7.10.3: y_j = C0_j + x^N * (C1_j - C0_j)
            const n = dict.getReal("N") orelse 1.0;
            const xn: f64 = blk: {
                if (n == 1.0) break :blk t_clamped;
                if (n == 0.0) break :blk 1.0;
                if (t_clamped == 0.0) break :blk if (n > 0.0) 0.0 else 1.0;
                if (t_clamped < 0.0 and n != @trunc(n)) break :blk 0.0;
                const p = std.math.pow(f64, t_clamped, n);
                break :blk if (std.math.isFinite(p)) p else 0.0;
            };

            var c0_arr: ?[]Object = null;
            if (dict.get("C0")) |c0_obj| {
                const rc0 = try doc.resolveObject(c0_obj);
                if (rc0 == .array) c0_arr = rc0.array;
            }
            var c1_arr: ?[]Object = null;
            if (dict.get("C1")) |c1_obj| {
                const rc1 = try doc.resolveObject(c1_obj);
                if (rc1 == .array) c1_arr = rc1.array;
            }

            for (out, 0..) |*dest, j| {
                const c0 = if (c0_arr) |arr| (if (j < arr.len) arr[j].asReal() orelse 0.0 else 0.0) else 0.0;
                const c1 = if (c1_arr) |arr| (if (j < arr.len) arr[j].asReal() orelse 1.0 else 1.0) else 1.0;
                var val = c0 + xn * (c1 - c0);
                if (range_arr) |ra| {
                    if (j * 2 + 1 < ra.len) {
                        const r0 = ra[j * 2].asReal() orelse 0.0;
                        const r1 = ra[j * 2 + 1].asReal() orelse 1.0;
                        val = std.math.clamp(val, @min(r0, r1), @max(r0, r1));
                    }
                }
                dest.* = val;
            }
        } else if (ftype == 3) {
            const fns_obj = dict.get("Functions") orelse return;
            const rfns = try doc.resolveObject(fns_obj);
            if (rfns != .array or rfns.array.len == 0) return;
            const k = rfns.array.len;

            var bounds_slice: []Object = &.{};
            if (dict.get("Bounds")) |b_obj| {
                const rb = try doc.resolveObject(b_obj);
                if (rb == .array) bounds_slice = rb.array;
            }

            var encode_slice: []Object = &.{};
            if (dict.get("Encode")) |e_obj| {
                const re = try doc.resolveObject(e_obj);
                if (re == .array) encode_slice = re.array;
            }

            var sub_idx: usize = 0;
            var b_start = d_lo;
            var b_end = d_hi;

            if (k == 1) {
                sub_idx = 0;
                b_start = d_lo;
                b_end = d_hi;
            } else {
                if (bounds_slice.len > 0 and t_clamped < (bounds_slice[0].asReal() orelse d_hi)) {
                    sub_idx = 0;
                    b_start = d_lo;
                    b_end = bounds_slice[0].asReal() orelse d_hi;
                } else if (bounds_slice.len >= k - 1 and t_clamped >= (bounds_slice[k - 2].asReal() orelse d_lo)) {
                    sub_idx = k - 1;
                    b_start = bounds_slice[k - 2].asReal() orelse d_lo;
                    b_end = d_hi;
                } else {
                    var found = false;
                    if (bounds_slice.len >= k - 1) {
                        for (1..k - 1) |j| {
                            const bj = bounds_slice[j].asReal() orelse d_hi;
                            if (t_clamped < bj) {
                                sub_idx = j;
                                b_start = bounds_slice[j - 1].asReal() orelse d_lo;
                                b_end = bj;
                                found = true;
                                break;
                            }
                        }
                    }
                    if (!found) {
                        sub_idx = k - 1;
                        if (bounds_slice.len > 0) {
                            b_start = bounds_slice[bounds_slice.len - 1].asReal() orelse d_lo;
                        }
                        b_end = d_hi;
                    }
                }
            }

            var enc0: f64 = 0.0;
            var enc1: f64 = 1.0;
            if (encode_slice.len >= (sub_idx + 1) * 2) {
                enc0 = encode_slice[sub_idx * 2].asReal() orelse 0.0;
                enc1 = encode_slice[sub_idx * 2 + 1].asReal() orelse 1.0;
            }

            const frac = if (b_end > b_start) (t_clamped - b_start) / (b_end - b_start) else 0.0;
            const sub_t = enc0 + frac * (enc1 - enc0);

            try evaluateFunctionDepth(doc, rfns.array[sub_idx], sub_t, out, cache, cache_alloc, stream_alloc, depth + 1);
        }
    }

    const ShadingColorSpaceInfo = struct {
        num_comps: usize = 3,
        is_cmy: bool = false,
        is_cmyk: bool = false,
        sep: ?SeparationInfo = null,
    };

    fn parseShadingColorSpace(self: *Interpreter, sh_dict: Dict) anyerror!ShadingColorSpaceInfo {
        const cs_obj = sh_dict.get("ColorSpace") orelse return ShadingColorSpaceInfo{};
        return self.parseShadingColorSpaceObj(cs_obj, 0);
    }

    fn parseShadingColorSpaceObj(self: *Interpreter, cs_obj: Object, depth: u32) anyerror!ShadingColorSpaceInfo {
        var info = ShadingColorSpaceInfo{};
        if (depth >= 16) return info;

        const r_cs = try self.doc.resolveObject(cs_obj);
        switch (r_cs) {
            .name => |cs_name| {
                if (std.mem.eql(u8, cs_name, "DeviceCMYK")) {
                    info.num_comps = 4;
                    info.is_cmyk = true;
                } else if (std.mem.eql(u8, cs_name, "DeviceGray")) {
                    info.num_comps = 1;
                } else if (std.mem.eql(u8, cs_name, "DeviceRGB")) {
                    info.num_comps = 3;
                } else if (try self.lookupResource("ColorSpace", cs_name)) |named_cs| {
                    return self.parseShadingColorSpaceObj(named_cs, depth + 1);
                } else {
                    info.num_comps = 3;
                }
            },
            .array => |cs_arr| {
                if (cs_arr.len >= 2) {
                    const first = try self.doc.resolveObject(cs_arr[0]);
                    if (first == .name) {
                        if (std.mem.eql(u8, first.name, "Separation")) {
                            const rcs = try self.resolveColorSpaceDepth(r_cs, depth);
                            if (rcs == .separation) {
                                info.num_comps = 1;
                                info.sep = rcs.separation;
                            }
                        } else if (std.mem.eql(u8, first.name, "DeviceN")) {
                            const second = try self.doc.resolveObject(cs_arr[1]);
                            if (second == .array and second.array.len == 1) {
                                const rcs = try self.resolveColorSpaceDepth(r_cs, depth);
                                if (rcs == .separation) {
                                    info.num_comps = 1;
                                    info.sep = rcs.separation;
                                }
                            } else if (second == .array and second.array.len > 0) {
                                info.num_comps = second.array.len;
                                if (info.num_comps == 3) info.is_cmy = true;
                                if (info.num_comps == 4) info.is_cmyk = true;
                            }
                        } else if (std.mem.eql(u8, first.name, "ICCBased")) {
                            const icc = try self.doc.resolveObject(cs_arr[1]);
                            if (icc == .stream) {
                                const n = icc.stream.dict.getInt("N") orelse 3;
                                if (n == 1) {
                                    info.num_comps = 1;
                                } else if (n == 4) {
                                    info.num_comps = 4;
                                    info.is_cmyk = true;
                                } else {
                                    info.num_comps = 3;
                                }
                            }
                        } else if (std.mem.eql(u8, first.name, "CalGray")) {
                            info.num_comps = 1;
                        }
                    }
                }
            },
            else => {},
        }
        return info;
    }

    fn parseShadingDomain(doc: *PdfDocument, sh_dict: Dict) ![2]f64 {
        var dom0: f64 = 0.0;
        var dom1: f64 = 1.0;
        if (sh_dict.get("Domain")) |dom_obj| {
            const rd = try doc.resolveObject(dom_obj);
            if (rd == .array and rd.array.len >= 2) {
                dom0 = rd.array[0].asReal() orelse 0.0;
                dom1 = rd.array[1].asReal() orelse 1.0;
            }
        }
        return .{ dom0, dom1 };
    }

    fn evaluateShadingSample(
        self: *Interpreter,
        fn_obj: ?Object,
        dom: [2]f64,
        i: usize,
        eval_comps: usize,
        comp_buf: *[16]f64,
        fn_cache: *FnStreamCache,
    ) !void {
        const u = @as(f64, @floatFromInt(i)) / 255.0;
        const t = dom[0] + u * (dom[1] - dom[0]);
        comp_buf.* = .{0.0} ** 16;
        if (fn_obj) |fo| {
            try evaluateFunction(self.doc, fo, t, comp_buf[0..eval_comps], fn_cache, self.allocator, self.arena.allocator());
        } else {
            for (0..eval_comps) |cidx| {
                comp_buf[cidx] = u;
            }
        }
    }

    fn computeShadingPalette(self: *Interpreter, sh_dict: Dict) ![256][3]u8 {
        const cs_info = try self.parseShadingColorSpace(sh_dict);
        const dom = try parseShadingDomain(self.doc, sh_dict);

        var palette: [256][3]u8 = undefined;
        const fn_obj = sh_dict.get("Function");
        var fn_cache: FnStreamCache = .{};
        defer fn_cache.deinit(self.allocator);

        const eval_comps = @min(cs_info.num_comps, 16);
        for (0..256) |i| {
            var comp_buf: [16]f64 = undefined;
            try self.evaluateShadingSample(fn_obj, dom, i, eval_comps, &comp_buf, &fn_cache);

            if (cs_info.sep) |sep| {
                const col = try self.evaluateSeparationColor(sep, comp_buf[0], &fn_cache);
                palette[i] = .{ col.r, col.g, col.b };
            } else if (cs_info.is_cmyk or cs_info.num_comps == 4) {
                palette[i] = geom.cmykToRgbFloat(comp_buf[0], comp_buf[1], comp_buf[2], comp_buf[3]);
            } else if (cs_info.is_cmy) {
                palette[i] = geom.cmykToRgbFloat(comp_buf[0], comp_buf[1], comp_buf[2], 0.0);
            } else if (cs_info.num_comps == 1) {
                const iv: u8 = @intFromFloat(geom.safeClamp01(comp_buf[0]) * 255.0 + 0.5);
                palette[i] = .{ iv, iv, iv };
            } else {
                const col = Color.fromRgbFloat(comp_buf[0], comp_buf[1], comp_buf[2]);
                palette[i] = .{ col.r, col.g, col.b };
            }
        }
        return palette;
    }

    inline fn cmykToLuminosity(c_raw: f64, m_raw: f64, y_raw: f64, k_raw: f64) f64 {
        // ISO 32000-1 §11.6.5.3: ink = min(1.0, 0.30*C + 0.59*M + 0.11*Y + K)
        const ink = 0.30 * geom.safeClamp01(c_raw) + 0.59 * geom.safeClamp01(m_raw) + 0.11 * geom.safeClamp01(y_raw) + geom.safeClamp01(k_raw);
        return if (ink >= 1.0) 0.0 else (1.0 - ink);
    }

    fn computeShadingLuminosityPalette(self: *Interpreter, sh_dict: Dict) ![256]u8 {
        const cs_info = try self.parseShadingColorSpace(sh_dict);
        const dom = try parseShadingDomain(self.doc, sh_dict);

        var palette: [256]u8 = undefined;
        const fn_obj = sh_dict.get("Function");
        var fn_cache: FnStreamCache = .{};
        defer fn_cache.deinit(self.allocator);

        const eval_comps = @min(cs_info.num_comps, 16);
        for (0..256) |i| {
            var comp_buf: [16]f64 = undefined;
            try self.evaluateShadingSample(fn_obj, dom, i, eval_comps, &comp_buf, &fn_cache);

            var lum: f64 = 0.0;
            if (cs_info.sep) |sep| {
                var alt_out: [8]f64 = .{0.0} ** 8;
                if (try self.evaluateSeparationAlt(sep, comp_buf[0], &alt_out, &fn_cache)) {
                    const nc: usize = @min(@as(usize, sep.alt_comps), alt_out.len);
                    if (sep.alt_is_cmyk or nc == 4) {
                        lum = cmykToLuminosity(alt_out[0], alt_out[1], alt_out[2], alt_out[3]);
                    } else if (nc == 1) {
                        lum = geom.safeClamp01(alt_out[0]);
                    } else {
                        lum = 0.30 * geom.safeClamp01(alt_out[0]) + 0.59 * geom.safeClamp01(alt_out[1]) + 0.11 * geom.safeClamp01(alt_out[2]);
                    }
                } else {
                    lum = 1.0 - geom.safeClamp01(comp_buf[0]);
                }
            } else if (cs_info.is_cmyk or cs_info.num_comps == 4) {
                lum = cmykToLuminosity(comp_buf[0], comp_buf[1], comp_buf[2], comp_buf[3]);
            } else if (cs_info.is_cmy) {
                lum = cmykToLuminosity(comp_buf[0], comp_buf[1], comp_buf[2], 0.0);
            } else if (cs_info.num_comps == 1) {
                lum = geom.safeClamp01(comp_buf[0]);
            } else {
                lum = 0.30 * geom.safeClamp01(comp_buf[0]) + 0.59 * geom.safeClamp01(comp_buf[1]) + 0.11 * geom.safeClamp01(comp_buf[2]);
            }

            palette[i] = @as(u8, @intFromFloat(geom.safeClamp01(lum) * 255.0 + 0.5));
        }
        return palette;
    }

    fn findShadingInForm(self: *Interpreter, form_stm: types.Stream, parent_ctm: Matrix, bg_lum: u8, depth: u32, visits: *usize) anyerror!?SoftMask {
        if (depth > 8 or visits.* >= 256) return null;
        visits.* += 1;
        const subtype = form_stm.dict.getName("Subtype") orelse "";
        if (!std.mem.eql(u8, subtype, "Form")) return null;
        var form_ctm = parent_ctm;
        if (try self.resolveArrayEntry(form_stm.dict, "Matrix")) |m_arr| {
            if (m_arr.len >= 6) {
                const a = m_arr[0].asReal() orelse 1.0;
                const b = m_arr[1].asReal() orelse 0.0;
                const c = m_arr[2].asReal() orelse 0.0;
                const d = m_arr[3].asReal() orelse 1.0;
                const e = m_arr[4].asReal() orelse 0.0;
                const f = m_arr[5].asReal() orelse 0.0;
                form_ctm = Matrix.init(a, b, c, d, e, f).multiply(form_ctm);
            }
        }

        // Inherit full ancestor/page /Resources if Form omits /Resources or lacks a sub-category
        const prev_res = self.active_resources;
        const prev_res_depth = self.resource_depth;
        defer {
            self.active_resources = prev_res;
            self.resource_depth = prev_res_depth;
        }
        if (form_stm.dict.get("Resources")) |res_obj| {
            if (try self.resolveObjectSoft(res_obj)) |resolved_res| {
                if (resolved_res == .dict) {
                    if (prev_res) |pr| {
                        if (self.resource_depth < self.resource_stack.len) {
                            self.resource_stack[self.resource_depth] = pr;
                            self.resource_depth += 1;
                        }
                    }
                    self.active_resources = resolved_res.dict;
                }
            }
        }

        const stream_data = self.doc.decompressStreamAlloc(form_stm, self.arena.allocator()) catch |err| switch (err) {
            error.OutOfMemory, error.CircularReference => return err,
            else => return null,
        };

        var lexer = Lexer.init(stream_data);
        var arg_stack: std.ArrayList(Token) = .empty;
        defer arg_stack.deinit(self.allocator);
        var ctm_stack: std.ArrayList(Matrix) = .empty;
        defer ctm_stack.deinit(self.allocator);

        var cur_ctm = form_ctm;

        while (true) {
            const tok = try lexer.nextToken(self.arena.allocator());
            if (tok.token_type == .eof) break;

            if (tok.token_type == .keyword) {
                const op = tok.slice;
                if (std.mem.eql(u8, op, "q")) {
                    try ctm_stack.append(self.allocator, cur_ctm);
                } else if (std.mem.eql(u8, op, "Q")) {
                    if (ctm_stack.items.len > 0) {
                        cur_ctm = ctm_stack.pop().?;
                    }
                } else if (std.mem.eql(u8, op, "cm")) {
                    if (arg_stack.items.len >= 6) {
                        const f = arg_stack.pop().?.real_val;
                        const e = arg_stack.pop().?.real_val;
                        const d = arg_stack.pop().?.real_val;
                        const c = arg_stack.pop().?.real_val;
                        const b = arg_stack.pop().?.real_val;
                        const a = arg_stack.pop().?.real_val;
                        const m = Matrix.init(a, b, c, d, e, f);
                        cur_ctm = m.multiply(cur_ctm);
                    }
                } else if (std.mem.eql(u8, op, "sh")) {
                    if (arg_stack.items.len >= 1) {
                        const name_tok = arg_stack.pop().?;
                        const maybe_sh = try self.lookupResource("Shading", name_tok.slice);
                        if (maybe_sh) |sh_obj| {
                            const sh_dict = switch (sh_obj) {
                                .dict => |d| d,
                                .stream => |s| s.dict,
                                else => continue,
                            };
                            // Only Axial shadings (ShadingType 2) map to linear SoftMask gradients
                            const stype = sh_dict.getInt("ShadingType") orelse 0;
                            if (stype != 2) continue;

                            var x0: f64 = 0.0;
                            var y0: f64 = 0.0;
                            var x1: f64 = 1.0;
                            var y1: f64 = 0.0;
                            if (try self.resolveArrayEntry(sh_dict, "Coords")) |rc| {
                                if (rc.len >= 4) {
                                    x0 = rc[0].asReal() orelse 0.0;
                                    y0 = rc[1].asReal() orelse 0.0;
                                    x1 = rc[2].asReal() orelse 1.0;
                                    y1 = rc[3].asReal() orelse 0.0;
                                }
                            }
                            const p0 = cur_ctm.transformPoint(Point.init(x0, y0));
                            const p1 = cur_ctm.transformPoint(Point.init(x1, y1));
                            if (!std.math.isFinite(p0.x) or !std.math.isFinite(p0.y) or
                                !std.math.isFinite(p1.x) or !std.math.isFinite(p1.y))
                            {
                                continue;
                            }

                            // ISO 32000-1 Table 80: Extend defaults to [false false]
                            var ext0 = false;
                            var ext1 = false;
                            if (try self.resolveArrayEntry(sh_dict, "Extend")) |re| {
                                if (re.len >= 2) {
                                    ext0 = if (re[0] == .bool) re[0].bool else false;
                                    ext1 = if (re[1] == .bool) re[1].bool else false;
                                }
                            }

                            const lum_pal = self.computeShadingLuminosityPalette(sh_dict) catch |err| switch (err) {
                                error.OutOfMemory, error.CircularReference => return err,
                                else => continue,
                            };

                            return SoftMask{
                                .p0 = p0,
                                .p1 = p1,
                                .palette = lum_pal,
                                .bg_lum = bg_lum,
                                .ext0 = ext0,
                                .ext1 = ext1,
                            };
                        }
                    }
                } else if (std.mem.eql(u8, op, "Do")) {
                    if (arg_stack.items.len >= 1) {
                        const name_tok = arg_stack.pop().?;
                        const maybe_child = try self.lookupResource("XObject", name_tok.slice);
                        if (maybe_child) |child_obj| {
                            if (child_obj == .stream) {
                                const c_subtype = child_obj.stream.dict.getName("Subtype") orelse "";
                                if (std.mem.eql(u8, c_subtype, "Form")) {
                                    if (try self.findShadingInForm(child_obj.stream, cur_ctm, bg_lum, depth + 1, visits)) |sm| {
                                        return sm;
                                    }
                                }
                            }
                        }
                    }
                }
                arg_stack.clearRetainingCapacity();
            } else {
                try arg_stack.append(self.allocator, tok);
            }
        }
        return null;
    }

    pub fn resolveSoftMask(self: *Interpreter, smd: Dict) !?SoftMask {
        // ISO 32000-1 Table 144: /S must be /Luminosity to derive alpha from shading color luminance;
        // /S /Alpha derives mask values from group shape/opacity, NOT color luminance.
        if (smd.get("S")) |s_entry| {
            const r_s = try self.doc.resolveObject(s_entry);
            if (r_s == .name and !std.mem.eql(u8, r_s.name, "Luminosity")) {
                return null;
            }
        }

        const g_ref = smd.get("G") orelse return null;
        const g_obj = try self.doc.resolveObject(g_ref);
        if (g_obj != .stream) return null;

        var bg_lum: u8 = 0;
        if (try self.resolveArrayEntry(smd, "BC")) |bc_arr| {
            var lum: f64 = 0.0;
            if (bc_arr.len == 1) {
                lum = geom.safeClamp01(bc_arr[0].asReal() orelse 0.0);
            } else if (bc_arr.len == 3) {
                const r = geom.safeClamp01(bc_arr[0].asReal() orelse 0.0);
                const g = geom.safeClamp01(bc_arr[1].asReal() orelse 0.0);
                const b = geom.safeClamp01(bc_arr[2].asReal() orelse 0.0);
                lum = 0.30 * r + 0.59 * g + 0.11 * b;
            } else if (bc_arr.len >= 4) {
                lum = cmykToLuminosity(
                    bc_arr[0].asReal() orelse 0.0,
                    bc_arr[1].asReal() orelse 0.0,
                    bc_arr[2].asReal() orelse 0.0,
                    bc_arr[3].asReal() orelse 0.0,
                );
            }
            bg_lum = @intFromFloat(geom.safeClamp01(lum) * 255.0 + 0.5);
        }

        var visits: usize = 0;
        return try self.findShadingInForm(g_obj.stream, self.state.ctm, bg_lum, 0, &visits);
    }

    fn renderShading(self: *Interpreter, name: []const u8) anyerror!void {
        const sh_obj = (try self.lookupResource("Shading", name)) orelse return;
        const sh_dict = switch (sh_obj) {
            .dict => |d| d,
            .stream => |s| s.dict,
            else => return,
        };

        const stype = sh_dict.getInt("ShadingType") orelse 2;
        if (stype != 2) return;

        // 1. Coords [x0 y0 x1 y1]
        var x0: f64 = 0.0;
        var y0: f64 = 0.0;
        var x1: f64 = 1.0;
        var y1: f64 = 0.0;
        if (try self.resolveArrayEntry(sh_dict, "Coords")) |rc| {
            if (rc.len >= 4) {
                x0 = rc[0].asReal() orelse 0.0;
                y0 = rc[1].asReal() orelse 0.0;
                x1 = rc[2].asReal() orelse 1.0;
                y1 = rc[3].asReal() orelse 0.0;
            }
        }
        const p0_dev = self.state.ctm.transformPoint(Point.init(x0, y0));
        const p1_dev = self.state.ctm.transformPoint(Point.init(x1, y1));
        if (!std.math.isFinite(p0_dev.x) or !std.math.isFinite(p0_dev.y) or
            !std.math.isFinite(p1_dev.x) or !std.math.isFinite(p1_dev.y))
        {
            return;
        }

        // 2. Extend [bool, bool] — ISO 32000-1 Table 80 default is [false false]
        var ext0 = false;
        var ext1 = false;
        if (try self.resolveArrayEntry(sh_dict, "Extend")) |re| {
            if (re.len >= 2) {
                ext0 = if (re[0] == .bool) re[0].bool else false;
                ext1 = if (re[1] == .bool) re[1].bool else false;
            }
        }

        // 3. Precompute 256-entry palette (skip corrupt/dangling shading resources without aborting page)
        const palette = self.computeShadingPalette(sh_dict) catch |err| switch (err) {
            error.OutOfMemory, error.CircularReference => return err,
            else => return,
        };

        // 4. Build shading region edges and clipping list
        var s_bbox = self.state.clip_box orelse BoundingBox{
            .min_x = 0,
            .min_y = 0,
            .max_x = @floatFromInt(self.pixel_width),
            .max_y = @floatFromInt(self.pixel_height),
        };

        for (self.state.clips) |clip| {
            s_bbox = s_bbox.intersect(clip.bbox);
        }

        var edges: []Edge = &.{};
        var sh_rule: raster.FillRule = .non_zero;
        var sh_clips: []const raster.ClipPath = self.state.clips;

        if (try self.resolveArrayEntry(sh_dict, "BBox")) |sb_arr| {
            if (sb_arr.len >= 4) {
                const bx0 = sb_arr[0].asReal() orelse 0.0;
                const by0 = sb_arr[1].asReal() orelse 0.0;
                const bx1 = sb_arr[2].asReal() orelse 0.0;
                const by1 = sb_arr[3].asReal() orelse 0.0;
                const sb_box = try self.buildTransformedRectEdges(bx0, by0, bx1, by1);
                s_bbox = s_bbox.intersect(sb_box);

                std.mem.sort(Edge, self.scratch_edges.items, {}, Edge.lessThanY0);
                edges = try self.arena.allocator().dupe(Edge, self.scratch_edges.items);
                sh_rule = .non_zero;
            }
        }

        if (s_bbox.isEmpty()) return;

        if (edges.len == 0) {
            if (self.state.clips.len >= 1) {
                edges = try self.arena.allocator().dupe(Edge, self.state.clips[0].edges);
                sh_rule = self.state.clips[0].rule;
                sh_clips = self.state.clips[1..];
            } else {
                self.scratch_edges.clearRetainingCapacity();
                const pt0 = Point.init(s_bbox.min_x, s_bbox.min_y);
                const pt1 = Point.init(s_bbox.max_x, s_bbox.min_y);
                const pt2 = Point.init(s_bbox.max_x, s_bbox.max_y);
                const pt3 = Point.init(s_bbox.min_x, s_bbox.max_y);
                if (Edge.init(pt0, pt1)) |e| try self.scratch_edges.append(self.allocator, e);
                if (Edge.init(pt1, pt2)) |e| try self.scratch_edges.append(self.allocator, e);
                if (Edge.init(pt2, pt3)) |e| try self.scratch_edges.append(self.allocator, e);
                if (Edge.init(pt3, pt0)) |e| try self.scratch_edges.append(self.allocator, e);
                std.mem.sort(Edge, self.scratch_edges.items, {}, Edge.lessThanY0);
                edges = try self.arena.allocator().dupe(Edge, self.scratch_edges.items);
                sh_rule = .non_zero;
                sh_clips = &.{};
            }
        }

        const eff_alpha = geom.mulAlpha255(self.state.ca, self.state.group_alpha);

        try self.commands.append(self.allocator, DrawCommand{
            .shading = .{
                .p0 = p0_dev,
                .p1 = p1_dev,
                .extend0 = ext0,
                .extend1 = ext1,
                .palette = palette,
                .alpha = eff_alpha,
                .edges = edges,
                .rule = sh_rule,
                .bbox = s_bbox,
                .clips = sh_clips,
                .smask = self.state.effectiveSoftMask(),
            },
        });
    }
};

test "interpreter generates draw commands" {
    const minimal_pdf =
        "%PDF-1.4\n" ++
        "1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n" ++
        "2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n" ++
        "3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] /Contents 4 0 R >>\nendobj\n" ++
        "4 0 obj\n<< /Length 16 >>\nstream\n0 0 100 100 re f\nendstream\nendobj\n" ++
        "xref\n0 5\n" ++
        "0000000000 65535 f \n" ++
        "0000000009 00000 n \n" ++
        "0000000058 00000 n \n" ++
        "0000000115 00000 n \n" ++
        "0000000202 00000 n \n" ++
        "trailer\n<< /Size 5 /Root 1 0 R >>\n" ++
        "startxref\n268\n%%EOF\n";

    var doc = try PdfDocument.init(std.testing.allocator, minimal_pdf);
    defer doc.deinit();

    var interp = try Interpreter.init(std.testing.allocator, &doc, doc.pages.items[0], 72);
    defer interp.deinit();

    const cmds = try interp.interpret();
    try std.testing.expect(cmds.len > 0);
}

test "interpreter decodes inline image" {
    const inline_pdf =
        "%PDF-1.4\n" ++
        "1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n" ++
        "2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n" ++
        "3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] /Contents 4 0 R >>\nendobj\n" ++
        "4 0 obj\n<< /Length 61 >>\nstream\nq 50 0 0 50 10 10 cm BI /W 1 /H 1 /CS /RGB /BPC 8 ID \xff\x00\x00 EI Q\nendstream\nendobj\n" ++
        "xref\n0 5\n" ++
        "0000000000 65535 f \n" ++
        "0000000009 00000 n \n" ++
        "0000000058 00000 n \n" ++
        "0000000115 00000 n \n" ++
        "0000000202 00000 n \n" ++
        "trailer\n<< /Size 5 /Root 1 0 R >>\n" ++
        "startxref\n313\n%%EOF\n";

    var doc = try PdfDocument.init(std.testing.allocator, inline_pdf);
    defer doc.deinit();

    var interp = try Interpreter.init(std.testing.allocator, &doc, doc.pages.items[0], 72);
    defer interp.deinit();

    const cmds = try interp.interpret();
    try std.testing.expectEqual(@as(usize, 1), cmds.len);
    switch (cmds[0]) {
        .image => |img| {
            try std.testing.expectEqual(@as(u32, 1), img.width);
            try std.testing.expectEqual(@as(u32, 1), img.height);
            try std.testing.expectEqual(@as(u8, 3), img.components);
            try std.testing.expectEqual(@as(u8, 255), img.data[0]);
            try std.testing.expectEqual(@as(u8, 0), img.data[1]);
            try std.testing.expectEqual(@as(u8, 0), img.data[2]);
        },
        else => return error.TestExpectedEqual,
    }
}

test "interpreter decodes CMYK image with polynomial conversion" {
    const cmyk_pdf =
        "%PDF-1.4\n" ++
        "1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n" ++
        "2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n" ++
        "3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] /Contents 4 0 R >>\nendobj\n" ++
        "4 0 obj\n<< /Length 61 >>\nstream\nq 50 0 0 50 0 0 cm BI /W 1 /H 1 /CS /CMYK /BPC 8 ID \x00\xff\xff\x00 EI Q\nendstream\nendobj\n" ++
        "xref\n0 5\n" ++
        "0000000000 65535 f \n" ++
        "0000000009 00000 n \n" ++
        "0000000058 00000 n \n" ++
        "0000000115 00000 n \n" ++
        "0000000202 00000 n \n" ++
        "trailer\n<< /Size 5 /Root 1 0 R >>\n" ++
        "startxref\n313\n%%EOF\n";

    var doc = try PdfDocument.init(std.testing.allocator, cmyk_pdf);
    defer doc.deinit();

    var interp = try Interpreter.init(std.testing.allocator, &doc, doc.pages.items[0], 72);
    defer interp.deinit();

    const cmds = try interp.interpret();
    try std.testing.expectEqual(@as(usize, 1), cmds.len);
    switch (cmds[0]) {
        .image => |img| {
            try std.testing.expectEqual(@as(u32, 1), img.width);
            try std.testing.expectEqual(@as(u32, 1), img.height);
            try std.testing.expectEqual(@as(u8, 3), img.components);
            // Converted CMYK (0, 255, 255, 0) via PDF.js polynomial -> RGB (255, 46, 23)
            try std.testing.expectEqual(@as(u8, 255), img.data[0]);
            try std.testing.expectEqual(@as(u8, 46), img.data[1]);
            try std.testing.expectEqual(@as(u8, 23), img.data[2]);
        },
        else => return error.TestExpectedEqual,
    }
}

test "interpreter handles axial shading and clipping" {
    const shading_pdf =
        "%PDF-1.4\n" ++
        "1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n" ++
        "2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n" ++
        "3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] /Resources << /Shading << /Sh0 5 0 R >> >> /Contents 4 0 R >>\nendobj\n" ++
        "4 0 obj\n<< /Length 27 >>\nstream\n0 0 100 50 re W n /Sh0 sh\nendstream\nendobj\n" ++
        "5 0 obj\n<< /ShadingType 2 /ColorSpace /DeviceRGB /Coords [0 0 100 0] /Function 6 0 R >>\nendobj\n" ++
        "6 0 obj\n<< /FunctionType 2 /Domain [0 1] /C0 [1 0 0] /C1 [0 1 0] /N 1 >>\nendobj\n" ++
        "xref\n0 7\n" ++
        "0000000000 65535 f \n" ++
        "0000000009 00000 n \n" ++
        "0000000058 00000 n \n" ++
        "0000000115 00000 n \n" ++
        "0000000245 00000 n \n" ++
        "0000000320 00000 n \n" ++
        "0000000415 00000 n \n" ++
        "trailer\n<< /Size 7 /Root 1 0 R >>\n" ++
        "startxref\n495\n%%EOF\n";

    var doc = try PdfDocument.init(std.testing.allocator, shading_pdf);
    defer doc.deinit();

    var interp = try Interpreter.init(std.testing.allocator, &doc, doc.pages.items[0], 72);
    defer interp.deinit();

    const cmds = try interp.interpret();
    try std.testing.expectEqual(@as(usize, 1), cmds.len);
    switch (cmds[0]) {
        .shading => |s| {
            try std.testing.expect(s.edges.len > 0);
            // Palette start: C0 [1 0 0] -> RGB [255, 0, 0]
            try std.testing.expectEqual(@as(u8, 255), s.palette[0][0]);
            try std.testing.expectEqual(@as(u8, 0), s.palette[0][1]);
            try std.testing.expectEqual(@as(u8, 0), s.palette[0][2]);
            // Palette end: C1 [0 1 0] -> RGB [0, 255, 0]
            try std.testing.expectEqual(@as(u8, 0), s.palette[255][0]);
            try std.testing.expectEqual(@as(u8, 255), s.palette[255][1]);
            try std.testing.expectEqual(@as(u8, 0), s.palette[255][2]);
            // Default /Extend per ISO 32000-1 Table 80 is [false false]
            try std.testing.expectEqual(false, s.extend0);
            try std.testing.expectEqual(false, s.extend1);
        },
        else => return error.TestExpectedEqual,
    }
}

fn buildTestPdf(alloc: std.mem.Allocator, objects: []const []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    var offsets: std.ArrayList(usize) = .empty;
    defer offsets.deinit(alloc);

    try out.appendSlice(alloc, "%PDF-1.4\n");
    for (objects, 1..) |body, idx| {
        try offsets.append(alloc, out.items.len);
        const hdr = try std.fmt.allocPrint(alloc, "{d} 0 obj\n", .{idx});
        defer alloc.free(hdr);
        try out.appendSlice(alloc, hdr);
        try out.appendSlice(alloc, body);
        try out.appendSlice(alloc, "\nendobj\n");
    }

    const xref_off = out.items.len;
    const xref_hdr = try std.fmt.allocPrint(alloc, "xref\n0 {d}\n0000000000 65535 f \n", .{objects.len + 1});
    defer alloc.free(xref_hdr);
    try out.appendSlice(alloc, xref_hdr);
    for (offsets.items) |off| {
        const entry = try std.fmt.allocPrint(alloc, "{d:0>10} 00000 n \n", .{off});
        defer alloc.free(entry);
        try out.appendSlice(alloc, entry);
    }

    const trailer = try std.fmt.allocPrint(
        alloc,
        "trailer\n<< /Size {d} /Root 1 0 R >>\nstartxref\n{d}\n%%EOF\n",
        .{ objects.len + 1, xref_off },
    );
    defer alloc.free(trailer);
    try out.appendSlice(alloc, trailer);
    return out.toOwnedSlice(alloc);
}

test "interpreter B, B*, b, b* emit both fill and stroke" {
    const alloc = std.testing.allocator;
    const content =
        "0 0 20 20 re B\n" ++
        "30 0 20 20 re B*\n" ++
        "0 30 m 20 30 l 20 50 l b\n" ++
        "30 30 m 50 30 l 50 50 l b*\n";
    const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
    defer alloc.free(obj4);
    const pdf = try buildTestPdf(alloc, &.{
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] /Contents 4 0 R >>",
        obj4,
    });
    defer alloc.free(pdf);

    var doc = try PdfDocument.init(alloc, pdf);
    defer doc.deinit();

    var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
    defer interp.deinit();

    const cmds = try interp.interpret();
    // 4 operators x (1 fill + 1 stroke) = 8 commands
    try std.testing.expectEqual(@as(usize, 8), cmds.len);
}

test "interpreter WinAnsi bullet 0x95 renders non-empty glyph" {
    const alloc = std.testing.allocator;
    const content = "BT /F1 12 Tf 10 50 Td (\\225) Tj ET\n";
    const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
    defer alloc.free(obj4);
    const pdf = try buildTestPdf(alloc, &.{
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] /Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>",
        obj4,
        "<< /Type /Font /Subtype /TrueType /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
    });
    defer alloc.free(pdf);

    var doc = try PdfDocument.init(alloc, pdf);
    defer doc.deinit();

    var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
    defer interp.deinit();

    const cmds = try interp.interpret();
    try std.testing.expectEqual(@as(usize, 1), cmds.len);
}

test "interpreter ImageMask polarity matches ISO 32000-1" {
    const alloc = std.testing.allocator;
    // 2x1 1-bit mask with byte 0x80 (pixel 0 = bit 1, pixel 1 = bit 0)
    // Default /Decode [0 1]: bit 0 paints (alpha=255), bit 1 is transparent (alpha=0)
    const content = "q 10 0 0 10 0 0 cm BI /W 2 /H 1 /IM true /BPC 1 ID \x80 EI Q\n";
    const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
    defer alloc.free(obj4);
    const pdf = try buildTestPdf(alloc, &.{
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] /Contents 4 0 R >>",
        obj4,
    });
    defer alloc.free(pdf);

    var doc = try PdfDocument.init(alloc, pdf);
    defer doc.deinit();

    var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
    defer interp.deinit();

    const cmds = try interp.interpret();
    try std.testing.expectEqual(@as(usize, 1), cmds.len);
    const alpha = cmds[0].image.alpha_data.?;
    try std.testing.expectEqual(@as(u8, 0), alpha[0]);
    try std.testing.expectEqual(@as(u8, 255), alpha[1]);
}

test "interpreter Form BBox clips fills and isolates unbalanced Q" {
    const alloc = std.testing.allocator;
    const page_content = "1 0 0 rg /Fm0 Do 0 0 10 10 re f\n";
    const form_content = "Q Q Q 0 0 100 100 re f\n";
    const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ page_content.len, page_content });
    defer alloc.free(obj4);
    const obj5 = try std.fmt.allocPrint(alloc, "<< /Type /XObject /Subtype /Form /BBox [10 10 50 50] /Length {d} >>\nstream\n{s}endstream", .{ form_content.len, form_content });
    defer alloc.free(obj5);
    const pdf = try buildTestPdf(alloc, &.{
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] /Resources << /XObject << /Fm0 5 0 R >> >> /Contents 4 0 R >>",
        obj4,
        obj5,
    });
    defer alloc.free(pdf);

    var doc = try PdfDocument.init(alloc, pdf);
    defer doc.deinit();

    var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
    defer interp.deinit();

    const cmds = try interp.interpret();
    try std.testing.expectEqual(@as(usize, 2), cmds.len);
    // First fill inside Form must have Form BBox clip path
    try std.testing.expectEqual(@as(usize, 1), cmds[0].fill.clips.len);
    // Second fill after Form must preserve outer red color and have 0 clips
    try std.testing.expectEqual(@as(usize, 0), cmds[1].fill.clips.len);
    try std.testing.expectEqual(@as(u8, 255), cmds[1].fill.color.r);
    try std.testing.expectEqual(@as(u8, 0), cmds[1].fill.color.g);
}

test "interpreter FunctionType 0 sampled function and cs/scn + dashes" {
    const alloc = std.testing.allocator;
    const content =
        "/DeviceRGB cs 0 0 1 scn 0 0 10 10 re f\n" ++
        "[4 2] 0 d 0 20 m 20 20 l S\n" ++
        "/Sh0 sh\n";
    // 2-sample RGB sampled function: sample 0 = (0, 255, 0), sample 1 = (0, 0, 255)
    const sample_data = "\x00\xff\x00\x00\x00\xff";
    const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
    defer alloc.free(obj4);
    const obj6 = try std.fmt.allocPrint(alloc, "<< /FunctionType 0 /Domain [0 1] /Range [0 1 0 1 0 1] /Size [2] /BitsPerSample 8 /Length {d} >>\nstream\n{s}endstream", .{ sample_data.len, sample_data });
    defer alloc.free(obj6);
    const pdf = try buildTestPdf(alloc, &.{
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] /Resources << /Shading << /Sh0 5 0 R >> >> /Contents 4 0 R >>",
        obj4,
        "<< /ShadingType 2 /ColorSpace /DeviceRGB /Coords [0 0 100 0] /Function 6 0 R >>",
        obj6,
    });
    defer alloc.free(pdf);

    var doc = try PdfDocument.init(alloc, pdf);
    defer doc.deinit();

    var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
    defer interp.deinit();

    const cmds = try interp.interpret();
    try std.testing.expectEqual(@as(usize, 3), cmds.len);
    // cs/scn blue fill
    try std.testing.expectEqual(@as(u8, 0), cmds[0].fill.color.r);
    try std.testing.expectEqual(@as(u8, 255), cmds[0].fill.color.b);
    // dashed stroke emitted multiple dash pieces (> 2 edges)
    try std.testing.expect(cmds[1].fill.edges.len >= 6);
    // Sampled function palette: [0]=(0,255,0), [255]=(0,0,255)
    try std.testing.expectEqual(@as(u8, 0), cmds[2].shading.palette[0][0]);
    try std.testing.expectEqual(@as(u8, 255), cmds[2].shading.palette[0][1]);
    try std.testing.expectEqual(@as(u8, 255), cmds[2].shading.palette[255][2]);
}

test "interpreter adversarial edge cases: deferred W S, empty clip, Tr=3, Separation, RGB Decode, cyclic CS, huge MediaBox" {
    const alloc = std.testing.allocator;

    // 1. Deferred W S (ISO 32000-1 §8.5.4): stroke must NOT be clipped by the pending W path itself,
    //    while the next fill MUST receive the clip.
    {
        const content = "10 w 20 20 20 20 re W S 0 0 60 60 re f\n";
        const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
        defer alloc.free(obj4);
        const pdf = try buildTestPdf(alloc, &.{
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 60 60] /Contents 4 0 R >>",
            obj4,
        });
        defer alloc.free(pdf);
        var doc = try PdfDocument.init(alloc, pdf);
        defer doc.deinit();
        var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
        defer interp.deinit();
        const cmds = try interp.interpret();
        try std.testing.expectEqual(@as(usize, 2), cmds.len);
        // Stroke command has 0 clips (outer half preserved); subsequent fill has 1 clip!
        try std.testing.expectEqual(@as(usize, 0), cmds[0].fill.clips.len);
        try std.testing.expectEqual(@as(usize, 1), cmds[1].fill.clips.len);
    }

    // 2. Empty clipping path (W n on empty path) must clip out subsequent fills completely
    {
        const content = "W n 1 0 0 rg 0 0 50 50 re f\n";
        const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
        defer alloc.free(obj4);
        const pdf = try buildTestPdf(alloc, &.{
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Contents 4 0 R >>",
            obj4,
        });
        defer alloc.free(pdf);
        var doc = try PdfDocument.init(alloc, pdf);
        defer doc.deinit();
        var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
        defer interp.deinit();
        const cmds = try interp.interpret();
        try std.testing.expectEqual(@as(usize, 0), cmds.len);
    }

    // 3. Invisible text rendering mode (3 Tr) must emit 0 draw commands
    {
        const content = "BT /F1 12 Tf 3 Tr 10 10 Td (Hidden OCR) Tj ET\n";
        const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
        defer alloc.free(obj4);
        const pdf = try buildTestPdf(alloc, &.{
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 50] /Contents 4 0 R >>",
            obj4,
        });
        defer alloc.free(pdf);
        var doc = try PdfDocument.init(alloc, pdf);
        defer doc.deinit();
        var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
        defer interp.deinit();
        const cmds = try interp.interpret();
        try std.testing.expectEqual(@as(usize, 0), cmds.len);
    }

    // 4. Separation color space with FunctionType 2 tint transform (tint 1.0 -> pure red)
    {
        const content = "/CS1 cs 1.0 scn 0 0 50 50 re f\n";
        const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
        defer alloc.free(obj4);
        const pdf = try buildTestPdf(alloc, &.{
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Resources << /ColorSpace << /CS1 [/Separation /SpotRed /DeviceRGB 5 0 R] >> >> /Contents 4 0 R >>",
            obj4,
            "<< /FunctionType 2 /Domain [0 1] /C0 [1 1 1] /C1 [1 0 0] /N 1 >>",
        });
        defer alloc.free(pdf);
        var doc = try PdfDocument.init(alloc, pdf);
        defer doc.deinit();
        var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
        defer interp.deinit();
        const cmds = try interp.interpret();
        try std.testing.expectEqual(@as(usize, 1), cmds.len);
        try std.testing.expectEqual(@as(u8, 255), cmds[0].fill.color.r);
        try std.testing.expectEqual(@as(u8, 0), cmds[0].fill.color.g);
        try std.testing.expectEqual(@as(u8, 0), cmds[0].fill.color.b);
    }

    // 5. Inverted RGB /Decode [1 0 1 0 1 0]: white input pixel (255,255,255) -> black (0,0,0)
    {
        const content = "q 50 0 0 50 0 0 cm BI /W 1 /H 1 /CS /RGB /BPC 8 /D [1 0 1 0 1 0] ID \xff\xff\xff EI Q\n";
        const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
        defer alloc.free(obj4);
        const pdf = try buildTestPdf(alloc, &.{
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Contents 4 0 R >>",
            obj4,
        });
        defer alloc.free(pdf);
        var doc = try PdfDocument.init(alloc, pdf);
        defer doc.deinit();
        var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
        defer interp.deinit();
        const cmds = try interp.interpret();
        try std.testing.expectEqual(@as(usize, 1), cmds.len);
        try std.testing.expectEqual(@as(u8, 0), cmds[0].image.data[0]);
        try std.testing.expectEqual(@as(u8, 0), cmds[0].image.data[1]);
        try std.testing.expectEqual(@as(u8, 0), cmds[0].image.data[2]);
    }

    // 6. Cyclic /ColorSpace resource must terminate safely without stack overflow
    {
        const content = "/CS1 cs 0 0 10 10 re f\n";
        const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
        defer alloc.free(obj4);
        const pdf = try buildTestPdf(alloc, &.{
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Resources << /ColorSpace << /CS1 /CS2 /CS2 /CS1 >> >> /Contents 4 0 R >>",
            obj4,
        });
        defer alloc.free(pdf);
        var doc = try PdfDocument.init(alloc, pdf);
        defer doc.deinit();
        var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
        defer interp.deinit();
        const cmds = try interp.interpret();
        try std.testing.expectEqual(@as(usize, 1), cmds.len);
    }

    // 7. Huge MediaBox must return error.PageTooLarge instead of panicking in @intFromFloat
    {
        const content = "0 0 10 10 re f\n";
        const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
        defer alloc.free(obj4);
        const pdf = try buildTestPdf(alloc, &.{
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 1e20 1e20] /Contents 4 0 R >>",
            obj4,
        });
        defer alloc.free(pdf);
        var doc = try PdfDocument.init(alloc, pdf);
        defer doc.deinit();
        try std.testing.expectError(error.PageTooLarge, Interpreter.init(alloc, &doc, doc.pages.items[0], 300));
    }

    // 8. Unsupported progressive JPEG (SOF2) image skips cleanly without aborting the page's vector fill
    {
        const content = "q 10 0 0 10 0 0 cm /ImBad Do Q 1 0 0 rg 0 0 20 20 re f\n";
        const sof2 = "\xff\xd8\xff\xc2\x00\x0b\x08\x00\x01\x00\x01\x01\x01\x11\x00\xff\xd9";
        const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
        defer alloc.free(obj4);
        const obj5 = try std.fmt.allocPrint(alloc, "<< /Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /DCTDecode /Length {d} >>\nstream\n{s}\nendstream", .{ sof2.len, sof2 });
        defer alloc.free(obj5);
        const pdf = try buildTestPdf(alloc, &.{
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Resources << /XObject << /ImBad 5 0 R >> >> /Contents 4 0 R >>",
            obj4,
            obj5,
        });
        defer alloc.free(pdf);
        var doc = try PdfDocument.init(alloc, pdf);
        defer doc.deinit();
        var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
        defer interp.deinit();
        const cmds = try interp.interpret();
        try std.testing.expectEqual(@as(usize, 1), cmds.len);
        try std.testing.expectEqual(@as(u8, 255), cmds[0].fill.color.r);
    }
}

fn buildMinimalJ2kTestCodestream(alloc: std.mem.Allocator, width: u32, height: u32, comps: u16, ssiz: u8) ![]u8 {
    var cs: std.ArrayList(u8) = .empty;
    errdefer cs.deinit(alloc);
    const appendBe16 = struct {
        fn call(a: std.mem.Allocator, list: *std.ArrayList(u8), v: u16) !void {
            try list.appendSlice(a, &.{ @intCast((v >> 8) & 0xFF), @intCast(v & 0xFF) });
        }
    }.call;
    const appendBe32 = struct {
        fn call(a: std.mem.Allocator, list: *std.ArrayList(u8), v: u32) !void {
            try list.appendSlice(a, &.{
                @intCast((v >> 24) & 0xFF),
                @intCast((v >> 16) & 0xFF),
                @intCast((v >> 8) & 0xFF),
                @intCast(v & 0xFF),
            });
        }
    }.call;

    // SOC
    try cs.appendSlice(alloc, &.{ 0xFF, 0x4F });
    // SIZ
    try cs.appendSlice(alloc, &.{ 0xFF, 0x51 });
    try appendBe16(alloc, &cs, 38 + 3 * comps);
    try appendBe16(alloc, &cs, 0); // Rsiz
    try appendBe32(alloc, &cs, width); // Xsiz
    try appendBe32(alloc, &cs, height); // Ysiz
    try appendBe32(alloc, &cs, 0); // XOsiz
    try appendBe32(alloc, &cs, 0); // YOsiz
    try appendBe32(alloc, &cs, width); // XTsiz
    try appendBe32(alloc, &cs, height); // YTsiz
    try appendBe32(alloc, &cs, 0); // XTOsiz
    try appendBe32(alloc, &cs, 0); // YTOsiz
    try appendBe16(alloc, &cs, comps);
    for (0..comps) |_| {
        try cs.appendSlice(alloc, &.{ ssiz, 1, 1 });
    }
    // COD (0 levels, 5/3 lossless, 1 layer, LRCP, no MCT)
    try cs.appendSlice(alloc, &.{ 0xFF, 0x52, 0x00, 0x0C, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x02, 0x02, 0x00, 0x01 });
    // QCD (reversible, 2 guard bits, 1 subband exponent = (ssiz+1))
    const bpc_exp: u8 = ((ssiz & 0x7F) + 1) << 3;
    try cs.appendSlice(alloc, &.{ 0xFF, 0x5C, 0x00, 0x04, 0x40, bpc_exp });
    // SOT + SOD + comps empty packet headers (0x00 each)
    try cs.appendSlice(alloc, &.{ 0xFF, 0x90, 0x00, 0x0A, 0x00, 0x00 });
    try appendBe32(alloc, &cs, @as(u32, 12 + 2 + comps));
    try cs.appendSlice(alloc, &.{ 0x00, 0x01, 0xFF, 0x93 });
    for (0..comps) |_| {
        try cs.append(alloc, 0x00);
    }
    // EOC
    try cs.appendSlice(alloc, &.{ 0xFF, 0xD9 });
    return cs.toOwnedSlice(alloc);
}

test "interpreter inline image fixes: IM default BPC=1, array CS, truncated EI advance, huge W overflow" {
    const alloc = std.testing.allocator;

    // 1. BI /IM true without /BPC must default BPC to 1 (not 8)
    {
        const content = "q 10 0 0 10 0 0 cm BI /W 2 /H 1 /IM true ID \x80 EI Q\n";
        const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
        defer alloc.free(obj4);
        const pdf = try buildTestPdf(alloc, &.{
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Contents 4 0 R >>",
            obj4,
        });
        defer alloc.free(pdf);
        var doc = try PdfDocument.init(alloc, pdf);
        defer doc.deinit();
        var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
        defer interp.deinit();
        const cmds = try interp.interpret();
        try std.testing.expectEqual(@as(usize, 1), cmds.len);
        const alpha = cmds[0].image.alpha_data.?;
        try std.testing.expectEqual(@as(u8, 0), alpha[0]);
        try std.testing.expectEqual(@as(u8, 255), alpha[1]);
    }

    // 2. Non-bare-name /CS [/I /RGB 1 <FF000000FF00>] uses 1 component/pixel and preserves subsequent fill
    {
        const content = "q 10 0 0 10 0 0 cm BI /W 2 /H 1 /CS [/I /RGB 1 <FF000000FF00>] /BPC 8 ID \x00\x01 EI Q 0 0 1 rg 0 0 5 5 re f\n";
        const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
        defer alloc.free(obj4);
        const pdf = try buildTestPdf(alloc, &.{
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Contents 4 0 R >>",
            obj4,
        });
        defer alloc.free(pdf);
        var doc = try PdfDocument.init(alloc, pdf);
        defer doc.deinit();
        var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
        defer interp.deinit();
        const cmds = try interp.interpret();
        try std.testing.expectEqual(@as(usize, 2), cmds.len);
        try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 0, 255, 0 }, cmds[0].image.data[0..6]);
        try std.testing.expectEqual(@as(u8, 255), cmds[1].fill.color.b);
    }

    // 3. Truncated inline image (exp > remaining) MUST still advance lexer past EI
    {
        const content = "BI /W 20 /H 20 /CS /RGB /BPC 8 ID \x00\x01 EI 1 0 0 rg 0 0 10 10 re f\n";
        const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
        defer alloc.free(obj4);
        const pdf = try buildTestPdf(alloc, &.{
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Contents 4 0 R >>",
            obj4,
        });
        defer alloc.free(pdf);
        var doc = try PdfDocument.init(alloc, pdf);
        defer doc.deinit();
        var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
        defer interp.deinit();
        const cmds = try interp.interpret();
        // Truncated inline image advanced past EI so the following red vector fill still executes!
        try std.testing.expect(cmds.len >= 1);
        const last_cmd = cmds[cmds.len - 1];
        try std.testing.expect(last_cmd == .fill);
        try std.testing.expectEqual(@as(u8, 255), last_cmd.fill.color.r);
        try std.testing.expectEqual(@as(u8, 0), last_cmd.fill.color.g);
    }

    // 4. Huge W near maxInt(i64) must NOT trigger (bits + 7)/8 integer overflow panic
    {
        const content = "BI /W 9223372036854775807 /H 1 /CS /G /BPC 1 ID \x00 EI 0 1 0 rg 0 0 10 10 re f\n";
        const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
        defer alloc.free(obj4);
        const pdf = try buildTestPdf(alloc, &.{
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Contents 4 0 R >>",
            obj4,
        });
        defer alloc.free(pdf);
        var doc = try PdfDocument.init(alloc, pdf);
        defer doc.deinit();
        var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
        defer interp.deinit();
        const cmds = try interp.interpret();
        try std.testing.expectEqual(@as(usize, 1), cmds.len);
        try std.testing.expectEqual(@as(u8, 255), cmds[0].fill.color.g);
    }
}

test "interpreter JPX fixes: no BPC!=8 double-unpack on main & SMask, general SMask /Decode, 4-comp omitted CS" {
    const alloc = std.testing.allocator;

    // 1. 1-comp 4-bit JPX main image (/BPC 4) + 1-comp 16-bit JPX /SMask (/BPC 16) + general /Decode [0.2 0.8]
    // Empty lossless packet => zero coeffs => DC level shift => 128 in 8-bit output for both!
    const jpx_4bit = try buildMinimalJ2kTestCodestream(alloc, 2, 1, 1, 3); // 4-bit unsigned
    defer alloc.free(jpx_4bit);
    const jpx_12bit = try buildMinimalJ2kTestCodestream(alloc, 2, 1, 1, 11); // 12-bit unsigned
    defer alloc.free(jpx_12bit);

    const content = "q 20 0 0 10 0 0 cm /Im1 Do Q\n";
    const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
    defer alloc.free(obj4);
    const obj5 = try std.fmt.allocPrint(
        alloc,
        "<< /Type /XObject /Subtype /Image /Width 2 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 4 /Filter /JPXDecode /SMask 6 0 R /Length {d} >>\nstream\n{s}\nendstream",
        .{ jpx_4bit.len, jpx_4bit },
    );
    defer alloc.free(obj5);
    const obj6 = try std.fmt.allocPrint(
        alloc,
        "<< /Type /XObject /Subtype /Image /Width 2 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 16 /Filter /JPXDecode /Decode [0.2 0.8] /Length {d} >>\nstream\n{s}\nendstream",
        .{ jpx_12bit.len, jpx_12bit },
    );
    defer alloc.free(obj6);
    const pdf = try buildTestPdf(alloc, &.{
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Resources << /XObject << /Im1 5 0 R >> >> /Contents 4 0 R >>",
        obj4,
        obj5,
        obj6,
    });
    defer alloc.free(pdf);

    var doc = try PdfDocument.init(alloc, pdf);
    defer doc.deinit();
    var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
    defer interp.deinit();
    const cmds = try interp.interpret();
    try std.testing.expectEqual(@as(usize, 1), cmds.len);
    // 4-bit DC level shift = 8 -> scaled 8*255/15 = 136 (NOT double-unpacked!)
    try std.testing.expectEqual(@as(usize, 2), cmds[0].image.data.len);
    try std.testing.expect(cmds[0].image.data[0] >= 127 and cmds[0].image.data[0] <= 137);
    try std.testing.expectEqual(cmds[0].image.data[0], cmds[0].image.data[1]);
    // 12-bit SMask DC level shift = 2048 -> ~128 -> /Decode [0.2 0.8] => ~0.5 * 255 = ~128 (NOT 0 or double-unpacked!)
    const alpha = cmds[0].image.alpha_data.?;
    try std.testing.expectEqual(@as(usize, 2), alpha.len);
    try std.testing.expect(alpha[0] >= 120 and alpha[0] <= 136);
    try std.testing.expectEqual(alpha[0], alpha[1]);

    // 2. 4-component JPX with omitted /ColorSpace must render as CMYK (not silently dropped!)
    const jpx_4ch = try buildMinimalJ2kTestCodestream(alloc, 2, 1, 4, 7); // 4-comp 8-bit
    defer alloc.free(jpx_4ch);
    const obj5_4ch = try std.fmt.allocPrint(
        alloc,
        "<< /Type /XObject /Subtype /Image /Width 2 /Height 1 /Filter /JPXDecode /Length {d} >>\nstream\n{s}\nendstream",
        .{ jpx_4ch.len, jpx_4ch },
    );
    defer alloc.free(obj5_4ch);
    const pdf4 = try buildTestPdf(alloc, &.{
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Resources << /XObject << /Im1 5 0 R >> >> /Contents 4 0 R >>",
        obj4,
        obj5_4ch,
    });
    defer alloc.free(pdf4);
    var doc4 = try PdfDocument.init(alloc, pdf4);
    defer doc4.deinit();
    var interp4 = try Interpreter.init(alloc, &doc4, doc4.pages.items[0], 72);
    defer interp4.deinit();
    const cmds4 = try interp4.interpret();
    try std.testing.expectEqual(@as(usize, 1), cmds4.len);
    const expected_cmyk_rgb = geom.cmykBytesToRgb(128, 128, 128, 128);
    try std.testing.expectEqualSlices(u8, &expected_cmyk_rgb, cmds4[0].image.data[0..3]);
}

test "interpreter Indexed Separation/DeviceN, Indexed /Decode, and cs/CS Table 74 defaults" {
    const alloc = std.testing.allocator;

    // 1. [/Indexed [/Separation /SpotBlue /DeviceRGB 6 0 R] 1 <00FF>] (1-byte tint per entry!) + /Decode [1 0]
    // Tint 0 -> white (255,255,255); tint 1 -> blue (0,0,255).
    // Pixel 0 = raw 0, pixel 1 = raw 1. With /Decode [1 0]: pixel 0 -> index 1 (blue), pixel 1 -> index 0 (white)!
    const content =
        "/IdxSep cs 0 0 5 5 re f\n" ++
        "/SepRed cs 10 0 5 5 re f\n" ++
        "/SepRed CS 0 10 m 10 10 l S\n" ++
        "q 10 0 0 10 0 0 cm /ImIdx Do Q\n" ++
        "q 10 0 0 10 20 0 cm /ImDevN Do Q\n";
    const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
    defer alloc.free(obj4);
    const raw_idx = "\x00\x01";
    const obj7 = try std.fmt.allocPrint(
        alloc,
        "<< /Type /XObject /Subtype /Image /Width 2 /Height 1 /BitsPerComponent 1 /ColorSpace /IdxSep /Decode [1 0] /Length 1 >>\nstream\n\x40\nendstream",
        .{},
    );
    defer alloc.free(obj7);
    const obj8 = try std.fmt.allocPrint(
        alloc,
        "<< /Type /XObject /Subtype /Image /Width 2 /Height 1 /BitsPerComponent 8 /ColorSpace /IdxDevN /Length {d} >>\nstream\n{s}\nendstream",
        .{ raw_idx.len, raw_idx },
    );
    defer alloc.free(obj8);

    const pdf = try buildTestPdf(alloc, &.{
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Resources << " ++
            "/ColorSpace << " ++
            "/SepRed [/Separation /SpotRed /DeviceRGB 5 0 R] " ++
            "/IdxSep [/Indexed [/Separation /SpotBlue /DeviceRGB 6 0 R] 1 <00FF>] " ++
            "/IdxDevN [/Indexed [/DeviceN [/SpotRed] /DeviceRGB 5 0 R] 1 <00FF>] " ++
            ">> /XObject << /ImIdx 7 0 R /ImDevN 8 0 R >> >> /Contents 4 0 R >>",
        obj4,
        "<< /FunctionType 2 /Domain [0 1] /C0 [1 1 1] /C1 [1 0 0] /N 1 >>",
        "<< /FunctionType 2 /Domain [0 1] /C0 [1 1 1] /C1 [0 0 1] /N 1 >>",
        obj7,
        obj8,
    });
    defer alloc.free(pdf);

    var doc = try PdfDocument.init(alloc, pdf);
    defer doc.deinit();
    var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
    defer interp.deinit();
    const cmds = try interp.interpret();
    try std.testing.expectEqual(@as(usize, 5), cmds.len);

    // Command 0: /IdxSep cs default color = palette[0] (tint 0 -> white 255,255,255)
    try std.testing.expectEqual(@as(u8, 255), cmds[0].fill.color.r);
    try std.testing.expectEqual(@as(u8, 255), cmds[0].fill.color.g);
    try std.testing.expectEqual(@as(u8, 255), cmds[0].fill.color.b);
    // Command 1: /SepRed cs default color = tint 1.0 (red 255,0,0)
    try std.testing.expectEqual(@as(u8, 255), cmds[1].fill.color.r);
    try std.testing.expectEqual(@as(u8, 0), cmds[1].fill.color.g);
    try std.testing.expectEqual(@as(u8, 0), cmds[1].fill.color.b);
    // Command 2: /SepRed CS default stroke color = tint 1.0 (red 255,0,0)
    try std.testing.expectEqual(@as(u8, 255), cmds[2].fill.color.r);
    try std.testing.expectEqual(@as(u8, 0), cmds[2].fill.color.g);
    // Command 3: 1-bit Indexed Separation with byte 0x40 (px0=0, px1=1) and /Decode [1 0] -> px0=blue, px1=white
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 255, 255, 255, 255 }, cmds[3].image.data[0..6]);
    // Command 4: 8-bit Indexed 1-colorant DeviceN -> px0=white, px1=red
    try std.testing.expectEqualSlices(u8, &.{ 255, 255, 255, 255, 0, 0 }, cmds[4].image.data[0..6]);
}

test "interpreter SMask /S /Alpha vs /Luminosity, Form resource inheritance, ShadingType filter, Separation shading" {
    const alloc = std.testing.allocator;

    const content =
        "/ShNamed sh\n" ++
        "/ShDevN sh\n" ++
        "/GSLum gs 0 0 10 10 re f\n" ++
        "/GSAlpha gs 0 0 10 10 re f\n" ++
        "/GSRadial gs 0 0 10 10 re f\n";
    const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
    defer alloc.free(obj4);
    const lum_form = "/ShNamed sh\n";
    const obj8 = try std.fmt.allocPrint(alloc, "<< /Type /XObject /Subtype /Form /BBox [0 0 50 50] /Length {d} >>\nstream\n{s}endstream", .{ lum_form.len, lum_form });
    defer alloc.free(obj8);
    const rad_form = "/ShRad sh\n";
    const obj9 = try std.fmt.allocPrint(alloc, "<< /Type /XObject /Subtype /Form /BBox [0 0 50 50] /Length {d} >>\nstream\n{s}endstream", .{ rad_form.len, rad_form });
    defer alloc.free(obj9);

    const pdf = try buildTestPdf(alloc, &.{
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Resources << " ++
            "/ColorSpace << /NamedSep [/Separation /SpotRed /DeviceRGB 5 0 R] >> " ++
            "/Shading << /ShNamed 6 0 R /ShDevN 7 0 R /ShRad 10 0 R >> " ++
            "/ExtGState << " ++
            "/GSLum << /SMask << /S /Luminosity /G 8 0 R >> >> " ++
            "/GSAlpha << /SMask << /S /Alpha /G 8 0 R >> >> " ++
            "/GSRadial << /SMask << /S /Luminosity /G 9 0 R >> >> " ++
            ">> >> /Contents 4 0 R >>",
        obj4,
        // 5: tint transform (0 -> white, 1 -> red)
        "<< /FunctionType 2 /Domain [0 1] /C0 [1 1 1] /C1 [1 0 0] /N 1 >>",
        // 6: Axial shading with named /ColorSpace /NamedSep
        "<< /ShadingType 2 /ColorSpace /NamedSep /Coords [0 0 50 0] /Function << /FunctionType 2 /Domain [0 1] /C0 [0] /C1 [1] /N 1 >> >>",
        // 7: Axial shading with 1-colorant DeviceN
        "<< /ShadingType 2 /ColorSpace [/DeviceN [/SpotRed] /DeviceRGB 5 0 R] /Coords [0 0 50 0] /Function << /FunctionType 2 /Domain [0 1] /C0 [0] /C1 [1] /N 1 >> >>",
        // 8: Luminosity SMask Form with NO /Resources (must inherit page /Resources!)
        obj8,
        // 9: Radial shading Form (ShadingType 3 must NOT be treated as axial)
        obj9,
        // 10: Radial shading (ShadingType 3)
        "<< /ShadingType 3 /ColorSpace /DeviceGray /Coords [0 0 0 25 25 25] /Function << /FunctionType 2 /Domain [0 1] /C0 [0] /C1 [1] /N 1 >> >>",
    });
    defer alloc.free(pdf);

    var doc = try PdfDocument.init(alloc, pdf);
    defer doc.deinit();
    var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
    defer interp.deinit();
    const cmds = try interp.interpret();
    try std.testing.expectEqual(@as(usize, 5), cmds.len);

    // Named Separation shading: t=0 -> white (255,255,255), t=1 -> red (255,0,0)
    try std.testing.expectEqualSlices(u8, &.{ 255, 255, 255 }, &cmds[0].shading.palette[0]);
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0 }, &cmds[0].shading.palette[255]);
    // 1-colorant DeviceN shading: t=0 -> white, t=1 -> red
    try std.testing.expectEqualSlices(u8, &.{ 255, 255, 255 }, &cmds[1].shading.palette[0]);
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0 }, &cmds[1].shading.palette[255]);
    // /GSLum inherited page /ShNamed and /NamedSep -> non-null SoftMask with white(255) -> red lum(~77)
    try std.testing.expect(cmds[2].fill.smask != null);
    try std.testing.expectEqual(@as(u8, 255), cmds[2].fill.smask.?.palette[0]);
    try std.testing.expect(cmds[2].fill.smask.?.palette[255] >= 75 and cmds[2].fill.smask.?.palette[255] <= 78);
    // /GSAlpha must NOT treat /S /Alpha as /Luminosity AND must clear prior smask
    try std.testing.expect(cmds[3].fill.smask == null);
    // /GSRadial ShadingType 3 must NOT be misinterpreted as axial ShadingType 2
    try std.testing.expect(cmds[4].fill.smask == null);
}

test "interpreter DCTDecode: non-Adobe CMYK + inverted /Decode, 1-comp Separation, bogus dict Width" {
    const alloc = std.testing.allocator;

    // 4-comp non-Adobe CMYK JPEG where every channel decodes to 0 (DC category 10 with 10 zero bits => -1023 => pixel 0)
    const cmyk_zero_jpeg = [_]u8{
        0xFF, 0xD8,
        0xFF, 0xDB, 0x00, 0x43, 0x00,
    } ++ ([_]u8{1} ** 64) ++ [_]u8{
        0xFF, 0xC0, 0x00, 0x14, 0x08, 0x00, 0x01, 0x00, 0x01, 0x04,
        0x01, 0x11, 0x00, 0x02, 0x11, 0x00, 0x03, 0x11, 0x00, 0x04, 0x11, 0x00,
        // DC Huffman table 0: 1 code of len 1 -> symbol 10 (0x0A)
        0xFF, 0xC4, 0x00, 0x14, 0x00, 0x01,
    } ++ ([_]u8{0} ** 15) ++ [_]u8{
        0x0A,
        // AC Huffman table 0: 1 code of len 1 -> symbol 0 (EOB)
        0xFF, 0xC4, 0x00, 0x14, 0x10, 0x01,
    } ++ ([_]u8{0} ** 16) ++ [_]u8{
        0xFF, 0xDA, 0x00, 0x0E, 0x04,
        0x01, 0x00, 0x02, 0x00, 0x03, 0x00, 0x04, 0x00,
        0x00, 0x3F, 0x00,
        // 4 blocks * (1 bit DC code 0 + 10 bits 0 + 1 bit EOB 0) = 48 zero bits = 6 zero bytes
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0xFF, 0xD9,
    };

    // 1-comp baseline JPEG with DC=0 -> pixel 128
    const gray_mid_jpeg = [_]u8{
        0xFF, 0xD8,
        0xFF, 0xDB, 0x00, 0x43, 0x00,
    } ++ ([_]u8{1} ** 64) ++ [_]u8{
        0xFF, 0xC0, 0x00, 0x0B, 0x08, 0x00, 0x01, 0x00, 0x01, 0x01,
        0x01, 0x11, 0x00,
        0xFF, 0xC4, 0x00, 0x14, 0x00, 0x01,
    } ++ ([_]u8{0} ** 16) ++ [_]u8{
        0xFF, 0xC4, 0x00, 0x14, 0x10, 0x01,
    } ++ ([_]u8{0} ** 16) ++ [_]u8{
        0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3F, 0x00,
        0x3F, 0xFF, 0xD9,
    };

    const content = "q 10 0 0 10 0 0 cm /ImCmyk Do /ImSep Do Q\n";
    const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
    defer alloc.free(obj4);
    const obj5 = try std.fmt.allocPrint(
        alloc,
        "<< /Type /XObject /Subtype /Image /Width 2500000000 /Height 2500000000 /ColorSpace /DeviceCMYK /BitsPerComponent 8 /Filter /DCTDecode /Decode [1 0 1 0 1 0 1 0] /Length {d} >>\nstream\n{s}\nendstream",
        .{ cmyk_zero_jpeg.len, &cmyk_zero_jpeg },
    );
    defer alloc.free(obj5);
    const obj6 = try std.fmt.allocPrint(
        alloc,
        "<< /Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace [/Separation /SpotRed /DeviceRGB 7 0 R] /BitsPerComponent 8 /Filter /DCTDecode /Length {d} >>\nstream\n{s}\nendstream",
        .{ gray_mid_jpeg.len, &gray_mid_jpeg },
    );
    defer alloc.free(obj6);

    const pdf = try buildTestPdf(alloc, &.{
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Resources << /XObject << /ImCmyk 5 0 R /ImSep 6 0 R >> >> /Contents 4 0 R >>",
        obj4,
        obj5,
        obj6,
        "<< /FunctionType 2 /Domain [0 1] /C0 [1 1 1] /C1 [1 0 0] /N 1 >>",
    });
    defer alloc.free(pdf);

    var doc = try PdfDocument.init(alloc, pdf);
    defer doc.deinit();
    var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
    defer interp.deinit();
    const cmds = try interp.interpret();
    try std.testing.expectEqual(@as(usize, 2), cmds.len);

    // ImCmyk: decoded 1x1 overrides bogus 2.5B dict Width/Height; raw (0,0,0,0) + /Decode [1 0...] => CMYK (255,255,255,255) => dark rich black (NOT white!)
    try std.testing.expectEqual(@as(u32, 1), cmds[0].image.width);
    try std.testing.expectEqual(@as(u32, 1), cmds[0].image.height);
    const expected_black = geom.cmykBytesToRgb(255, 255, 255, 255);
    try std.testing.expect(expected_black[0] < 20 and expected_black[1] < 20 and expected_black[2] < 20);
    try std.testing.expectEqualSlices(u8, &expected_black, cmds[0].image.data[0..3]);

    // ImSep: 1-comp DCT (128 -> tint ~0.502) evaluated via Separation tintTransform -> (255, ~127, ~127), NOT gray (128,128,128)
    try std.testing.expectEqual(@as(u8, 255), cmds[1].image.data[0]);
    try std.testing.expect(cmds[1].image.data[1] >= 125 and cmds[1].image.data[1] <= 129);
    try std.testing.expectEqual(cmds[1].image.data[1], cmds[1].image.data[2]);
}

test "interpreter propagates CircularReference and OutOfMemory instead of swallowing" {
    const alloc = std.testing.allocator;

    // 1. Cyclic indirect /SMask reference must return error.CircularReference
    {
        const content = "/GS1 gs 0 0 10 10 re f\n";
        const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
        defer alloc.free(obj4);
        const pdf = try buildTestPdf(alloc, &.{
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Resources << /ExtGState << /GS1 << /SMask 5 0 R >> >> >> /Contents 4 0 R >>",
            obj4,
            "5 0 R",
        });
        defer alloc.free(pdf);
        var doc = try PdfDocument.init(alloc, pdf);
        defer doc.deinit();
        var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
        defer interp.deinit();
        try std.testing.expectError(error.CircularReference, interp.interpret());
    }

    // 2. OutOfMemory during interpret must propagate (not be swallowed by catch null)
    {
        const content = "1 0 0 rg 0 0 50 50 re f\n";
        const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
        defer alloc.free(obj4);
        const pdf = try buildTestPdf(alloc, &.{
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Contents 4 0 R >>",
            obj4,
        });
        defer alloc.free(pdf);
        var doc = try PdfDocument.init(alloc, pdf);
        defer doc.deinit();

        var failing = std.testing.FailingAllocator.init(alloc, .{ .fail_index = 1 });
        var interp = try Interpreter.init(failing.allocator(), &doc, doc.pages.items[0], 72);
        defer interp.deinit();
        try std.testing.expectError(error.OutOfMemory, interp.interpret());
    }
}

test "interpreter edge cases: inline Flate trailing 0x20, 4-bit Indexed JPX, JP2 Gray+Alpha, indirect dims, nested SMask CS, JPX ImageMask" {
    const alloc = std.testing.allocator;

    // 1. Inline FlateDecode image whose zlib Adler32 ends in 0x20 (' ') followed by " EI":
    //    Payload = [0x1F] -> Adler32 = 0x00200020 (trailing byte 0x20 must NOT be stripped by EI scanner!)
    {
        const zlib_0x1f = [_]u8{ 0x78, 0x01, 0x01, 0x01, 0x00, 0xFE, 0xFF, 0x1F, 0x00, 0x20, 0x00, 0x20 };
        const content = try std.fmt.allocPrint(
            alloc,
            "q 10 0 0 10 0 0 cm BI /W 1 /H 1 /CS /G /BPC 8 /F /Fl ID {s} EI Q\n",
            .{&zlib_0x1f},
        );
        defer alloc.free(content);
        const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
        defer alloc.free(obj4);
        const pdf = try buildTestPdf(alloc, &.{
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Contents 4 0 R >>",
            obj4,
        });
        defer alloc.free(pdf);
        var doc = try PdfDocument.init(alloc, pdf);
        defer doc.deinit();
        var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
        defer interp.deinit();
        const cmds = try interp.interpret();
        try std.testing.expectEqual(@as(usize, 1), cmds.len);
        try std.testing.expectEqual(@as(u8, 0x1F), cmds[0].image.data[0]);
    }

    // 2. 4-bit JPXDecode + [/Indexed /DeviceRGB 15 <...>] with omitted /Decode:
    //    4-bit zero-coeff J2K => sample 8 (scaled to 136 by jpx.decode); must map back to palette[8] (green), NOT palette[15] (red)!
    {
        const jpx_4b = try buildMinimalJ2kTestCodestream(alloc, 1, 1, 1, 3); // 4-bit unsigned
        defer alloc.free(jpx_4b);
        var pal_hex: [16 * 6]u8 = undefined;
        for (0..16) |pi| {
            const hex: *const [6]u8 = if (pi == 8) "00FF00" else if (pi == 15) "FF0000" else "000000";
            @memcpy(pal_hex[pi * 6 .. (pi + 1) * 6], hex);
        }
        const content = "q 10 0 0 10 0 0 cm /ImIdxJpx Do Q\n";
        const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
        defer alloc.free(obj4);
        const obj5 = try std.fmt.allocPrint(
            alloc,
            "<< /Type /XObject /Subtype /Image /Width 1 /Height 1 /BitsPerComponent 4 /ColorSpace [/Indexed /DeviceRGB 15 <{s}>] /Filter /JPXDecode /Length {d} >>\nstream\n{s}\nendstream",
            .{ &pal_hex, jpx_4b.len, jpx_4b },
        );
        defer alloc.free(obj5);
        const pdf = try buildTestPdf(alloc, &.{
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Resources << /XObject << /ImIdxJpx 5 0 R >> >> /Contents 4 0 R >>",
            obj4,
            obj5,
        });
        defer alloc.free(pdf);
        var doc = try PdfDocument.init(alloc, pdf);
        defer doc.deinit();
        var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
        defer interp.deinit();
        const cmds = try interp.interpret();
        try std.testing.expectEqual(@as(usize, 1), cmds.len);
        try std.testing.expectEqualSlices(u8, &.{ 0, 255, 0 }, cmds[0].image.data[0..3]);
    }

    // 3. 2-channel JP2 Gray + Alpha (cdef opacity channel) must render with embedded alpha, not be dropped!
    {
        const j2k_2ch = try buildMinimalJ2kTestCodestream(alloc, 1, 1, 2, 7);
        defer alloc.free(j2k_2ch);
        var jp2: std.ArrayList(u8) = .empty;
        defer jp2.deinit(alloc);
        // JP2 signature box (12 bytes)
        try jp2.appendSlice(alloc, "\x00\x00\x00\x0c\x6a\x50\x20\x20\x0d\x0a\x87\x0a");
        // jp2h superbox containing cdef box (22 bytes: 8 hdr + 2 count + 2*6 defs) -> jp2h len = 8 + 22 = 30 (0x1E)
        try jp2.appendSlice(alloc, &.{
            0x00, 0x00, 0x00, 0x1E, 'j', 'p', '2', 'h',
            0x00, 0x00, 0x00, 0x16, 'c', 'd', 'e', 'f',
            0x00, 0x02, // N=2
            0x00, 0x00, 0x00, 0x00, 0x00, 0x01, // ch 0: color
            0x00, 0x01, 0x00, 0x01, 0x00, 0x00, // ch 1: opacity (type=1)
        });
        const jp2c_len: u32 = @intCast(8 + j2k_2ch.len);
        try jp2.appendSlice(alloc, &.{
            @intCast((jp2c_len >> 24) & 0xFF),
            @intCast((jp2c_len >> 16) & 0xFF),
            @intCast((jp2c_len >> 8) & 0xFF),
            @intCast(jp2c_len & 0xFF),
            'j', 'p', '2', 'c',
        });
        try jp2.appendSlice(alloc, j2k_2ch);

        const content = "q 10 0 0 10 0 0 cm /ImGA Do Q\n";
        const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
        defer alloc.free(obj4);
        const obj5 = try std.fmt.allocPrint(
            alloc,
            "<< /Type /XObject /Subtype /Image /Width 1 /Height 1 /Filter /JPXDecode /Length {d} >>\nstream\n{s}\nendstream",
            .{ jp2.items.len, jp2.items },
        );
        defer alloc.free(obj5);
        const pdf = try buildTestPdf(alloc, &.{
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Resources << /XObject << /ImGA 5 0 R >> >> /Contents 4 0 R >>",
            obj4,
            obj5,
        });
        defer alloc.free(pdf);
        var doc = try PdfDocument.init(alloc, pdf);
        defer doc.deinit();
        var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
        defer interp.deinit();
        const cmds = try interp.interpret();
        try std.testing.expectEqual(@as(usize, 1), cmds.len);
        try std.testing.expectEqual(@as(u8, 1), cmds[0].image.components);
        try std.testing.expectEqual(@as(u8, 128), cmds[0].image.data[0]);
        try std.testing.expectEqual(@as(u8, 128), cmds[0].image.alpha_data.?[0]);
    }

    // 4. Indirect /Width & /Height refs, bogus /Width > maxInt(u32) on valid JPX, and JPX /ImageMask true
    {
        const jpx_1ch = try buildMinimalJ2kTestCodestream(alloc, 1, 1, 1, 7); // pixel 128 (>= 128 => bit 1)
        defer alloc.free(jpx_1ch);
        const content = "q 10 0 0 10 0 0 cm /ImRef Do /ImHugeW Do /ImMaskJpx Do Q\n";
        const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
        defer alloc.free(obj4);
        const obj5 = "<< /Type /XObject /Subtype /Image /Width 8 0 R /Height 9 0 R /ColorSpace /DeviceGray /BitsPerComponent 8 /Length 1 >>\nstream\n\x42\nendstream";
        const obj6 = try std.fmt.allocPrint(
            alloc,
            "<< /Type /XObject /Subtype /Image /Width 5000000000 /Height 5000000000 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /JPXDecode /Length {d} >>\nstream\n{s}\nendstream",
            .{ jpx_1ch.len, jpx_1ch },
        );
        defer alloc.free(obj6);
        const obj7 = try std.fmt.allocPrint(
            alloc,
            "<< /Type /XObject /Subtype /Image /Width 1 /Height 1 /ImageMask true /Decode [1 0] /Filter /JPXDecode /Length {d} >>\nstream\n{s}\nendstream",
            .{ jpx_1ch.len, jpx_1ch },
        );
        defer alloc.free(obj7);
        const pdf = try buildTestPdf(alloc, &.{
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Resources << /XObject << /ImRef 5 0 R /ImHugeW 6 0 R /ImMaskJpx 7 0 R >> >> /Contents 4 0 R >>",
            obj4,
            obj5,
            obj6,
            obj7,
            "1",
            "1",
        });
        defer alloc.free(pdf);
        var doc = try PdfDocument.init(alloc, pdf);
        defer doc.deinit();
        var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
        defer interp.deinit();
        const cmds = try interp.interpret();
        try std.testing.expectEqual(@as(usize, 3), cmds.len);
        try std.testing.expectEqual(@as(u8, 0x42), cmds[0].image.data[0]);
        try std.testing.expectEqual(@as(u32, 1), cmds[1].image.width);
        try std.testing.expectEqual(@as(u8, 128), cmds[1].image.data[0]);
        // JPX ImageMask with sample 128 (>= 128 => bit 1) + /Decode [1 0] => painted alpha 255!
        try std.testing.expectEqual(@as(u8, 255), cmds[2].image.alpha_data.?[0]);
    }

    // 5. Nested /SMask Form F1 (/ColorSpace /FormSep) -> Form F2 (/Shading /Sh1 using /FormSep):
    //    Inner Form F2's /Resources must not hide parent Form F1's /ColorSpace during shading palette evaluation!
    {
        const content = "/GSNested gs 0 0 10 10 re f\n";
        const f1_stream = "/F2 Do\n";
        const f2_stream = "/Sh1 sh\n";
        const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
        defer alloc.free(obj4);
        const obj6 = try std.fmt.allocPrint(
            alloc,
            "<< /Type /XObject /Subtype /Form /BBox [0 0 50 50] /Resources << /ColorSpace << /FormSep [/Separation /SpotRed /DeviceRGB 5 0 R] >> /XObject << /F2 7 0 R >> >> /Length {d} >>\nstream\n{s}endstream",
            .{ f1_stream.len, f1_stream },
        );
        defer alloc.free(obj6);
        const obj7 = try std.fmt.allocPrint(
            alloc,
            "<< /Type /XObject /Subtype /Form /BBox [0 0 50 50] /Resources << /Shading << /Sh1 8 0 R >> >> /Length {d} >>\nstream\n{s}endstream",
            .{ f2_stream.len, f2_stream },
        );
        defer alloc.free(obj7);
        const pdf = try buildTestPdf(alloc, &.{
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Resources << /ExtGState << /GSNested << /SMask << /S /Luminosity /G 6 0 R >> >> >> >> /Contents 4 0 R >>",
            obj4,
            // 5: tint 0 -> white (lum 255), tint 1 -> red (lum ~77)
            "<< /FunctionType 2 /Domain [0 1] /C0 [1 1 1] /C1 [1 0 0] /N 1 >>",
            obj6,
            obj7,
            // 8: Axial shading using parent Form F1's /FormSep
            "<< /ShadingType 2 /ColorSpace /FormSep /Coords [0 0 50 0] /Function << /FunctionType 2 /Domain [0 1] /C0 [0] /C1 [1] /N 1 >> >>",
        });
        defer alloc.free(pdf);
        var doc = try PdfDocument.init(alloc, pdf);
        defer doc.deinit();
        var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
        defer interp.deinit();
        const cmds = try interp.interpret();
        try std.testing.expectEqual(@as(usize, 1), cmds.len);
        const sm = cmds[0].fill.smask.?;
        try std.testing.expectEqual(@as(u8, 255), sm.palette[0]);
        try std.testing.expect(sm.palette[255] >= 75 and sm.palette[255] <= 78);
    }

    // 6. Adversarial Indexed /Decode [-1e308 1e308] (d1 - d0 overflows to +inf => 0 * inf = NaN) must not SIGABRT
    {
        const content = "q 10 0 0 10 0 0 cm /ImNanDec Do Q\n";
        const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
        defer alloc.free(obj4);
        const obj5 = "<< /Type /XObject /Subtype /Image /Width 2 /Height 1 /BitsPerComponent 8 /ColorSpace [/Indexed /DeviceRGB 1 <112233445566>] /Decode [-1e308 1e308] /Length 2 >>\nstream\n\x00\xFF\nendstream";
        const pdf = try buildTestPdf(alloc, &.{
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Resources << /XObject << /ImNanDec 5 0 R >> >> /Contents 4 0 R >>",
            obj4,
            obj5,
        });
        defer alloc.free(pdf);
        var doc = try PdfDocument.init(alloc, pdf);
        defer doc.deinit();
        var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
        defer interp.deinit();
        const cmds = try interp.interpret();
        try std.testing.expectEqual(@as(usize, 1), cmds.len);
        try std.testing.expectEqualSlices(u8, &.{ 0x11, 0x22, 0x33, 0x44, 0x55, 0x66 }, cmds[0].image.data[0..6]);
    }

    // 7. Nested regular Form XObject F1 -> F2 must inherit F1's /ColorSpace when F2 defines its own /Resources
    {
        const content = "/F1 Do\n";
        const f1_stream = "/F2 Do\n";
        const f2_stream = "/ParentCS cs 1 scn 0 0 10 10 re f\n";
        const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
        defer alloc.free(obj4);
        const obj6 = try std.fmt.allocPrint(
            alloc,
            "<< /Type /XObject /Subtype /Form /BBox [0 0 50 50] /Resources << /ColorSpace << /ParentCS [/Separation /SpotGreen /DeviceRGB 5 0 R] >> /XObject << /F2 7 0 R >> >> /Length {d} >>\nstream\n{s}endstream",
            .{ f1_stream.len, f1_stream },
        );
        defer alloc.free(obj6);
        const obj7 = try std.fmt.allocPrint(
            alloc,
            "<< /Type /XObject /Subtype /Form /BBox [0 0 50 50] /Resources << /ExtGState << >> >> /Length {d} >>\nstream\n{s}endstream",
            .{ f2_stream.len, f2_stream },
        );
        defer alloc.free(obj7);
        const pdf = try buildTestPdf(alloc, &.{
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Resources << /XObject << /F1 6 0 R >> >> /Contents 4 0 R >>",
            obj4,
            "<< /FunctionType 2 /Domain [0 1] /C0 [1 1 1] /C1 [0 1 0] /N 1 >>",
            obj6,
            obj7,
        });
        defer alloc.free(pdf);
        var doc = try PdfDocument.init(alloc, pdf);
        defer doc.deinit();
        var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
        defer interp.deinit();
        const cmds = try interp.interpret();
        try std.testing.expectEqual(@as(usize, 1), cmds.len);
        try std.testing.expectEqual(@as(u8, 0), cmds[0].fill.color.r);
        try std.testing.expectEqual(@as(u8, 255), cmds[0].fill.color.g);
        try std.testing.expectEqual(@as(u8, 0), cmds[0].fill.color.b);
    }

    // 8. Truncated inline image followed by a second valid inline image must NOT swallow the second image
    {
        const content = "q 10 0 0 10 0 0 cm BI /W 10 /H 10 /CS /G /BPC 8 ID \x11\x22 EI BI /W 1 /H 1 /CS /G /BPC 8 ID \x77 EI Q\n";
        const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
        defer alloc.free(obj4);
        const pdf = try buildTestPdf(alloc, &.{
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Contents 4 0 R >>",
            obj4,
        });
        defer alloc.free(pdf);
        var doc = try PdfDocument.init(alloc, pdf);
        defer doc.deinit();
        var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
        defer interp.deinit();
        const cmds = try interp.interpret();
        try std.testing.expectEqual(@as(usize, 2), cmds.len);
        try std.testing.expectEqual(@as(u8, 0x77), cmds[1].image.data[0]);
    }

    // 9. Dangling indirect refs (/XObject, /ExtGState, /Shading, /Shading /Function) and corrupt /Indexed Flate palette
    //    must skip only the broken resource instead of aborting the entire page's valid draw commands!
    {
        const content = "/ImBad Do /GSBad gs /ShMissing sh /ShBadFn sh /IdxBad cs 0 scn 1 0 0 rg 0 0 10 10 re f\n";
        const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
        defer alloc.free(obj4);
        const pdf = try buildTestPdf(alloc, &.{
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Resources << " ++
                "/XObject << /ImBad 999 0 R >> " ++
                "/ExtGState << /GSBad 999 0 R >> " ++
                "/Shading << /ShMissing 999 0 R /ShBadFn 5 0 R >> " ++
                "/ColorSpace << /IdxBad [/Indexed /DeviceRGB 1 6 0 R] >> " ++
                ">> /Contents 4 0 R >>",
            obj4,
            "<< /ShadingType 2 /ColorSpace /DeviceRGB /Coords [0 0 50 0] /Function 999 0 R >>",
            "<< /Filter /FlateDecode /Length 6 >>\nstream\nBADZLB\nendstream",
        });
        defer alloc.free(pdf);
        var doc = try PdfDocument.init(alloc, pdf);
        defer doc.deinit();
        var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
        defer interp.deinit();
        const cmds = try interp.interpret();
        try std.testing.expectEqual(@as(usize, 1), cmds.len);
        try std.testing.expectEqual(@as(u8, 255), cmds[0].fill.color.r);
    }

    // 10. Binary control bytes \x01EI\x05 inside a compressed inline FlateDecode stream must NOT falsely trigger EI
    {
        // Stored zlib block for 4 bytes [\x01, 'E', 'I', \x05]: Adler32 = 0x016E0095
        const stored_zlib = [_]u8{
            0x78, 0x01,
            0x01, 0x04, 0x00, 0xFB, 0xFF,
            0x01, 'E',  'I',  0x05,
            0x01, 0x6E, 0x00, 0x95,
        };
        const content = try std.fmt.allocPrint(
            alloc,
            "q 10 0 0 10 0 0 cm BI /W 4 /H 1 /CS /G /BPC 8 /F /Fl ID {s} EI Q\n",
            .{&stored_zlib},
        );
        defer alloc.free(content);
        const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
        defer alloc.free(obj4);
        const pdf = try buildTestPdf(alloc, &.{
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Contents 4 0 R >>",
            obj4,
        });
        defer alloc.free(pdf);
        var doc = try PdfDocument.init(alloc, pdf);
        defer doc.deinit();
        var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
        defer interp.deinit();
        const cmds = try interp.interpret();
        try std.testing.expectEqual(@as(usize, 1), cmds.len);
        try std.testing.expectEqualSlices(u8, &.{ 0x01, 'E', 'I', 0x05 }, cmds[0].image.data[0..4]);
    }

    // 11. 16-bit Indexed image with omitted /Decode must decode 16-bit big-endian indices (0x0000, 0x0001), not high byte 0x00
    {
        const content = "q 10 0 0 10 0 0 cm /ImIdx16 Do Q\n";
        const obj4 = try std.fmt.allocPrint(alloc, "<< /Length {d} >>\nstream\n{s}endstream", .{ content.len, content });
        defer alloc.free(obj4);
        const obj5 = "<< /Type /XObject /Subtype /Image /Width 2 /Height 1 /BitsPerComponent 16 /ColorSpace [/Indexed /DeviceRGB 1 <000000FF0000>] /Length 4 >>\nstream\n\x00\x00\x00\x01\nendstream";
        const pdf = try buildTestPdf(alloc, &.{
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Resources << /XObject << /ImIdx16 5 0 R >> >> /Contents 4 0 R >>",
            obj4,
            obj5,
        });
        defer alloc.free(pdf);
        var doc = try PdfDocument.init(alloc, pdf);
        defer doc.deinit();
        var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
        defer interp.deinit();
        const cmds = try interp.interpret();
        try std.testing.expectEqual(@as(usize, 1), cmds.len);
        try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 255, 0, 0 }, cmds[0].image.data[0..6]);
    }

    // 12. Exponential Form XObject DAG (4^16 calls) must be capped by invocation budget instead of hanging
    {
        var objs: std.ArrayList([]const u8) = .empty;
        defer objs.deinit(alloc);
        var owned_objs: std.ArrayList([]u8) = .empty;
        defer {
            for (owned_objs.items) |o| alloc.free(o);
            owned_objs.deinit(alloc);
        }
        try objs.append(alloc, "<< /Type /Catalog /Pages 2 0 R >>");
        try objs.append(alloc, "<< /Type /Pages /Kids [3 0 R] /Count 1 >>");
        try objs.append(alloc, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Resources << /XObject << /F1 5 0 R >> >> /Contents 4 0 R >>");
        try objs.append(alloc, "<< /Length 28 >>\nstream\n/F1 Do /F1 Do /F1 Do /F1 Do\nendstream");
        for (1..16) |k| {
            const body = try std.fmt.allocPrint(alloc, "/F{d} Do /F{d} Do /F{d} Do /F{d} Do\n", .{ k + 1, k + 1, k + 1, k + 1 });
            defer alloc.free(body);
            const obj_str = try std.fmt.allocPrint(
                alloc,
                "<< /Type /XObject /Subtype /Form /BBox [0 0 50 50] /Resources << /XObject << /F{d} {d} 0 R >> >> /Length {d} >>\nstream\n{s}endstream",
                .{ k + 1, 5 + k, body.len, body },
            );
            try owned_objs.append(alloc, obj_str);
            try objs.append(alloc, obj_str);
        }
        try objs.append(alloc, "<< /Type /XObject /Subtype /Form /BBox [0 0 50 50] /Length 13 >>\nstream\n0 0 1 1 re f\nendstream");

        const pdf = try buildTestPdf(alloc, objs.items);
        defer alloc.free(pdf);
        var doc = try PdfDocument.init(alloc, pdf);
        defer doc.deinit();
        var interp = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
        defer interp.deinit();
        const cmds = try interp.interpret();
        try std.testing.expect(cmds.len > 0 and cmds.len <= 4096);
    }
}

