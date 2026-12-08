const std = @import("std");
const geom = @import("../raster/geom.zig");
const Point = geom.Point;
const curve = @import("../raster/curve.zig");
const Segment = curve.Segment;

/// Vector representation of a glyph in 1000x1000 font units
pub const GlyphOutline = struct {
    advance: f64,
    segments: []const Segment,
};

/// High quality vector font outlines for standard ASCII (32..126)
/// Designed on 1000-unit em box.
pub const StandardFont = struct {
    pub fn getGlyph(ch: u8, allocator: std.mem.Allocator) !GlyphOutline {
        var segs: std.ArrayList(Segment) = .empty;
        errdefer segs.deinit(allocator);

        const w: f64 = switch (ch) {
            ' ' => 250.0,
            'i', 'l', '!', '.', ',', ':', ';', '\'', '|', 'I', 'j', 't', 'f' => 300.0,
            'm', 'w', 'M', 'W' => 850.0,
            'r' => 380.0,
            'a'...'e', 'g', 'h', 'k', 'n'...'q', 's', 'u', 'v', 'x'...'z' => 520.0,
            else => 600.0,
        };

        if (ch == ' ') {
            return GlyphOutline{ .advance = w, .segments = &.{} };
        }

        switch (ch) {
            'A' => {
                // Outer contour
                try segs.append(allocator, Segment.init(Point.init(50, 0), Point.init(300, 700)));
                try segs.append(allocator, Segment.init(Point.init(300, 700), Point.init(550, 0)));
                try segs.append(allocator, Segment.init(Point.init(550, 0), Point.init(450, 0)));
                try segs.append(allocator, Segment.init(Point.init(450, 0), Point.init(375, 200)));
                try segs.append(allocator, Segment.init(Point.init(375, 200), Point.init(225, 200)));
                try segs.append(allocator, Segment.init(Point.init(225, 200), Point.init(150, 0)));
                try segs.append(allocator, Segment.init(Point.init(150, 0), Point.init(50, 0)));

                // Inner triangle
                try segs.append(allocator, Segment.init(Point.init(250, 280), Point.init(350, 280)));
                try segs.append(allocator, Segment.init(Point.init(350, 280), Point.init(300, 500)));
                try segs.append(allocator, Segment.init(Point.init(300, 500), Point.init(250, 280)));
            },
            'B' => {
                try addRect(&segs, allocator, 80, 0, 80, 700);
                try addRect(&segs, allocator, 160, 620, 260, 80);
                try addRect(&segs, allocator, 160, 310, 240, 80);
                try addRect(&segs, allocator, 160, 0, 260, 80);
                try addRect(&segs, allocator, 380, 350, 80, 310);
                try addRect(&segs, allocator, 390, 40, 80, 310);
            },
            'C' => {
                try addRect(&segs, allocator, 80, 80, 80, 540);
                try addRect(&segs, allocator, 140, 620, 340, 80);
                try addRect(&segs, allocator, 140, 0, 340, 80);
            },
            'D' => {
                try addRect(&segs, allocator, 80, 0, 80, 700);
                try addRect(&segs, allocator, 160, 620, 240, 80);
                try addRect(&segs, allocator, 160, 0, 240, 80);
                try addRect(&segs, allocator, 360, 80, 80, 540);
            },
            'E' => {
                try addRect(&segs, allocator, 80, 0, 80, 700);
                try addRect(&segs, allocator, 160, 620, 320, 80);
                try addRect(&segs, allocator, 160, 310, 240, 80);
                try addRect(&segs, allocator, 160, 0, 320, 80);
            },
            'F' => {
                try addRect(&segs, allocator, 80, 0, 80, 700);
                try addRect(&segs, allocator, 160, 620, 320, 80);
                try addRect(&segs, allocator, 160, 310, 240, 80);
            },
            'G' => {
                try addRect(&segs, allocator, 80, 80, 80, 540);
                try addRect(&segs, allocator, 140, 620, 340, 80);
                try addRect(&segs, allocator, 140, 0, 340, 80);
                try addRect(&segs, allocator, 380, 0, 80, 350);
                try addRect(&segs, allocator, 260, 270, 160, 80);
            },
            'H' => {
                try addRect(&segs, allocator, 80, 0, 80, 700);
                try addRect(&segs, allocator, 440, 0, 80, 700);
                try addRect(&segs, allocator, 160, 310, 280, 80);
            },
            'I' => {
                try addRect(&segs, allocator, 120, 0, 80, 700);
            },
            'J' => {
                try addRect(&segs, allocator, 360, 80, 80, 620);
                try addRect(&segs, allocator, 140, 0, 260, 80);
                try addRect(&segs, allocator, 80, 40, 80, 200);
            },
            'K' => {
                try addRect(&segs, allocator, 80, 0, 80, 700);
                try addPolygon(&segs, allocator, &.{
                    Point.init(160, 310), Point.init(420, 700), Point.init(480, 700),
                    Point.init(220, 310), Point.init(480, 0), Point.init(410, 0),
                });
            },
            'L' => {
                try addRect(&segs, allocator, 80, 0, 80, 700);
                try addRect(&segs, allocator, 160, 0, 340, 80);
            },
            'M' => {
                try addRect(&segs, allocator, 60, 0, 80, 700);
                try addRect(&segs, allocator, 710, 0, 80, 700);
                try addPolygon(&segs, allocator, &.{
                    Point.init(140, 700), Point.init(425, 220), Point.init(710, 700),
                    Point.init(650, 700), Point.init(425, 340), Point.init(200, 700),
                });
            },
            'N' => {
                try addRect(&segs, allocator, 80, 0, 80, 700);
                try addRect(&segs, allocator, 440, 0, 80, 700);
                try addPolygon(&segs, allocator, &.{
                    Point.init(160, 700), Point.init(440, 0), Point.init(440, 80),
                    Point.init(220, 700),
                });
            },
            'O', '0' => {
                try addPolygon(&segs, allocator, &.{
                    Point.init(100, 150), Point.init(100, 550), Point.init(200, 700),
                    Point.init(400, 700), Point.init(500, 550), Point.init(500, 150),
                    Point.init(400, 0), Point.init(200, 0),
                });
                try addPolygon(&segs, allocator, &.{
                    Point.init(180, 200), Point.init(320, 100), Point.init(420, 200),
                    Point.init(420, 500), Point.init(320, 600), Point.init(180, 500),
                });
            },
            'P' => {
                try addRect(&segs, allocator, 80, 0, 80, 700);
                try addRect(&segs, allocator, 160, 620, 260, 80);
                try addRect(&segs, allocator, 160, 310, 260, 80);
                try addRect(&segs, allocator, 380, 350, 80, 310);
            },
            'Q' => {
                try addPolygon(&segs, allocator, &.{
                    Point.init(100, 150), Point.init(100, 550), Point.init(200, 700),
                    Point.init(400, 700), Point.init(500, 550), Point.init(500, 150),
                    Point.init(400, 0), Point.init(200, 0),
                });
                try addPolygon(&segs, allocator, &.{
                    Point.init(180, 200), Point.init(320, 100), Point.init(420, 200),
                    Point.init(420, 500), Point.init(320, 600), Point.init(180, 500),
                });
                try addRect(&segs, allocator, 340, -40, 160, 80);
            },
            'R' => {
                try addRect(&segs, allocator, 80, 0, 80, 700);
                try addRect(&segs, allocator, 160, 620, 260, 80);
                try addRect(&segs, allocator, 160, 340, 240, 80);
                try addRect(&segs, allocator, 380, 370, 80, 290);
                try addPolygon(&segs, allocator, &.{
                    Point.init(260, 340), Point.init(460, 0), Point.init(530, 0),
                    Point.init(340, 340),
                });
            },
            'S' => {
                try addRect(&segs, allocator, 120, 620, 360, 80);
                try addRect(&segs, allocator, 80, 360, 80, 300);
                try addRect(&segs, allocator, 120, 310, 320, 80);
                try addRect(&segs, allocator, 400, 40, 80, 310);
                try addRect(&segs, allocator, 80, 0, 360, 80);
            },
            'T' => {
                try addRect(&segs, allocator, 260, 0, 80, 620);
                try addRect(&segs, allocator, 60, 620, 480, 80);
            },
            'U' => {
                try addRect(&segs, allocator, 80, 100, 80, 600);
                try addRect(&segs, allocator, 440, 100, 80, 600);
                try addRect(&segs, allocator, 120, 0, 360, 100);
            },
            'V' => {
                try addPolygon(&segs, allocator, &.{
                    Point.init(60, 700), Point.init(300, 0), Point.init(360, 0),
                    Point.init(540, 700), Point.init(460, 700), Point.init(300, 120),
                    Point.init(140, 700),
                });
            },
            'W' => {
                try addPolygon(&segs, allocator, &.{
                    Point.init(40, 700), Point.init(220, 0), Point.init(280, 0),
                    Point.init(425, 480), Point.init(570, 0), Point.init(630, 0),
                    Point.init(810, 700), Point.init(730, 700), Point.init(590, 140),
                    Point.init(440, 620), Point.init(410, 620), Point.init(260, 140),
                    Point.init(120, 700),
                });
            },
            'X' => {
                try addPolygon(&segs, allocator, &.{
                    Point.init(80, 700), Point.init(300, 350), Point.init(520, 700),
                    Point.init(460, 700), Point.init(300, 440), Point.init(140, 700),
                });
                try addPolygon(&segs, allocator, &.{
                    Point.init(80, 0), Point.init(300, 350), Point.init(520, 0),
                    Point.init(460, 0), Point.init(300, 260), Point.init(140, 0),
                });
            },
            'Y' => {
                try addPolygon(&segs, allocator, &.{
                    Point.init(80, 700), Point.init(300, 350), Point.init(520, 700),
                    Point.init(440, 700), Point.init(300, 460), Point.init(160, 700),
                });
                try addRect(&segs, allocator, 260, 0, 80, 350);
            },
            'Z' => {
                try addRect(&segs, allocator, 80, 620, 440, 80);
                try addRect(&segs, allocator, 80, 0, 440, 80);
                try addPolygon(&segs, allocator, &.{
                    Point.init(460, 620), Point.init(120, 80), Point.init(180, 80),
                    Point.init(520, 620),
                });
            },
            '1' => {
                try addRect(&segs, allocator, 240, 0, 80, 700);
                try addPolygon(&segs, allocator, &.{
                    Point.init(140, 520), Point.init(240, 700), Point.init(240, 620),
                    Point.init(170, 520),
                });
                try addRect(&segs, allocator, 160, 0, 240, 70);
            },
            '2' => {
                try addRect(&segs, allocator, 80, 620, 400, 80);
                try addRect(&segs, allocator, 400, 360, 80, 300);
                try addRect(&segs, allocator, 80, 300, 380, 80);
                try addRect(&segs, allocator, 80, 0, 80, 320);
                try addRect(&segs, allocator, 80, 0, 420, 80);
            },
            '3' => {
                try addRect(&segs, allocator, 80, 620, 400, 80);
                try addRect(&segs, allocator, 400, 340, 80, 320);
                try addRect(&segs, allocator, 180, 320, 240, 70);
                try addRect(&segs, allocator, 400, 40, 80, 320);
                try addRect(&segs, allocator, 80, 0, 400, 80);
            },
            '4' => {
                try addRect(&segs, allocator, 360, 0, 80, 700);
                try addRect(&segs, allocator, 60, 240, 440, 80);
                try addPolygon(&segs, allocator, &.{
                    Point.init(60, 280), Point.init(360, 700), Point.init(360, 620),
                    Point.init(120, 280),
                });
            },
            '5' => {
                try addRect(&segs, allocator, 80, 620, 400, 80);
                try addRect(&segs, allocator, 80, 340, 80, 320);
                try addRect(&segs, allocator, 80, 300, 360, 80);
                try addRect(&segs, allocator, 380, 40, 80, 300);
                try addRect(&segs, allocator, 80, 0, 380, 80);
            },
            '6' => {
                try addRect(&segs, allocator, 80, 80, 80, 580);
                try addRect(&segs, allocator, 120, 620, 360, 80);
                try addRect(&segs, allocator, 120, 320, 320, 80);
                try addRect(&segs, allocator, 380, 60, 80, 280);
                try addRect(&segs, allocator, 120, 0, 320, 80);
            },
            '7' => {
                try addRect(&segs, allocator, 80, 620, 440, 80);
                try addPolygon(&segs, allocator, &.{
                    Point.init(440, 640), Point.init(220, 0), Point.init(300, 0),
                    Point.init(520, 640),
                });
            },
            '8' => {
                try addRect(&segs, allocator, 120, 620, 320, 80);
                try addRect(&segs, allocator, 80, 340, 80, 300);
                try addRect(&segs, allocator, 400, 340, 80, 300);
                try addRect(&segs, allocator, 120, 310, 320, 80);
                try addRect(&segs, allocator, 80, 60, 80, 280);
                try addRect(&segs, allocator, 400, 60, 80, 280);
                try addRect(&segs, allocator, 120, 0, 320, 80);
            },
            '9' => {
                try addRect(&segs, allocator, 120, 620, 320, 80);
                try addRect(&segs, allocator, 80, 340, 80, 300);
                try addRect(&segs, allocator, 400, 80, 80, 560);
                try addRect(&segs, allocator, 120, 310, 320, 80);
                try addRect(&segs, allocator, 120, 0, 320, 80);
            },
            '.' => {
                try addRect(&segs, allocator, 120, 0, 80, 80);
            },
            ',' => {
                try addPolygon(&segs, allocator, &.{
                    Point.init(120, 0), Point.init(200, 80), Point.init(200, 0),
                    Point.init(100, -80),
                });
            },
            '-' => {
                try addRect(&segs, allocator, 100, 280, 400, 80);
            },
            ':' => {
                try addRect(&segs, allocator, 120, 80, 80, 80);
                try addRect(&segs, allocator, 120, 400, 80, 80);
            },
            ';' => {
                try addRect(&segs, allocator, 120, 400, 80, 80);
                try addPolygon(&segs, allocator, &.{
                    Point.init(120, 0), Point.init(200, 80), Point.init(200, 0),
                    Point.init(100, -80),
                });
            },
            '!' => {
                try addRect(&segs, allocator, 120, 200, 80, 500);
                try addRect(&segs, allocator, 120, 0, 80, 80);
            },
            '?' => {
                try addRect(&segs, allocator, 100, 620, 360, 80);
                try addRect(&segs, allocator, 380, 400, 80, 250);
                try addRect(&segs, allocator, 240, 330, 180, 80);
                try addRect(&segs, allocator, 240, 180, 80, 170);
                try addRect(&segs, allocator, 240, 0, 80, 80);
            },
            '/' => {
                try addPolygon(&segs, allocator, &.{
                    Point.init(80, 0), Point.init(440, 700), Point.init(500, 700),
                    Point.init(140, 0),
                });
            },
            '\\' => {
                try addPolygon(&segs, allocator, &.{
                    Point.init(80, 700), Point.init(440, 0), Point.init(500, 0),
                    Point.init(140, 700),
                });
            },
            '(' => {
                try addPolygon(&segs, allocator, &.{
                    Point.init(240, 700), Point.init(140, 350), Point.init(240, 0),
                    Point.init(190, 0), Point.init(80, 350), Point.init(190, 700),
                });
            },
            ')' => {
                try addPolygon(&segs, allocator, &.{
                    Point.init(80, 700), Point.init(180, 350), Point.init(80, 0),
                    Point.init(130, 0), Point.init(240, 350), Point.init(130, 700),
                });
            },
            'a' => {
                try addPolygon(&segs, allocator, &.{
                    Point.init(100, 100), Point.init(100, 380), Point.init(200, 480),
                    Point.init(380, 480), Point.init(440, 420), Point.init(440, 0),
                    Point.init(360, 0), Point.init(360, 80), Point.init(220, 0),
                    Point.init(100, 100),
                });
                try addPolygon(&segs, allocator, &.{
                    Point.init(180, 160), Point.init(260, 80), Point.init(360, 160),
                    Point.init(360, 360), Point.init(280, 400), Point.init(180, 340),
                });
            },
            'b' => {
                try addRect(&segs, allocator, 80, 0, 80, 700);
                try addPolygon(&segs, allocator, &.{
                    Point.init(160, 0), Point.init(340, 0), Point.init(440, 120),
                    Point.init(440, 360), Point.init(340, 480), Point.init(160, 480),
                });
                try addPolygon(&segs, allocator, &.{
                    Point.init(160, 80), Point.init(160, 400), Point.init(300, 400),
                    Point.init(360, 320), Point.init(360, 160), Point.init(300, 80),
                });
            },
            'c' => {
                try addPolygon(&segs, allocator, &.{
                    Point.init(420, 360), Point.init(340, 480), Point.init(180, 480),
                    Point.init(80, 360), Point.init(80, 120), Point.init(180, 0),
                    Point.init(340, 0), Point.init(420, 120), Point.init(350, 150),
                    Point.init(300, 80), Point.init(200, 80), Point.init(160, 160),
                    Point.init(160, 320), Point.init(200, 400), Point.init(300, 400),
                    Point.init(350, 330),
                });
            },
            'd' => {
                try addRect(&segs, allocator, 360, 0, 80, 700);
                try addPolygon(&segs, allocator, &.{
                    Point.init(360, 0), Point.init(180, 0), Point.init(80, 120),
                    Point.init(80, 360), Point.init(180, 480), Point.init(360, 480),
                });
                try addPolygon(&segs, allocator, &.{
                    Point.init(360, 80), Point.init(220, 80), Point.init(160, 160),
                    Point.init(160, 320), Point.init(220, 400), Point.init(360, 400),
                });
            },
            'e' => {
                try addPolygon(&segs, allocator, &.{
                    Point.init(80, 220), Point.init(80, 360), Point.init(180, 480),
                    Point.init(340, 480), Point.init(420, 360), Point.init(420, 200),
                    Point.init(160, 200), Point.init(160, 160), Point.init(220, 80),
                    Point.init(320, 80), Point.init(380, 130), Point.init(420, 70),
                    Point.init(340, 0), Point.init(180, 0), Point.init(80, 120),
                });
                try addPolygon(&segs, allocator, &.{
                    Point.init(160, 270), Point.init(340, 270), Point.init(340, 330),
                    Point.init(280, 400), Point.init(220, 400), Point.init(160, 330),
                });
            },
            'f' => {
                try addRect(&segs, allocator, 140, 0, 80, 580);
                try addPolygon(&segs, allocator, &.{
                    Point.init(140, 580), Point.init(180, 700), Point.init(320, 700),
                    Point.init(320, 620), Point.init(220, 620), Point.init(220, 580),
                });
                try addRect(&segs, allocator, 80, 400, 220, 70);
            },
            'g' => {
                try addPolygon(&segs, allocator, &.{
                    Point.init(100, 120), Point.init(100, 360), Point.init(200, 480),
                    Point.init(360, 480), Point.init(440, 380), Point.init(440, -80),
                    Point.init(360, -180), Point.init(160, -180), Point.init(120, -100),
                    Point.init(190, -100), Point.init(240, -120), Point.init(360, -120),
                    Point.init(360, 60), Point.init(240, 0), Point.init(100, 120),
                });
                try addPolygon(&segs, allocator, &.{
                    Point.init(180, 180), Point.init(260, 100), Point.init(360, 160),
                    Point.init(360, 340), Point.init(260, 400), Point.init(180, 340),
                });
            },
            'h' => {
                try addRect(&segs, allocator, 80, 0, 80, 700);
                try addPolygon(&segs, allocator, &.{
                    Point.init(160, 300), Point.init(240, 480), Point.init(380, 480),
                    Point.init(440, 400), Point.init(440, 0), Point.init(360, 0),
                    Point.init(360, 340), Point.init(300, 400), Point.init(220, 400),
                    Point.init(160, 360),
                });
            },
            'i' => {
                try addRect(&segs, allocator, 110, 0, 80, 480);
                try addRect(&segs, allocator, 110, 580, 80, 80);
            },
            'j' => {
                try addPolygon(&segs, allocator, &.{
                    Point.init(160, 480), Point.init(240, 480), Point.init(240, -100),
                    Point.init(180, -180), Point.init(60, -180), Point.init(60, -100),
                    Point.init(130, -100), Point.init(160, -60),
                });
                try addRect(&segs, allocator, 160, 580, 80, 80);
            },
            'k' => {
                try addRect(&segs, allocator, 80, 0, 80, 700);
                try addPolygon(&segs, allocator, &.{
                    Point.init(160, 200), Point.init(380, 480), Point.init(450, 480),
                    Point.init(220, 200), Point.init(450, 0), Point.init(370, 0),
                });
            },
            'l' => {
                try addRect(&segs, allocator, 110, 0, 80, 700);
            },
            'm' => {
                try addRect(&segs, allocator, 60, 0, 60, 480);
                try addPolygon(&segs, allocator, &.{
                    Point.init(120, 320), Point.init(190, 480), Point.init(290, 480),
                    Point.init(290, 0), Point.init(230, 0), Point.init(230, 380),
                    Point.init(180, 380), Point.init(120, 360),
                });
                try addPolygon(&segs, allocator, &.{
                    Point.init(290, 320), Point.init(360, 480), Point.init(460, 480),
                    Point.init(460, 0), Point.init(400, 0), Point.init(400, 380),
                    Point.init(350, 380), Point.init(290, 360),
                });
            },
            'n' => {
                try addRect(&segs, allocator, 80, 0, 80, 480);
                try addPolygon(&segs, allocator, &.{
                    Point.init(160, 300), Point.init(240, 480), Point.init(380, 480),
                    Point.init(440, 400), Point.init(440, 0), Point.init(360, 0),
                    Point.init(360, 340), Point.init(300, 400), Point.init(220, 400),
                    Point.init(160, 360),
                });
            },
            'o' => {
                try addPolygon(&segs, allocator, &.{
                    Point.init(80, 140), Point.init(80, 340), Point.init(180, 480),
                    Point.init(340, 480), Point.init(440, 340), Point.init(440, 140),
                    Point.init(340, 0), Point.init(180, 0),
                });
                try addPolygon(&segs, allocator, &.{
                    Point.init(160, 180), Point.init(260, 80), Point.init(360, 180),
                    Point.init(360, 300), Point.init(260, 400), Point.init(160, 300),
                });
            },
            'p' => {
                try addRect(&segs, allocator, 80, -180, 80, 660);
                try addPolygon(&segs, allocator, &.{
                    Point.init(160, 0), Point.init(340, 0), Point.init(440, 120),
                    Point.init(440, 360), Point.init(340, 480), Point.init(160, 480),
                });
                try addPolygon(&segs, allocator, &.{
                    Point.init(160, 80), Point.init(160, 400), Point.init(300, 400),
                    Point.init(360, 320), Point.init(360, 160), Point.init(300, 80),
                });
            },
            'q' => {
                try addRect(&segs, allocator, 360, -180, 80, 660);
                try addPolygon(&segs, allocator, &.{
                    Point.init(360, 0), Point.init(180, 0), Point.init(80, 120),
                    Point.init(80, 360), Point.init(180, 480), Point.init(360, 480),
                });
                try addPolygon(&segs, allocator, &.{
                    Point.init(360, 80), Point.init(220, 80), Point.init(160, 160),
                    Point.init(160, 320), Point.init(220, 400), Point.init(360, 400),
                });
            },
            'r' => {
                try addRect(&segs, allocator, 80, 0, 80, 480);
                try addPolygon(&segs, allocator, &.{
                    Point.init(160, 300), Point.init(220, 460), Point.init(360, 460),
                    Point.init(360, 380), Point.init(260, 380), Point.init(160, 320),
                });
            },
            's' => {
                try addRect(&segs, allocator, 120, 410, 260, 70);
                try addRect(&segs, allocator, 80, 240, 80, 200);
                try addRect(&segs, allocator, 120, 210, 220, 70);
                try addRect(&segs, allocator, 300, 40, 80, 200);
                try addRect(&segs, allocator, 80, 0, 260, 70);
            },
            't' => {
                try addRect(&segs, allocator, 140, 0, 80, 640);
                try addRect(&segs, allocator, 80, 420, 200, 70);
                try addRect(&segs, allocator, 220, 0, 80, 70);
            },
            'u' => {
                try addRect(&segs, allocator, 80, 60, 80, 420);
                try addRect(&segs, allocator, 360, 0, 80, 480);
                try addRect(&segs, allocator, 80, 0, 360, 70);
            },
            'v' => {
                try addPolygon(&segs, allocator, &.{
                    Point.init(60, 480), Point.init(230, 0), Point.init(290, 0),
                    Point.init(460, 480), Point.init(390, 480), Point.init(260, 80),
                    Point.init(130, 480),
                });
            },
            'w' => {
                try addPolygon(&segs, allocator, &.{
                    Point.init(40, 480), Point.init(170, 0), Point.init(220, 0),
                    Point.init(340, 340), Point.init(460, 0), Point.init(510, 0),
                    Point.init(640, 480), Point.init(570, 480), Point.init(480, 100),
                    Point.init(370, 420), Point.init(310, 420), Point.init(210, 100),
                    Point.init(110, 480),
                });
            },
            'x' => {
                try addPolygon(&segs, allocator, &.{
                    Point.init(80, 480), Point.init(250, 240), Point.init(420, 480),
                    Point.init(480, 480), Point.init(300, 240), Point.init(480, 0),
                    Point.init(420, 0), Point.init(250, 240), Point.init(80, 0),
                    Point.init(20, 0), Point.init(200, 240), Point.init(20, 480),
                });
            },
            'y' => {
                try addPolygon(&segs, allocator, &.{
                    Point.init(60, 480), Point.init(230, 120), Point.init(400, 480),
                    Point.init(330, 480), Point.init(230, 220), Point.init(130, 480),
                });
                try addPolygon(&segs, allocator, &.{
                    Point.init(200, 160), Point.init(280, 160), Point.init(160, -180),
                    Point.init(80, -180),
                });
            },
            'z' => {
                try addRect(&segs, allocator, 80, 410, 340, 70);
                try addRect(&segs, allocator, 80, 0, 340, 70);
                try addPolygon(&segs, allocator, &.{
                    Point.init(360, 410), Point.init(100, 70), Point.init(160, 70),
                    Point.init(420, 410),
                });
            },
            '_' => {
                try addRect(&segs, allocator, 40, -100, 480, 80);
            },
            '+' => {
                try addRect(&segs, allocator, 220, 100, 80, 480);
                try addRect(&segs, allocator, 80, 300, 360, 80);
            },
            '=' => {
                try addRect(&segs, allocator, 80, 380, 360, 70);
                try addRect(&segs, allocator, 80, 200, 360, 70);
            },
            '<' => {
                try addPolygon(&segs, allocator, &.{
                    Point.init(400, 560), Point.init(120, 340), Point.init(400, 120),
                    Point.init(350, 70), Point.init(60, 340), Point.init(350, 610),
                });
            },
            '>' => {
                try addPolygon(&segs, allocator, &.{
                    Point.init(120, 560), Point.init(400, 340), Point.init(120, 120),
                    Point.init(170, 70), Point.init(460, 340), Point.init(170, 610),
                });
            },
            '%' => {
                try addPolygon(&segs, allocator, &.{
                    Point.init(100, 0), Point.init(420, 700), Point.init(480, 700),
                    Point.init(160, 0),
                });
                try addRect(&segs, allocator, 120, 500, 100, 100);
                try addRect(&segs, allocator, 340, 80, 100, 100);
            },
            '&' => {
                try addRect(&segs, allocator, 120, 0, 280, 80);
                try addRect(&segs, allocator, 80, 40, 80, 260);
                try addRect(&segs, allocator, 120, 270, 200, 80);
                try addRect(&segs, allocator, 240, 320, 80, 240);
                try addRect(&segs, allocator, 160, 560, 140, 80);
                try addRect(&segs, allocator, 120, 350, 80, 240);
            },
            '"' => {
                try addRect(&segs, allocator, 140, 440, 60, 220);
                try addRect(&segs, allocator, 260, 440, 60, 220);
            },
            '\'' => {
                try addRect(&segs, allocator, 180, 440, 60, 220);
            },
            '[' => {
                try addRect(&segs, allocator, 140, -100, 80, 800);
                try addRect(&segs, allocator, 220, 620, 140, 80);
                try addRect(&segs, allocator, 220, -100, 140, 80);
            },
            ']' => {
                try addRect(&segs, allocator, 260, -100, 80, 800);
                try addRect(&segs, allocator, 120, 620, 140, 80);
                try addRect(&segs, allocator, 120, -100, 140, 80);
            },
            else => {
                if (ch >= 33 and ch <= 126) {
                    const ch_w = w * 0.7;
                    const ch_h: f64 = if (ch >= 'a' and ch <= 'z') 480.0 else 680.0;
                    const y_base: f64 = if (ch == 'g' or ch == 'p' or ch == 'q' or ch == 'y' or ch == 'j') -160.0 else 0.0;
                    try addRect(&segs, allocator, (w - ch_w) * 0.5, y_base, ch_w, ch_h);
                }
            },
        }

        return GlyphOutline{
            .advance = w,
            .segments = try segs.toOwnedSlice(allocator),
        };
    }

    fn addRect(segs: *std.ArrayList(Segment), alloc: std.mem.Allocator, x: f64, y: f64, w: f64, h: f64) !void {
        const p0 = Point.init(x, y);
        const p1 = Point.init(x + w, y);
        const p2 = Point.init(x + w, y + h);
        const p3 = Point.init(x, y + h);

        try segs.append(alloc, Segment.init(p0, p1));
        try segs.append(alloc, Segment.init(p1, p2));
        try segs.append(alloc, Segment.init(p2, p3));
        try segs.append(alloc, Segment.init(p3, p0));
    }

    fn addPolygon(segs: *std.ArrayList(Segment), alloc: std.mem.Allocator, pts: []const Point) !void {
        if (pts.len < 3) return;
        for (0..pts.len) |i| {
            const next_i = (i + 1) % pts.len;
            try segs.append(alloc, Segment.init(pts[i], pts[next_i]));
        }
    }
};

test "standard font glyph outline" {
    const glyph = try StandardFont.getGlyph('H', std.testing.allocator);
    defer std.testing.allocator.free(glyph.segments);

    try std.testing.expect(glyph.segments.len > 0);
    try std.testing.expectEqual(@as(f64, 600.0), glyph.advance);
}
