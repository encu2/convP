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
const jpeg = @import("../image/jpeg.zig");
const jpx = @import("../image/jpx.zig");

pub const SoftMask = geom.SoftMask;

pub const GraphicsState = struct {
    ctm: Matrix,
    stroke_color: Color = Color.black,
    fill_color: Color = Color.black,
    line_width: f64 = 1.0,
    line_cap: LineCap = .butt,
    line_join: LineJoin = .miter,
    miter_limit: f64 = 10.0,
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
    clip_box: ?BoundingBox = null,
    clips: []const raster.ClipPath = &.{},
    clip_rule: raster.FillRule = .non_zero,
    smask: ?SoftMask = null,

    pub fn effectiveFillColor(self: GraphicsState) Color {
        var c = self.fill_color;
        if (self.group_alpha < 255) {
            c.a = @truncate((@as(u32, c.a) * @as(u32, self.group_alpha) + 128) >> 8);
        }
        return c;
    }

    pub fn effectiveStrokeColor(self: GraphicsState) Color {
        var c = self.stroke_color;
        if (self.group_alpha < 255) {
            c.a = @truncate((@as(u32, c.a) * @as(u32, self.group_alpha) + 128) >> 8);
        }
        return c;
    }

    pub fn effectiveSoftMask(self: GraphicsState) ?SoftMask {
        return self.smask orelse self.group_smask;
    }
};

pub const LoadedFont = struct {
    name: []const u8,
    font: TrueTypeFont,
    is_cid: bool = false,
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
    current_point: Point = Point.init(0, 0),
    subpath_start: Point = Point.init(0, 0),

    commands: std.ArrayList(DrawCommand),
    loaded_fonts: std.ArrayList(LoadedFont),
    active_resources: ?Dict = null,
    form_depth: u32 = 0,
    curve_tol_sq: f64,
    scratch_edges: std.ArrayList(Edge),
    scratch_dev_segments: std.ArrayList(Segment),
    scratch_stroke_polys: std.ArrayList(Segment),
    allocator: std.mem.Allocator,

    pub fn init(
        allocator: std.mem.Allocator,
        doc: *PdfDocument,
        page: Page,
        dpi: u32,
    ) !Interpreter {
        const scale = @as(f64, @floatFromInt(dpi)) / 72.0;
        const p_width: u32 = @max(1, @as(u32, @intFromFloat(std.math.round(page.crop_box.width() * scale))));
        const p_height: u32 = @max(1, @as(u32, @intFromFloat(std.math.round(page.crop_box.height() * scale))));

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
            .commands = .empty,
            .loaded_fonts = .empty,
            .active_resources = page.resources,
            .form_depth = 0,
            .curve_tol_sq = curve_tol_sq,
            .scratch_edges = .empty,
            .scratch_dev_segments = .empty,
            .scratch_stroke_polys = .empty,
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *Interpreter) void {
        self.state_stack.deinit(self.allocator);
        self.current_path.deinit(self.allocator);
        self.loaded_fonts.deinit(self.allocator);
        self.commands.deinit(self.allocator);
        self.scratch_edges.deinit(self.allocator);
        self.scratch_dev_segments.deinit(self.allocator);
        self.scratch_stroke_polys.deinit(self.allocator);
        self.arena.deinit();
    }

    pub fn interpret(self: *Interpreter) ![]const DrawCommand {
        try self.interpretContentStream(self.page.contents_data);
        return self.commands.items;
    }

    pub fn interpretContentStream(self: *Interpreter, content_bytes: []const u8) anyerror!void {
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
                    if (self.state_stack.items.len > 0) {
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
                        self.state.line_width = arg_stack.pop().?.real_val;
                    }
                } else if (std.mem.eql(u8, op, "J")) {
                    if (arg_stack.items.len >= 1) {
                        const cap_val = arg_stack.pop().?.int_val;
                        self.state.line_cap = @enumFromInt(@as(u8, @truncate(@as(u64, @intCast(cap_val)))) % 3);
                    }
                } else if (std.mem.eql(u8, op, "j")) {
                    if (arg_stack.items.len >= 1) {
                        const join_val = arg_stack.pop().?.int_val;
                        self.state.line_join = @enumFromInt(@as(u8, @truncate(@as(u64, @intCast(join_val)))) % 3);
                    }
                } else if (std.mem.eql(u8, op, "M")) {
                    if (arg_stack.items.len >= 1) {
                        self.state.miter_limit = arg_stack.pop().?.real_val;
                    }
                } else if (std.mem.eql(u8, op, "rg")) {
                    if (arg_stack.items.len >= 3) {
                        const b = arg_stack.pop().?.real_val;
                        const g = arg_stack.pop().?.real_val;
                        const r = arg_stack.pop().?.real_val;
                        self.state.fill_color = Color.fromRgbFloat(r, g, b);
                        self.state.fill_color.a = self.state.ca;
                    }
                } else if (std.mem.eql(u8, op, "RG")) {
                    if (arg_stack.items.len >= 3) {
                        const b = arg_stack.pop().?.real_val;
                        const g = arg_stack.pop().?.real_val;
                        const r = arg_stack.pop().?.real_val;
                        self.state.stroke_color = Color.fromRgbFloat(r, g, b);
                        self.state.stroke_color.a = self.state.CA;
                    }
                } else if (std.mem.eql(u8, op, "g")) {
                    if (arg_stack.items.len >= 1) {
                        const v = arg_stack.pop().?.real_val;
                        self.state.fill_color = Color.fromRgbFloat(v, v, v);
                        self.state.fill_color.a = self.state.ca;
                    }
                } else if (std.mem.eql(u8, op, "G")) {
                    if (arg_stack.items.len >= 1) {
                        const v = arg_stack.pop().?.real_val;
                        self.state.stroke_color = Color.fromRgbFloat(v, v, v);
                        self.state.stroke_color.a = self.state.CA;
                    }
                } else if (std.mem.eql(u8, op, "k")) {
                    if (arg_stack.items.len >= 4) {
                        const k = arg_stack.pop().?.real_val;
                        const y = arg_stack.pop().?.real_val;
                        const m = arg_stack.pop().?.real_val;
                        const c = arg_stack.pop().?.real_val;
                        self.state.fill_color = Color.fromCmykFloat(c, m, y, k);
                        self.state.fill_color.a = self.state.ca;
                    }
                } else if (std.mem.eql(u8, op, "K")) {
                    if (arg_stack.items.len >= 4) {
                        const k = arg_stack.pop().?.real_val;
                        const y = arg_stack.pop().?.real_val;
                        const m = arg_stack.pop().?.real_val;
                        const c = arg_stack.pop().?.real_val;
                        self.state.stroke_color = Color.fromCmykFloat(c, m, y, k);
                        self.state.stroke_color.a = self.state.CA;
                    }
                } else if (std.mem.eql(u8, op, "m")) {
                    if (arg_stack.items.len >= 2) {
                        const y = arg_stack.pop().?.real_val;
                        const x = arg_stack.pop().?.real_val;
                        self.current_point = Point.init(x, y);
                        self.subpath_start = self.current_point;
                    }
                } else if (std.mem.eql(u8, op, "l")) {
                    if (arg_stack.items.len >= 2) {
                        const y = arg_stack.pop().?.real_val;
                        const x = arg_stack.pop().?.real_val;
                        const next_p = Point.init(x, y);
                        try self.current_path.append(self.allocator, Segment.init(self.current_point, next_p));
                        self.current_point = next_p;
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
                        self.current_point = p3;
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
                        self.current_point = p3;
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
                        self.current_point = p3;
                    }
                } else if (std.mem.eql(u8, op, "h")) {
                    try self.current_path.append(self.allocator, Segment.init(self.current_point, self.subpath_start));
                    self.current_point = self.subpath_start;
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
                    }
                } else if (std.mem.eql(u8, op, "f") or std.mem.eql(u8, op, "F")) {
                    try self.paintPath(.non_zero);
                } else if (std.mem.eql(u8, op, "f*")) {
                    try self.paintPath(.even_odd);
                } else if (std.mem.eql(u8, op, "S")) {
                    try self.strokeCurrentPath();
                } else if (std.mem.eql(u8, op, "s")) {
                    try self.current_path.append(self.allocator, Segment.init(self.current_point, self.subpath_start));
                    self.current_point = self.subpath_start;
                    try self.strokeCurrentPath();
                } else if (std.mem.eql(u8, op, "B")) {
                    try self.paintPath(.non_zero);
                    try self.strokeCurrentPath();
                } else if (std.mem.eql(u8, op, "B*")) {
                    try self.paintPath(.even_odd);
                    try self.strokeCurrentPath();
                } else if (std.mem.eql(u8, op, "b")) {
                    try self.current_path.append(self.allocator, Segment.init(self.current_point, self.subpath_start));
                    try self.paintPath(.non_zero);
                    try self.strokeCurrentPath();
                } else if (std.mem.eql(u8, op, "W") or std.mem.eql(u8, op, "W*")) {
                    const rule: raster.FillRule = if (std.mem.eql(u8, op, "W*")) .even_odd else .non_zero;
                    self.state.clip_rule = rule;
                    if (self.current_path.items.len > 0) {
                        var pbox = BoundingBox{};
                        self.scratch_edges.clearRetainingCapacity();
                        for (self.current_path.items) |seg| {
                            const p0_dev = self.state.ctm.transformPoint(seg.p0);
                            const p1_dev = self.state.ctm.transformPoint(seg.p1);
                            pbox.includePoint(p0_dev);
                            pbox.includePoint(p1_dev);
                            if (Edge.init(p0_dev, p1_dev)) |e| {
                                try self.scratch_edges.append(self.allocator, e);
                            }
                        }
                        if (self.scratch_edges.items.len > 0) {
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
                    }
                } else if (std.mem.eql(u8, op, "n")) {
                    self.current_path.clearRetainingCapacity();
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
                        self.state.word_spacing = arg_stack.pop().?.real_val;
                    }
                } else if (std.mem.eql(u8, op, "Tj")) {
                    if (arg_stack.items.len >= 1) {
                        const str_tok = arg_stack.pop().?;
                        try self.renderString(str_tok.slice);
                    }
                } else if (std.mem.eql(u8, op, "TJ")) {
                    for (arg_stack.items) |item_tok| {
                        switch (item_tok.token_type) {
                            .string => try self.renderString(item_tok.slice),
                            .integer, .real => {
                                const adj = -item_tok.real_val / 1000.0 * self.state.font_size;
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

    fn paintPath(self: *Interpreter, rule: raster.FillRule) !void {
        if (self.current_path.items.len == 0) return;
        defer self.current_path.clearRetainingCapacity();

        self.scratch_edges.clearRetainingCapacity();
        var bbox = BoundingBox{};

        for (self.current_path.items) |seg| {
            const p0_dev = self.state.ctm.transformPoint(seg.p0);
            const p1_dev = self.state.ctm.transformPoint(seg.p1);

            bbox.includePoint(p0_dev);
            bbox.includePoint(p1_dev);

            if (Edge.init(p0_dev, p1_dev)) |e| {
                try self.scratch_edges.append(self.allocator, e);
            }
        }

        if (self.scratch_edges.items.len > 0) {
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
                        .color = self.state.effectiveFillColor(),
                        .rule = rule,
                        .bbox = final_bbox,
                        .clips = self.state.clips,
                    },
                });
            }
        }
    }

    fn strokeCurrentPath(self: *Interpreter) !void {
        if (self.current_path.items.len == 0) return;
        defer self.current_path.clearRetainingCapacity();

        // 1. Transform path segments to device coordinates first
        self.scratch_dev_segments.clearRetainingCapacity();
        for (self.current_path.items) |seg| {
            const p0_dev = self.state.ctm.transformPoint(seg.p0);
            const p1_dev = self.state.ctm.transformPoint(seg.p1);
            try self.scratch_dev_segments.append(self.allocator, Segment.init(p0_dev, p1_dev));
        }

        // 2. Compute effective device stroke width (scaled once by CTM)
        const ctm = self.state.ctm;
        const det = @abs(ctm.a * ctm.d - ctm.b * ctm.c);
        const scale_factor = if (det > 1e-12) @sqrt(det) else self.scale;
        const dev_line_width = @max(1.0, self.state.line_width * scale_factor);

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
        var bbox = BoundingBox{};

        // 3. Polygons from strokeSegments are already in device space
        for (self.scratch_stroke_polys.items) |seg| {
            bbox.includePoint(seg.p0);
            bbox.includePoint(seg.p1);

            if (Edge.init(seg.p0, seg.p1)) |e| {
                try self.scratch_edges.append(self.allocator, e);
            }
        }

        if (self.scratch_edges.items.len > 0) {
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
                        .color = self.state.effectiveStrokeColor(),
                        .rule = .non_zero,
                        .bbox = final_bbox,
                        .clips = self.state.clips,
                    },
                });
            }
        }
    }

    pub fn getOrLoadFont(self: *Interpreter, font_name: []const u8) ?*const LoadedFont {
        const clean_name = if (std.mem.startsWith(u8, font_name, "/")) font_name[1..] else font_name;

        for (self.loaded_fonts.items) |*entry| {
            if (std.mem.eql(u8, entry.name, clean_name)) {
                return entry;
            }
        }

        const res = self.page.resources orelse return null;
        const fonts_dict = res.getDict("Font") orelse return null;
        const font_obj = fonts_dict.get(clean_name) orelse return null;
        const resolved = self.doc.resolveObject(font_obj) catch return null;

        if (resolved == .dict) {
            const fdict = resolved.dict;
            const subtype = fdict.getName("Subtype") orelse "";
            const encoding = fdict.getName("Encoding") orelse "";
            var is_cid = std.mem.eql(u8, subtype, "Type0") or std.mem.startsWith(u8, encoding, "Identity");

            // 1. Check DescendantFonts for Type0 / CID fonts
            if (fdict.get("DescendantFonts")) |df_obj| {
                if (self.doc.resolveObject(df_obj) catch null) |df_res| {
                    var target_dict: ?Dict = null;
                    if (df_res == .array and df_res.array.len > 0) {
                        if (self.doc.resolveObject(df_res.array[0]) catch null) |first_df| {
                            if (first_df == .dict) target_dict = first_df.dict;
                        }
                    } else if (df_res == .dict) {
                        target_dict = df_res.dict;
                    }

                    if (target_dict) |desc_dict| {
                        is_cid = true;
                        if (desc_dict.get("FontDescriptor")) |fd_obj| {
                            if (self.doc.resolveObject(fd_obj) catch null) |fd_res| {
                                if (fd_res == .dict) {
                                    if (fd_res.dict.get("FontFile2")) |ff2_obj| {
                                        if (self.doc.resolveObject(ff2_obj) catch null) |ff2_res| {
                                            if (ff2_res == .stream) {
                                                if (self.doc.decompressStream(ff2_res.stream) catch null) |font_data| {
                                                    if (TrueTypeFont.init(font_data)) |ttf| {
                                                        self.loaded_fonts.append(self.allocator, .{
                                                            .name = clean_name,
                                                            .font = ttf,
                                                            .is_cid = is_cid,
                                                        }) catch return null;
                                                        return &self.loaded_fonts.items[self.loaded_fonts.items.len - 1];
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // 2. Direct FontDescriptor on font dictionary
            if (fdict.get("FontDescriptor")) |fdesc_obj| {
                if (self.doc.resolveObject(fdesc_obj) catch null) |fdesc_res| {
                    if (fdesc_res == .dict) {
                        if (fdesc_res.dict.get("FontFile2")) |ff2_obj| {
                            if (self.doc.resolveObject(ff2_obj) catch null) |ff2_res| {
                                if (ff2_res == .stream) {
                                    if (self.doc.decompressStream(ff2_res.stream) catch null) |font_data| {
                                        if (TrueTypeFont.init(font_data)) |ttf| {
                                            self.loaded_fonts.append(self.allocator, .{
                                                .name = clean_name,
                                                .font = ttf,
                                                .is_cid = is_cid,
                                            }) catch return null;
                                            return &self.loaded_fonts.items[self.loaded_fonts.items.len - 1];
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        return null;
    }

    fn renderString(self: *Interpreter, text: []const u8) !void {
        const maybe_loaded = self.getOrLoadFont(self.state.font_name);

        if (maybe_loaded) |loaded| {
            if (loaded.is_cid) {
                // Type0 / 2-byte Identity CID string
                const glyph_scale = self.state.font_size / loaded.font.units_per_em;
                var i: usize = 0;
                while (i + 1 < text.len) : (i += 2) {
                    const cid = (@as(u16, text[i]) << 8) | text[i + 1];
                    const outline = loaded.font.getGlyphForIndex(cid, self.allocator) catch standard_glyphs.GlyphOutline{
                        .advance = loaded.font.units_per_em * 0.6,
                        .segments = &.{},
                    };
                    defer self.allocator.free(outline.segments);

                    try self.drawGlyphOutline(outline, glyph_scale);

                    const adv = outline.advance * glyph_scale + self.state.char_spacing;
                    const advance_trans = Matrix.initTranslate(adv, 0.0);
                    self.state.text_matrix = advance_trans.multiply(self.state.text_matrix);
                }
                return;
            }
        }

        // Standard 1-byte character string
        for (text) |ch| {
            const font_upem: f64 = if (maybe_loaded) |l| l.font.units_per_em else 1000.0;
            const glyph_scale = self.state.font_size / font_upem;

            const outline = if (maybe_loaded) |l|
                l.font.getGlyphForChar(ch, self.allocator) catch try standard_glyphs.StandardFont.getGlyph(ch, self.allocator)
            else
                try standard_glyphs.StandardFont.getGlyph(ch, self.allocator);
            defer self.allocator.free(outline.segments);

            try self.drawGlyphOutline(outline, glyph_scale);

            // Advance text matrix
            const adv = outline.advance * glyph_scale + self.state.char_spacing + (if (ch == ' ') self.state.word_spacing else 0.0);
            const advance_trans = Matrix.initTranslate(adv, 0.0);
            self.state.text_matrix = advance_trans.multiply(self.state.text_matrix);
        }
    }

    fn drawGlyphOutline(self: *Interpreter, outline: standard_glyphs.GlyphOutline, glyph_scale: f64) !void {
        if (outline.segments.len == 0) return;

        self.scratch_edges.clearRetainingCapacity();
        var bbox = BoundingBox{};

        const glyph_matrix = self.state.text_matrix.multiply(self.state.ctm);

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

        if (self.scratch_edges.items.len > 0) {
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
                        .color = self.state.effectiveFillColor(),
                        .rule = .non_zero,
                        .bbox = final_bbox,
                        .clips = self.state.clips,
                    },
                });
            }
        }
    }


    pub const ResolvedColorSpace = union(enum) {
        gray,
        rgb,
        cmyk,
        indexed: struct {
            base_comps: u8,
            hival: u32,
            palette: []const u8,
        },
    };

    fn resolveColorSpace(self: *Interpreter, cs_obj: ?Object) anyerror!ResolvedColorSpace {
        if (cs_obj == null) return .rgb;

        return switch (cs_obj.?) {
            .name => |name| {
                if (std.mem.eql(u8, name, "DeviceRGB") or std.mem.eql(u8, name, "RGB")) {
                    return .rgb;
                } else if (std.mem.eql(u8, name, "DeviceGray") or std.mem.eql(u8, name, "G")) {
                    return .gray;
                } else if (std.mem.eql(u8, name, "DeviceCMYK") or std.mem.eql(u8, name, "CMYK")) {
                    return .cmyk;
                } else {
                    // Check active Resources -> ColorSpace, then page Resources
                    if (self.active_resources) |res| {
                        if (self.doc.resolveDictEntry(res, "ColorSpace") catch null) |cs_dict| {
                            if (cs_dict.get(name)) |res_cs| {
                                return try self.resolveColorSpace(res_cs);
                            }
                        }
                    }
                    if (self.page.resources) |res| {
                        if (self.doc.resolveDictEntry(res, "ColorSpace") catch null) |cs_dict| {
                            if (cs_dict.get(name)) |res_cs| {
                                return try self.resolveColorSpace(res_cs);
                            }
                        }
                    }
                    return .rgb;
                }
            },
            .ref => |r| {
                const resolved = try self.doc.getObjectById(r.id);
                return try self.resolveColorSpace(resolved);
            },
            .array => |arr| {
                if (arr.len == 0) return .rgb;
                const tag_obj = try self.doc.resolveObject(arr[0]);
                const tag = switch (tag_obj) {
                    .name => |n| n,
                    else => return .rgb,
                };

                if (std.mem.eql(u8, tag, "Indexed") or std.mem.eql(u8, tag, "I")) {
                    if (arr.len < 4) return .rgb;
                    const base_obj = try self.doc.resolveObject(arr[1]);
                    const base_cs = try self.resolveColorSpace(base_obj);
                    const hival_int = (try self.doc.resolveObject(arr[2])).asInt() orelse 255;
                    const hival: u32 = @intCast(std.math.clamp(hival_int, 0, 255));

                    const base_comps: u8 = switch (base_cs) {
                        .gray => 1,
                        .rgb => 3,
                        .cmyk => 4,
                        .indexed => |idx_info| idx_info.base_comps,
                    };

                    const lookup_obj = try self.doc.resolveObject(arr[3]);
                    var palette_data: []const u8 = &.{};
                    switch (lookup_obj) {
                        .string => |s| palette_data = s,
                        .stream => |stm| {
                            palette_data = try self.doc.decompressStream(stm);
                        },
                        else => {},
                    }

                    return ResolvedColorSpace{
                        .indexed = .{
                            .base_comps = base_comps,
                            .hival = hival,
                            .palette = palette_data,
                        },
                    };
                } else if (std.mem.eql(u8, tag, "ICCBased")) {
                    if (arr.len >= 2) {
                        const icc_stream_obj = try self.doc.resolveObject(arr[1]);
                        if (icc_stream_obj == .stream) {
                            const n = icc_stream_obj.stream.dict.getInt("N") orelse 3;
                            if (n == 1) return .gray;
                            if (n == 4) return .cmyk;
                            return .rgb;
                        }
                    }
                    return .rgb;
                } else if (std.mem.eql(u8, tag, "Separation")) {
                    if (arr.len >= 3) {
                        const alt_obj = try self.doc.resolveObject(arr[2]);
                        return try self.resolveColorSpace(alt_obj);
                    }
                    return .gray;
                } else if (std.mem.eql(u8, tag, "DeviceN")) {
                    if (arr.len >= 3) {
                        const alt_obj = try self.doc.resolveObject(arr[2]);
                        return try self.resolveColorSpace(alt_obj);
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

    fn renderInlineImage(self: *Interpreter, lexer: *Lexer) !void {
        const arena_alloc = self.arena.allocator();
        var entries: std.ArrayListUnmanaged(types.DictEntry) = .{};

        // 1. Read key-value pairs until "ID"
        while (true) {
            lexer.skipWhitespaceAndComments();
            if (lexer.cursor >= lexer.buffer.len) return;

            const tok = try lexer.nextToken(arena_alloc);
            if (tok.token_type == .eof) return;
            if (tok.token_type == .keyword and std.mem.eql(u8, tok.slice, "ID")) break;

            const key = tok.slice;
            const val_obj = try self.doc.parseObjectAt(lexer);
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
        const w_val = inline_dict.getInt("Width") orelse inline_dict.getInt("W");
        const h_val = inline_dict.getInt("Height") orelse inline_dict.getInt("H");
        const bpc_val = inline_dict.getInt("BitsPerComponent") orelse (inline_dict.getInt("BPC") orelse 8);
        const has_filter = inline_dict.get("Filter") != null or inline_dict.get("F") != null;

        var expected_len: ?usize = null;
        if (!has_filter and w_val != null and h_val != null) {
            var c_count: usize = 3;
            if (inline_dict.get("ColorSpace") orelse inline_dict.get("CS")) |cs_val| {
                if (cs_val == .name) {
                    if (std.mem.eql(u8, cs_val.name, "G") or std.mem.eql(u8, cs_val.name, "DeviceGray")) c_count = 1
                    else if (std.mem.eql(u8, cs_val.name, "CMYK") or std.mem.eql(u8, cs_val.name, "DeviceCMYK")) c_count = 4;
                }
            } else if (inline_dict.get("ImageMask") != null or inline_dict.get("IM") != null) {
                c_count = 1;
            }
            const b_per_row = (@as(usize, @intCast(w_val.?)) * c_count * @as(usize, @intCast(bpc_val)) + 7) / 8;
            expected_len = @as(usize, @intCast(h_val.?)) * b_per_row;
        }

        // 3. Scan for "EI"
        const data_start = lexer.cursor;
        var data_end = data_start;

        if (expected_len) |exp| {
            if (data_start + exp <= lexer.buffer.len) {
                data_end = data_start + exp;
                lexer.cursor = data_end;
                while (lexer.cursor + 2 <= lexer.buffer.len) {
                    if (lexer.buffer[lexer.cursor] == 'E' and lexer.buffer[lexer.cursor + 1] == 'I') {
                        lexer.cursor += 2;
                        break;
                    }
                    lexer.cursor += 1;
                }
            }
        } else {
            while (lexer.cursor + 2 <= lexer.buffer.len) {
                if (lexer.buffer[lexer.cursor] == 'E' and lexer.buffer[lexer.cursor + 1] == 'I') {
                    const prev_ws = (lexer.cursor == data_start) or (lexer.buffer[lexer.cursor - 1] <= ' ');
                    const next_del = (lexer.cursor + 2 >= lexer.buffer.len) or (lexer.buffer[lexer.cursor + 2] <= ' ') or lexer_mod.isDelimiter(lexer.buffer[lexer.cursor + 2]);
                    if (prev_ws and next_del) {
                        data_end = lexer.cursor;
                        while (data_end > data_start and (lexer.buffer[data_end - 1] == ' ' or lexer.buffer[data_end - 1] == '\r' or lexer.buffer[data_end - 1] == '\n' or lexer.buffer[data_end - 1] == '\t')) {
                            data_end -= 1;
                        }
                        lexer.cursor += 2; // consume "EI"
                        break;
                    }
                }
                lexer.cursor += 1;
            }
        }

        const inline_data = lexer.buffer[data_start..data_end];
        try self.renderImageStream(types.Stream{ .dict = inline_dict, .data = inline_data });
    }

    fn renderImageStream(self: *Interpreter, stm: types.Stream) !void {
        const arena_alloc = self.arena.allocator();

        var w: u32 = @as(u32, @intCast(@max(1, stm.dict.getInt("Width") orelse (stm.dict.getInt("W") orelse 1))));
        var h: u32 = @as(u32, @intCast(@max(1, stm.dict.getInt("Height") orelse (stm.dict.getInt("H") orelse 1))));
        const bpc: u32 = @as(u32, @intCast(stm.dict.getInt("BitsPerComponent") orelse (stm.dict.getInt("BPC") orelse 8)));

        const is_mask = (stm.dict.get("ImageMask") != null and (stm.dict.get("ImageMask").?.bool == true)) or
            (stm.dict.get("IM") != null and (stm.dict.get("IM").?.bool == true));

        // 1. Resolve ColorSpace
        const cs_obj = stm.dict.get("ColorSpace") orelse stm.dict.get("CS");
        const resolved_cs = if (is_mask) ResolvedColorSpace.gray else try self.resolveColorSpace(cs_obj);

        // 2. Decompress stream data
        var decomp = try self.doc.decompressStream(stm);

        // Check if JPX header provides dimensions
        if (jpx.parseJpxHeader(stm.data)) |jhdr| {
            if (w <= 1 or h <= 1) {
                w = jhdr.width;
                h = jhdr.height;
            }
        }

        const total_pixels = @as(usize, w) * @as(usize, h);

        // Check if stream was DCTDecode: decomp.len is already w * h or w * h * 3 or w * h * 4
        const is_dct = blk: {
            if (stm.dict.get("Filter") orelse stm.dict.get("F")) |fobj| {
                const rf = self.doc.resolveObject(fobj) catch null;
                if (rf) |r| {
                    if (r == .name and (std.mem.eql(u8, r.name, "DCTDecode") or std.mem.eql(u8, r.name, "DCT"))) break :blk true;
                    if (r == .array) {
                        for (r.array) |item| {
                            const r_item = self.doc.resolveObject(item) catch item;
                            if (r_item == .name and (std.mem.eql(u8, r_item.name, "DCTDecode") or std.mem.eql(u8, r_item.name, "DCT"))) break :blk true;
                        }
                    }
                }
            }
            break :blk false;
        };

        var final_data: []const u8 = undefined;
        var final_comps: u8 = 3;

        if (is_mask) {
            // 1-bit ImageMask stencil
            const row_stride = (w + 7) / 8;
            const rgb_buf = try arena_alloc.alloc(u8, total_pixels * 3);
            const alpha_buf = try arena_alloc.alloc(u8, total_pixels);

            var invert = false;
            if (stm.dict.getArray("Decode") orelse stm.dict.getArray("D")) |d_arr| {
                if (d_arr.len >= 2 and (d_arr[0].asReal() orelse 0) > (d_arr[1].asReal() orelse 1)) {
                    invert = true;
                }
            }

            const fc = self.state.fill_color;
            for (0..h) |y| {
                const row_src = if (y * row_stride < decomp.len) decomp[y * row_stride .. @min(decomp.len, (y + 1) * row_stride)] else &.{};
                for (0..w) |x| {
                    const byte_idx = x >> 3;
                    const bit_idx = @as(u3, @truncate(7 - (x & 7)));
                    const bit = if (byte_idx < row_src.len) (row_src[byte_idx] >> bit_idx) & 1 else 0;
                    const is_painted = if (invert) (bit == 0) else (bit == 1);

                    const p = y * w + x;
                    rgb_buf[p * 3 + 0] = fc.r;
                    rgb_buf[p * 3 + 1] = fc.g;
                    rgb_buf[p * 3 + 2] = fc.b;
                    alpha_buf[p] = if (is_painted) fc.a else 0;
                }
            }

            try self.emitImageCommand(rgb_buf, w, h, 3, alpha_buf, w, h);
            return;
        } else if (is_dct) {
            if (decomp.len == total_pixels) {
                final_data = decomp;
                final_comps = 1;
            } else if (decomp.len == total_pixels * 3) {
                final_data = decomp;
                final_comps = 3;
            } else {
                final_data = decomp;
                final_comps = if (decomp.len >= total_pixels * 3) 3 else 1;
            }
        } else {
            // Raw stream: check if JPX
            const is_jpx = blk: {
                if (stm.dict.get("Filter") orelse stm.dict.get("F")) |fobj| {
                    const rf = self.doc.resolveObject(fobj) catch null;
                    if (rf) |r| {
                        if (r == .name and (std.mem.eql(u8, r.name, "JPXDecode") or std.mem.eql(u8, r.name, "JPX"))) break :blk true;
                        if (r == .array) {
                            for (r.array) |item| {
                                const r_item = self.doc.resolveObject(item) catch item;
                                if (r_item == .name and (std.mem.eql(u8, r_item.name, "JPXDecode") or std.mem.eql(u8, r_item.name, "JPX"))) break :blk true;
                            }
                        }
                    }
                }
                break :blk false;
            };

            const raw_comps: u8 = switch (resolved_cs) {
                .indexed => 1,
                .gray => 1,
                .rgb => 3,
                .cmyk => 4,
            };

            if (is_jpx and decomp.len != total_pixels * raw_comps) {
                if (decomp.len == total_pixels * 3) {
                    final_data = decomp;
                    final_comps = 3;
                } else if (decomp.len == total_pixels * 1) {
                    final_data = decomp;
                    final_comps = 1;
                } else {
                    return;
                }
            } else {
                // Unpack BPC if < 8
                const unpacked_samples = if (bpc < 8) blk: {
                    const bits_per_row = @as(usize, w) * raw_comps * bpc;
                    const row_stride = (bits_per_row + 7) / 8;
                    const up = try arena_alloc.alloc(u8, total_pixels * raw_comps);

                    const is_idx = (resolved_cs == .indexed);
                    for (0..h) |y| {
                        const row_src = if (y * row_stride < decomp.len) decomp[y * row_stride .. @min(decomp.len, (y + 1) * row_stride)] else &.{};
                        for (0..w) |x| {
                            for (0..raw_comps) |c| {
                                const bit_pos = (x * raw_comps + c) * bpc;
                                const byte_idx = bit_pos >> 3;
                                const bit_offset = @as(u3, @truncate(8 - bpc - (bit_pos & 7)));
                                const raw_sample = if (byte_idx < row_src.len) (row_src[byte_idx] >> bit_offset) & ((@as(u8, 1) << @as(u3, @truncate(bpc))) - 1) else 0;

                                const sample_val: u8 = if (is_idx)
                                    raw_sample
                                else switch (bpc) {
                                    1 => raw_sample * 255,
                                    2 => raw_sample * 85,
                                    4 => (raw_sample << 4) | raw_sample,
                                    else => raw_sample,
                                };

                                up[(y * w + x) * raw_comps + c] = sample_val;
                            }
                        }
                    }
                    break :blk up;
                } else blk: {
                    if (bpc == 16) {
                        const up = try arena_alloc.alloc(u8, total_pixels * raw_comps);
                        for (0..total_pixels * raw_comps) |k| {
                            up[k] = if (k * 2 < decomp.len) decomp[k * 2] else 0;
                        }
                        break :blk up;
                    }
                    break :blk decomp;
                };

                // Color space conversion
                switch (resolved_cs) {
                    .gray => {
                        var invert = false;
                        if (stm.dict.getArray("Decode") orelse stm.dict.getArray("D")) |d_arr| {
                            if (d_arr.len >= 2 and (d_arr[0].asReal() orelse 0) > (d_arr[1].asReal() orelse 1)) {
                                invert = true;
                            }
                        }
                        if (invert) {
                            const inv_buf = try arena_alloc.alloc(u8, total_pixels);
                            for (0..total_pixels) |k| {
                                const v = if (k < unpacked_samples.len) unpacked_samples[k] else 0;
                                inv_buf[k] = 255 - v;
                            }
                            final_data = inv_buf;
                        } else {
                            final_data = unpacked_samples;
                        }
                        final_comps = 1;
                    },
                    .rgb => {
                        final_data = unpacked_samples;
                        final_comps = 3;
                    },
                    .cmyk => {
                        const rgb_buf = try arena_alloc.alloc(u8, total_pixels * 3);
                        for (0..total_pixels) |p| {
                            const off = p * 4;
                            const c = if (off < unpacked_samples.len) unpacked_samples[off] else 0;
                            const m = if (off + 1 < unpacked_samples.len) unpacked_samples[off + 1] else 0;
                            const y_col = if (off + 2 < unpacked_samples.len) unpacked_samples[off + 2] else 0;
                            const k = if (off + 3 < unpacked_samples.len) unpacked_samples[off + 3] else 0;

                            const rgb = geom.cmykBytesToRgb(c, m, y_col, k);
                            rgb_buf[p * 3 + 0] = rgb[0];
                            rgb_buf[p * 3 + 1] = rgb[1];
                            rgb_buf[p * 3 + 2] = rgb[2];
                        }
                        final_data = rgb_buf;
                        final_comps = 3;
                    },
                    .indexed => |idx_info| {
                        const rgb_buf = try arena_alloc.alloc(u8, total_pixels * 3);
                        const pal = idx_info.palette;
                        const b_comps = idx_info.base_comps;
                        const hival = idx_info.hival;

                        for (0..total_pixels) |p| {
                            const raw_idx = if (p < unpacked_samples.len) unpacked_samples[p] else 0;
                            const cl_idx = @min(@as(usize, raw_idx), hival);
                            const pal_off = cl_idx * b_comps;

                            if (b_comps == 3) {
                                if (pal_off + 3 <= pal.len) {
                                    rgb_buf[p * 3 + 0] = pal[pal_off + 0];
                                    rgb_buf[p * 3 + 1] = pal[pal_off + 1];
                                    rgb_buf[p * 3 + 2] = pal[pal_off + 2];
                                } else {
                                    @memset(rgb_buf[p * 3 .. p * 3 + 3], 0);
                                }
                            } else if (b_comps == 4) {
                                if (pal_off + 4 <= pal.len) {
                                    const c = pal[pal_off + 0];
                                    const m = pal[pal_off + 1];
                                    const y_col = pal[pal_off + 2];
                                    const k = pal[pal_off + 3];
                                    const rgb = geom.cmykBytesToRgb(c, m, y_col, k);
                                    rgb_buf[p * 3 + 0] = rgb[0];
                                    rgb_buf[p * 3 + 1] = rgb[1];
                                    rgb_buf[p * 3 + 2] = rgb[2];
                                } else {
                                    @memset(rgb_buf[p * 3 .. p * 3 + 3], 0);
                                }
                            } else if (b_comps == 1) {
                                const g_val = if (pal_off < pal.len) pal[pal_off] else 0;
                                rgb_buf[p * 3 + 0] = g_val;
                                rgb_buf[p * 3 + 1] = g_val;
                                rgb_buf[p * 3 + 2] = g_val;
                            }
                        }
                        final_data = rgb_buf;
                        final_comps = 3;
                    },
                }
            }
        }

        // 3. Extract Soft Mask (/SMask) or Mask (/Mask)
        var alpha_data: ?[]const u8 = null;
        var alpha_w: u32 = 0;
        var alpha_h: u32 = 0;

        if (stm.dict.get("SMask")) |smask_obj| {
            const resolved_sm = self.doc.resolveObject(smask_obj) catch null;
            if (resolved_sm) |sm_obj| {
                if (sm_obj == .stream) {
                    const sm_stm = sm_obj.stream;
                    var sm_w = @as(u32, @intCast(@max(1, sm_stm.dict.getInt("Width") orelse (sm_stm.dict.getInt("W") orelse 1))));
                    var sm_h = @as(u32, @intCast(@max(1, sm_stm.dict.getInt("Height") orelse (sm_stm.dict.getInt("H") orelse 1))));
                    if (jpx.parseJpxHeader(sm_stm.data)) |jhdr| {
                        if (sm_w <= 1 or sm_h <= 1) {
                            sm_w = jhdr.width;
                            sm_h = jhdr.height;
                        }
                    }
                    const sm_bpc = @as(u32, @intCast(sm_stm.dict.getInt("BitsPerComponent") orelse (sm_stm.dict.getInt("BPC") orelse 8)));
                    const sm_decomp = self.doc.decompressStream(sm_stm) catch null;
                    if (sm_decomp) |smd| {
                        const expected_alpha_len = @as(usize, sm_w) * @as(usize, sm_h);
                        var valid_alpha: ?[]const u8 = null;

                        if (sm_bpc < 8) {
                            const row_stride = (@as(usize, sm_w) * sm_bpc + 7) / 8;
                            const abuf = try arena_alloc.alloc(u8, expected_alpha_len);
                            for (0..sm_h) |my| {
                                const rsrc = if (my * row_stride < smd.len) smd[my * row_stride .. @min(smd.len, (my + 1) * row_stride)] else &.{};
                                for (0..sm_w) |mx| {
                                    const bit_pos = mx * sm_bpc;
                                    const byte_idx = bit_pos >> 3;
                                    const bit_offset = @as(u3, @truncate(8 - sm_bpc - (bit_pos & 7)));
                                    const raw_s = if (byte_idx < rsrc.len) (rsrc[byte_idx] >> bit_offset) & ((@as(u8, 1) << @as(u3, @truncate(sm_bpc))) - 1) else 0;
                                    const sval: u8 = switch (sm_bpc) {
                                        1 => raw_s * 255,
                                        2 => raw_s * 85,
                                        4 => (raw_s << 4) | raw_s,
                                        else => raw_s,
                                    };
                                    abuf[my * sm_w + mx] = sval;
                                }
                            }
                            valid_alpha = abuf;
                        } else if (sm_bpc == 16) {
                            const abuf = try arena_alloc.alloc(u8, expected_alpha_len);
                            for (0..expected_alpha_len) |k| {
                                abuf[k] = if (k * 2 < smd.len) smd[k * 2] else 0;
                            }
                            valid_alpha = abuf;
                        } else if (smd.len >= expected_alpha_len) {
                            valid_alpha = smd[0..expected_alpha_len];
                        }

                        if (valid_alpha) |va| {
                            var sm_invert = false;
                            if (sm_stm.dict.getArray("Decode") orelse sm_stm.dict.getArray("D")) |d_arr| {
                                if (d_arr.len >= 2 and (d_arr[0].asReal() orelse 0) > (d_arr[1].asReal() orelse 1)) {
                                    sm_invert = true;
                                }
                            }
                            if (sm_invert) {
                                const inv_alpha = try arena_alloc.alloc(u8, expected_alpha_len);
                                for (0..expected_alpha_len) |k| {
                                    inv_alpha[k] = 255 - va[k];
                                }
                                alpha_data = inv_alpha;
                            } else {
                                alpha_data = va;
                            }
                            alpha_w = sm_w;
                            alpha_h = sm_h;
                        }
                    }
                }
            }
        } else if (stm.dict.get("Mask")) |mask_obj| {
            const resolved_m = self.doc.resolveObject(mask_obj) catch null;
            if (resolved_m) |m_obj| {
                if (m_obj == .stream) {
                    const m_stm = m_obj.stream;
                    const m_w = @as(u32, @intCast(@max(1, m_stm.dict.getInt("Width") orelse (m_stm.dict.getInt("W") orelse 1))));
                    const m_h = @as(u32, @intCast(@max(1, m_stm.dict.getInt("Height") orelse (m_stm.dict.getInt("H") orelse 1))));
                    const m_decomp = self.doc.decompressStream(m_stm) catch null;
                    if (m_decomp) |md| {
                        var m_invert = false;
                        if (m_stm.dict.getArray("Decode") orelse m_stm.dict.getArray("D")) |d_arr| {
                            if (d_arr.len >= 2 and (d_arr[0].asReal() orelse 0) > (d_arr[1].asReal() orelse 1)) {
                                m_invert = true;
                            }
                        }
                        const m_stride = (m_w + 7) / 8;
                        const abuf = try arena_alloc.alloc(u8, @as(usize, m_w) * @as(usize, m_h));
                        for (0..m_h) |my| {
                            const rsrc = if (my * m_stride < md.len) md[my * m_stride .. @min(md.len, (my + 1) * m_stride)] else &.{};
                            for (0..m_w) |mx| {
                                const bidx = mx >> 3;
                                const bshift = @as(u3, @truncate(7 - (mx & 7)));
                                const bit = if (bidx < rsrc.len) (rsrc[bidx] >> bshift) & 1 else 0;
                                const is_opaque = if (m_invert) (bit == 0) else (bit == 1);
                                abuf[my * m_w + mx] = if (is_opaque) 255 else 0;
                            }
                        }
                        alpha_data = abuf;
                        alpha_w = m_w;
                        alpha_h = m_h;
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
            final_bbox.min_x = @max(final_bbox.min_x, cb.min_x);
            final_bbox.min_y = @max(final_bbox.min_y, cb.min_y);
            final_bbox.max_x = @min(final_bbox.max_x, cb.max_x);
            final_bbox.max_y = @min(final_bbox.max_y, cb.max_y);
        }
        if (final_bbox.min_x >= final_bbox.max_x or final_bbox.min_y >= final_bbox.max_y) {
            return;
        }

        var final_alpha = alpha_data;
        var final_alpha_w = alpha_w;
        var final_alpha_h = alpha_h;

        const eff_smask = self.state.effectiveSoftMask();
        if (eff_smask) |sm| {
            const mw = if (final_alpha != null and final_alpha_w > 0) final_alpha_w else w;
            const mh = if (final_alpha != null and final_alpha_h > 0) final_alpha_h else h;
            if (mw > 0 and mh > 0) {
                const combined = try self.arena.allocator().alloc(u8, @as(usize, mw) * @as(usize, mh));
                const mw_f = @as(f64, @floatFromInt(mw));
                const mh_f = @as(f64, @floatFromInt(mh));

                for (0..mh) |my| {
                    const v = (@as(f64, @floatFromInt(my)) + 0.5) / mh_f;
                    const row_off = my * mw;
                    for (0..mw) |mx| {
                        const u = (@as(f64, @floatFromInt(mx)) + 0.5) / mw_f;
                        const p_dev = img_to_dev.transformPoint(Point.init(u, v));
                        const sm_lum = sm.sample(p_dev);

                        const orig_a = if (final_alpha) |fa| (if (row_off + mx < fa.len) fa[row_off + mx] else 255) else 255;
                        combined[row_off + mx] = @truncate((@as(u32, orig_a) * @as(u32, sm_lum) + 127) / 255);
                    }
                }
                final_alpha = combined;
                final_alpha_w = mw;
                final_alpha_h = mh;
            }
        }

        if (self.state.group_alpha < 255) {
            const mw = if (final_alpha != null and final_alpha_w > 0) final_alpha_w else w;
            const mh = if (final_alpha != null and final_alpha_h > 0) final_alpha_h else h;
            if (mw > 0 and mh > 0) {
                const combined = try self.arena.allocator().alloc(u8, @as(usize, mw) * @as(usize, mh));
                for (0..@as(usize, mw) * @as(usize, mh)) |i| {
                    const orig_a = if (final_alpha) |fa| (if (i < fa.len) fa[i] else 255) else 255;
                    combined[i] = @truncate((@as(u32, orig_a) * @as(u32, self.state.group_alpha) + 128) >> 8);
                }
                final_alpha = combined;
                final_alpha_w = mw;
                final_alpha_h = mh;
            }
        }

        try self.commands.append(self.allocator, .{
            .image = .{
                .data = data,
                .width = w,
                .height = h,
                .components = comps,
                .alpha_data = final_alpha,
                .alpha_width = final_alpha_w,
                .alpha_height = final_alpha_h,
                .inv_matrix = inv,
                .bbox = final_bbox,
                .clips = self.state.clips,
            },
        });
    }

    fn getXObjectStream(self: *Interpreter, name: []const u8) anyerror!?types.Stream {
        if (self.active_resources) |res| {
            if (try self.doc.resolveDictEntry(res, "XObject")) |xobjs| {
                if (xobjs.get(name)) |xobj_ref| {
                    const resolved = try self.doc.resolveObject(xobj_ref);
                    if (resolved == .stream) return resolved.stream;
                }
            }
        }
        if (self.page.resources) |res| {
            if (try self.doc.resolveDictEntry(res, "XObject")) |xobjs| {
                if (xobjs.get(name)) |xobj_ref| {
                    const resolved = try self.doc.resolveObject(xobj_ref);
                    if (resolved == .stream) return resolved.stream;
                }
            }
        }
        return null;
    }

    fn renderXObject(self: *Interpreter, name: []const u8) anyerror!void {
        const stm = (try self.getXObjectStream(name)) orelse {
            return;
        };
        const subtype = stm.dict.getName("Subtype") orelse "";
        if (std.mem.eql(u8, subtype, "Image")) {
            try self.renderImageStream(stm);
        } else if (std.mem.eql(u8, subtype, "Form")) {
            try self.renderFormXObject(stm);
        }
    }

    fn renderFormXObject(self: *Interpreter, stm: types.Stream) anyerror!void {
        if (self.form_depth >= 16) return;
        self.form_depth += 1;
        defer self.form_depth -= 1;

        // 1. Save graphics state
        try self.state_stack.append(self.allocator, self.state);
        defer {
            if (self.state_stack.items.len > 0) {
                self.state = self.state_stack.pop().?;
            }
        }

        // If this Form is a Transparency Group XObject, initialize group opacity & soft mask
        if (stm.dict.get("Group") != null) {
            self.state.group_alpha = @truncate((@as(u32, self.state.group_alpha) * @as(u32, self.state.ca) + 128) >> 8);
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
        self.current_path = .empty;
        defer {
            self.current_path.deinit(self.allocator);
            self.current_path = prev_path;
        }

        // 2. Concatenate Matrix if present
        if (stm.dict.getArray("Matrix")) |m_arr| {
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

        // Implicit clip to Form BBox per PDF 1.7 §8.10.1
        if (stm.dict.getArray("BBox")) |bbox_arr| {
            if (bbox_arr.len >= 4) {
                const bx0 = bbox_arr[0].asReal() orelse 0.0;
                const by0 = bbox_arr[1].asReal() orelse 0.0;
                const bx1 = bbox_arr[2].asReal() orelse 0.0;
                const by1 = bbox_arr[3].asReal() orelse 0.0;

                const min_bx = @min(bx0, bx1);
                const max_bx = @max(bx0, bx1);
                const min_by = @min(by0, by1);
                const max_by = @max(by0, by1);

                var f_bbox = BoundingBox{};
                f_bbox.includePoint(self.state.ctm.transformPoint(Point.init(min_bx, min_by)));
                f_bbox.includePoint(self.state.ctm.transformPoint(Point.init(max_bx, min_by)));
                f_bbox.includePoint(self.state.ctm.transformPoint(Point.init(max_bx, max_by)));
                f_bbox.includePoint(self.state.ctm.transformPoint(Point.init(min_bx, max_by)));

                if (self.state.clip_box) |cb| {
                    self.state.clip_box = BoundingBox{
                        .min_x = @max(cb.min_x, f_bbox.min_x),
                        .min_y = @max(cb.min_y, f_bbox.min_y),
                        .max_x = @min(cb.max_x, f_bbox.max_x),
                        .max_y = @min(cb.max_y, f_bbox.max_y),
                    };
                } else {
                    self.state.clip_box = f_bbox;
                }
            }
        }

        // 3. Switch active resources
        const prev_res = self.active_resources;
        defer self.active_resources = prev_res;
        if (stm.dict.get("Resources")) |res_obj| {
            const resolved_res = try self.doc.resolveObject(res_obj);
            if (resolved_res == .dict) {
                self.active_resources = resolved_res.dict;
            }
        }

        // 4. Decompress and interpret form stream
        const form_data = self.doc.decompressStream(stm) catch return;
        try self.interpretContentStream(form_data);
    }

    fn getExtGStateDict(self: *Interpreter, name: []const u8) anyerror!?Dict {
        if (self.active_resources) |res| {
            if (try self.doc.resolveDictEntry(res, "ExtGState")) |gss| {
                if (gss.get(name)) |gs_ref| {
                    const resolved = try self.doc.resolveObject(gs_ref);
                    if (resolved == .dict) return resolved.dict;
                }
            }
        }
        if (self.page.resources) |res| {
            if (try self.doc.resolveDictEntry(res, "ExtGState")) |gss| {
                if (gss.get(name)) |gs_ref| {
                    const resolved = try self.doc.resolveObject(gs_ref);
                    if (resolved == .dict) return resolved.dict;
                }
            }
        }
        return null;
    }

    fn applyExtGState(self: *Interpreter, name: []const u8) anyerror!void {
        const gs_dict = (try self.getExtGStateDict(name)) orelse return;
        if (gs_dict.getReal("ca")) |ca| {
            self.state.ca = @intFromFloat(std.math.clamp(ca, 0.0, 1.0) * 255.0 + 0.5);
            self.state.fill_color.a = self.state.ca;
        }
        if (gs_dict.getReal("CA")) |ca| {
            self.state.CA = @intFromFloat(std.math.clamp(ca, 0.0, 1.0) * 255.0 + 0.5);
            self.state.stroke_color.a = self.state.CA;
        }
        if (gs_dict.getReal("LW")) |lw| {
            self.state.line_width = lw;
        }
        if (gs_dict.getInt("LC")) |lc| {
            self.state.line_cap = @enumFromInt(@as(u8, @truncate(@as(u64, @intCast(lc)))) % 3);
        }
        if (gs_dict.getInt("LJ")) |lj| {
            self.state.line_join = @enumFromInt(@as(u8, @truncate(@as(u64, @intCast(lj)))) % 3);
        }
        if (gs_dict.getReal("ML")) |ml| {
            self.state.miter_limit = ml;
        }
        if (gs_dict.get("SMask")) |sm_entry| {
            const r_sm = self.doc.resolveObject(sm_entry) catch null;
            if (r_sm) |sm_obj| {
                switch (sm_obj) {
                    .name => |n| {
                        if (std.mem.eql(u8, n, "None")) {
                            self.state.smask = null;
                        }
                    },
                    .dict => |smd| {
                        if (self.resolveSoftMask(smd) catch null) |new_sm| {
                            self.state.smask = new_sm;
                        }
                    },
                    else => {},
                }
            }
        }
    }

    fn getShadingObject(self: *Interpreter, name: []const u8) anyerror!?Object {
        if (self.active_resources) |res| {
            if (try self.doc.resolveDictEntry(res, "Shading")) |shs| {
                if (shs.get(name)) |sh_ref| {
                    return try self.doc.resolveObject(sh_ref);
                }
            }
        }
        if (self.page.resources) |res| {
            if (try self.doc.resolveDictEntry(res, "Shading")) |shs| {
                if (shs.get(name)) |sh_ref| {
                    return try self.doc.resolveObject(sh_ref);
                }
            }
        }
        return null;
    }

    fn evaluateFunction(doc: *PdfDocument, fn_obj: Object, t: f64, out: []f64) anyerror!void {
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
        const t_clamped = std.math.clamp(t, d0, d1);

        if (ftype == 2) {
            const n = dict.getReal("N") orelse 1.0;
            const u = if (d1 > d0) (t_clamped - d0) / (d1 - d0) else 0.0;
            const un = if (n == 1.0) u else std.math.pow(f64, std.math.clamp(u, 0.0, 1.0), n);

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
                dest.* = c0 + un * (c1 - c0);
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
            var b_start = d0;
            var b_end = d1;

            if (k == 1) {
                sub_idx = 0;
                b_start = d0;
                b_end = d1;
            } else {
                if (bounds_slice.len > 0 and t_clamped < (bounds_slice[0].asReal() orelse d1)) {
                    sub_idx = 0;
                    b_start = d0;
                    b_end = bounds_slice[0].asReal() orelse d1;
                } else if (bounds_slice.len >= k - 1 and t_clamped >= (bounds_slice[k - 2].asReal() orelse d0)) {
                    sub_idx = k - 1;
                    b_start = bounds_slice[k - 2].asReal() orelse d0;
                    b_end = d1;
                } else {
                    var found = false;
                    if (bounds_slice.len >= k - 1) {
                        for (1..k - 1) |j| {
                            const bj = bounds_slice[j].asReal() orelse d1;
                            if (t_clamped < bj) {
                                sub_idx = j;
                                b_start = bounds_slice[j - 1].asReal() orelse d0;
                                b_end = bj;
                                found = true;
                                break;
                            }
                        }
                    }
                    if (!found) {
                        sub_idx = k - 1;
                        if (bounds_slice.len > 0) {
                            b_start = bounds_slice[bounds_slice.len - 1].asReal() orelse d0;
                        }
                        b_end = d1;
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

            try evaluateFunction(doc, rfns.array[sub_idx], sub_t, out);
        }
    }

    fn computeShadingPalette(doc: *PdfDocument, sh_dict: Dict) ![256][3]u8 {
        var num_comps: usize = 3;
        var is_cmy = false;
        var is_cmyk = false;

        if (sh_dict.get("ColorSpace")) |cs_obj| {
            const r_cs = try doc.resolveObject(cs_obj);
            switch (r_cs) {
                .name => |cs_name| {
                    if (std.mem.eql(u8, cs_name, "DeviceCMYK")) {
                        num_comps = 4;
                        is_cmyk = true;
                    } else if (std.mem.eql(u8, cs_name, "DeviceGray")) {
                        num_comps = 1;
                    } else {
                        num_comps = 3;
                    }
                },
                .array => |cs_arr| {
                    if (cs_arr.len >= 2) {
                        const first = try doc.resolveObject(cs_arr[0]);
                        if (first == .name and std.mem.eql(u8, first.name, "DeviceN")) {
                            const second = try doc.resolveObject(cs_arr[1]);
                            if (second == .array) {
                                num_comps = second.array.len;
                                if (num_comps == 3) is_cmy = true;
                                if (num_comps == 4) is_cmyk = true;
                            }
                        }
                    }
                },
                else => {},
            }
        }

        var palette: [256][3]u8 = undefined;
        const fn_obj = sh_dict.get("Function");

        for (0..256) |i| {
            const t = @as(f64, @floatFromInt(i)) / 255.0;
            var comp_buf: [8]f64 = .{ 0.0 } ** 8;
            if (fn_obj) |fo| {
                try evaluateFunction(doc, fo, t, comp_buf[0..num_comps]);
            } else {
                for (0..num_comps) |cidx| {
                    comp_buf[cidx] = t;
                }
            }

            if (is_cmyk or num_comps == 4) {
                const c = std.math.clamp(comp_buf[0], 0.0, 1.0);
                const m = std.math.clamp(comp_buf[1], 0.0, 1.0);
                const y = std.math.clamp(comp_buf[2], 0.0, 1.0);
                const k = std.math.clamp(comp_buf[3], 0.0, 1.0);
                palette[i] = geom.cmykToRgbFloat(c, m, y, k);
            } else if (is_cmy) {
                const c = std.math.clamp(comp_buf[0], 0.0, 1.0);
                const m = std.math.clamp(comp_buf[1], 0.0, 1.0);
                const y = std.math.clamp(comp_buf[2], 0.0, 1.0);
                palette[i] = geom.cmykToRgbFloat(c, m, y, 0.0);
            } else if (num_comps == 1) {
                const v = std.math.clamp(comp_buf[0], 0.0, 1.0);
                const iv: u8 = @intFromFloat(v * 255.0 + 0.5);
                palette[i] = .{ iv, iv, iv };
            } else {
                const r = std.math.clamp(comp_buf[0], 0.0, 1.0);
                const g = std.math.clamp(comp_buf[1], 0.0, 1.0);
                const b = std.math.clamp(comp_buf[2], 0.0, 1.0);
                palette[i] = .{
                    @intFromFloat(std.math.clamp(r * 255.0 + 0.5, 0.0, 255.0)),
                    @intFromFloat(std.math.clamp(g * 255.0 + 0.5, 0.0, 255.0)),
                    @intFromFloat(std.math.clamp(b * 255.0 + 0.5, 0.0, 255.0)),
                };
            }
        }
        return palette;
    }

    fn computeShadingLuminosityPalette(doc: *PdfDocument, sh_dict: Dict) ![256]u8 {
        var num_comps: usize = 3;
        var is_cmy = false;
        var is_cmyk = false;

        if (sh_dict.get("ColorSpace")) |cs_obj| {
            const r_cs = try doc.resolveObject(cs_obj);
            switch (r_cs) {
                .name => |cs_name| {
                    if (std.mem.eql(u8, cs_name, "DeviceCMYK")) {
                        num_comps = 4;
                        is_cmyk = true;
                    } else if (std.mem.eql(u8, cs_name, "DeviceGray")) {
                        num_comps = 1;
                    } else {
                        num_comps = 3;
                    }
                },
                .array => |cs_arr| {
                    if (cs_arr.len >= 2) {
                        const first = try doc.resolveObject(cs_arr[0]);
                        if (first == .name and std.mem.eql(u8, first.name, "DeviceN")) {
                            const second = try doc.resolveObject(cs_arr[1]);
                            if (second == .array) {
                                num_comps = second.array.len;
                                if (num_comps == 3) is_cmy = true;
                                if (num_comps == 4) is_cmyk = true;
                            }
                        }
                    }
                },
                else => {},
            }
        }

        var palette: [256]u8 = undefined;
        const fn_obj = sh_dict.get("Function");

        for (0..256) |i| {
            const t = @as(f64, @floatFromInt(i)) / 255.0;
            var comp_buf: [8]f64 = .{ 0.0 } ** 8;
            if (fn_obj) |fo| {
                try evaluateFunction(doc, fo, t, comp_buf[0..num_comps]);
            } else {
                for (0..num_comps) |cidx| {
                    comp_buf[cidx] = t;
                }
            }

            var lum: f64 = 0.0;
            if (is_cmyk or num_comps == 4) {
                const c = std.math.clamp(comp_buf[0], 0.0, 1.0);
                const m = std.math.clamp(comp_buf[1], 0.0, 1.0);
                const y = std.math.clamp(comp_buf[2], 0.0, 1.0);
                const k = std.math.clamp(comp_buf[3], 0.0, 1.0);
                // ISO 32000-1 §11.6.5.3: ink = min(1.0, 0.30*C + 0.59*M + 0.11*Y + K)
                const ink = 0.30 * c + 0.59 * m + 0.11 * y + k;
                lum = if (ink >= 1.0) 0.0 else (1.0 - ink);
            } else if (is_cmy) {
                const c = std.math.clamp(comp_buf[0], 0.0, 1.0);
                const m = std.math.clamp(comp_buf[1], 0.0, 1.0);
                const y = std.math.clamp(comp_buf[2], 0.0, 1.0);
                const ink = 0.30 * c + 0.59 * m + 0.11 * y;
                lum = if (ink >= 1.0) 0.0 else (1.0 - ink);
            } else if (num_comps == 1) {
                lum = std.math.clamp(comp_buf[0], 0.0, 1.0);
            } else {
                const r = std.math.clamp(comp_buf[0], 0.0, 1.0);
                const g = std.math.clamp(comp_buf[1], 0.0, 1.0);
                const b = std.math.clamp(comp_buf[2], 0.0, 1.0);
                lum = 0.30 * r + 0.59 * g + 0.11 * b;
            }

            palette[i] = @as(u8, @intFromFloat(std.math.clamp(lum * 255.0 + 0.5, 0.0, 255.0)));
        }
        return palette;
    }

    fn findShadingInForm(self: *Interpreter, form_stm: types.Stream, parent_ctm: Matrix, depth: u32) anyerror!?SoftMask {
        if (depth > 8) return null;
        const subtype = form_stm.dict.getName("Subtype") orelse "";
        if (!std.mem.eql(u8, subtype, "Form")) return null;
        var form_ctm = parent_ctm;
        if (form_stm.dict.getArray("Matrix")) |m_arr| {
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

        const stream_data = self.doc.decompressStream(form_stm) catch return null;

        var lexer = Lexer.init(stream_data);
        var arg_stack: std.ArrayList(Token) = .empty;
        defer arg_stack.deinit(self.allocator);

        var cur_ctm = form_ctm;

        while (true) {
            const tok = try lexer.nextToken(self.arena.allocator());
            if (tok.token_type == .eof) break;

            if (tok.token_type == .keyword) {
                const op = tok.slice;
                if (std.mem.eql(u8, op, "cm")) {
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
                        if (try self.doc.resolveDictEntry(form_stm.dict, "Resources")) |res| {
                            if (try self.doc.resolveDictEntry(res, "Shading")) |shs| {
                                if (shs.get(name_tok.slice)) |sh_ref| {
                                    const sh_obj = try self.doc.resolveObject(sh_ref);
                                    const sh_dict = switch (sh_obj) {
                                        .dict => |d| d,
                                        .stream => |s| s.dict,
                                        else => continue,
                                    };
                                    var x0: f64 = 0.0;
                                    var y0: f64 = 0.0;
                                    var x1: f64 = 1.0;
                                    var y1: f64 = 0.0;
                                    if (sh_dict.get("Coords")) |c_obj| {
                                        const rc = try self.doc.resolveObject(c_obj);
                                        if (rc == .array and rc.array.len >= 4) {
                                            x0 = rc.array[0].asReal() orelse 0.0;
                                            y0 = rc.array[1].asReal() orelse 0.0;
                                            x1 = rc.array[2].asReal() orelse 1.0;
                                            y1 = rc.array[3].asReal() orelse 0.0;
                                        }
                                    }
                                    const p0 = cur_ctm.transformPoint(Point.init(x0, y0));
                                    const p1 = cur_ctm.transformPoint(Point.init(x1, y1));

                                    var ext0 = true;
                                    var ext1 = true;
                                    if (sh_dict.get("Extend")) |ext_obj| {
                                        const re = try self.doc.resolveObject(ext_obj);
                                        if (re == .array and re.array.len >= 2) {
                                            ext0 = if (re.array[0] == .bool) re.array[0].bool else true;
                                            ext1 = if (re.array[1] == .bool) re.array[1].bool else true;
                                        }
                                    }

                                    const lum_pal = try computeShadingLuminosityPalette(self.doc, sh_dict);

                                    return SoftMask{
                                        .p0 = p0,
                                        .p1 = p1,
                                        .palette = lum_pal,
                                        .bg_lum = 0,
                                        .ext0 = ext0,
                                        .ext1 = ext1,
                                    };
                                }
                            }
                        }
                    }
                } else if (std.mem.eql(u8, op, "Do")) {
                    if (arg_stack.items.len >= 1) {
                        const name_tok = arg_stack.pop().?;
                        if (try self.doc.resolveDictEntry(form_stm.dict, "Resources")) |res| {
                            if (try self.doc.resolveDictEntry(res, "XObject")) |xobjs| {
                                if (xobjs.get(name_tok.slice)) |child_ref| {
                                    const child_obj = try self.doc.resolveObject(child_ref);
                                    if (child_obj == .stream) {
                                        const c_subtype = child_obj.stream.dict.getName("Subtype") orelse "";
                                        if (std.mem.eql(u8, c_subtype, "Form")) {
                                            if (try self.findShadingInForm(child_obj.stream, cur_ctm, depth + 1)) |sm| {
                                                return sm;
                                            }
                                        }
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
        const g_ref = smd.get("G") orelse return null;
        const g_obj = try self.doc.resolveObject(g_ref);
        if (g_obj != .stream) return null;
        return try self.findShadingInForm(g_obj.stream, self.state.ctm, 0);
    }

    fn renderShading(self: *Interpreter, name: []const u8) anyerror!void {
        const sh_obj = (try self.getShadingObject(name)) orelse return;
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
        if (sh_dict.get("Coords")) |c_obj| {
            const rc = try self.doc.resolveObject(c_obj);
            if (rc == .array and rc.array.len >= 4) {
                x0 = rc.array[0].asReal() orelse 0.0;
                y0 = rc.array[1].asReal() orelse 0.0;
                x1 = rc.array[2].asReal() orelse 1.0;
                y1 = rc.array[3].asReal() orelse 0.0;
            }
        }
        const p0_dev = self.state.ctm.transformPoint(Point.init(x0, y0));
        const p1_dev = self.state.ctm.transformPoint(Point.init(x1, y1));

        // 2. Extend [bool, bool]
        var ext0 = true;
        var ext1 = true;
        if (sh_dict.get("Extend")) |ext_obj| {
            const re = try self.doc.resolveObject(ext_obj);
            if (re == .array and re.array.len >= 2) {
                ext0 = if (re.array[0] == .bool) re.array[0].bool else true;
                ext1 = if (re.array[1] == .bool) re.array[1].bool else true;
            }
        }

        // 3. Precompute 256-entry palette
        const palette = try computeShadingPalette(self.doc, sh_dict);

        // 5. Build clipping edges / clips
        var s_bbox = self.state.clip_box orelse BoundingBox{
            .min_x = 0,
            .min_y = 0,
            .max_x = @floatFromInt(self.pixel_width),
            .max_y = @floatFromInt(self.pixel_height),
        };

        for (self.state.clips) |clip| {
            s_bbox = s_bbox.intersect(clip.bbox);
        }

        if (s_bbox.isEmpty()) return;

        var edges: []Edge = &.{};
        if (self.state.clips.len == 1) {
            edges = try self.arena.allocator().dupe(Edge, self.state.clips[0].edges);
        } else if (self.state.clips.len == 0) {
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
        }

        const eff_alpha: u8 = @truncate((@as(u32, self.state.fill_color.a) * @as(u32, self.state.group_alpha) + 128) >> 8);

        try self.commands.append(self.allocator, DrawCommand{
            .shading = .{
                .p0 = p0_dev,
                .p1 = p1_dev,
                .extend0 = ext0,
                .extend1 = ext1,
                .palette = palette,
                .alpha = eff_alpha,
                .edges = edges,
                .rule = if (self.state.clips.len > 0) self.state.clips[0].rule else self.state.clip_rule,
                .bbox = s_bbox,
                .clips = self.state.clips,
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
        },
        else => return error.TestExpectedEqual,
    }
}

