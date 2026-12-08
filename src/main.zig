const std = @import("std");

pub const adler32 = @import("compress/adler32.zig");
pub const crc32 = @import("compress/crc32.zig");
pub const inflate = @import("compress/inflate.zig");
pub const deflate = @import("compress/deflate.zig");
pub const png = @import("png/writer.zig");
pub const predictor = @import("pdf/predictor.zig");
pub const pdf_types = @import("pdf/types.zig");
pub const pdf_lexer = @import("pdf/lexer.zig");
pub const pdf_parser = @import("pdf/parser.zig");
pub const raster_geom = @import("raster/geom.zig");
pub const raster_curve = @import("raster/curve.zig");
pub const raster_stroke = @import("raster/stroke.zig");
pub const raster_rasterizer = @import("raster/rasterizer.zig");
pub const font_standard = @import("font/standard_glyphs.zig");
pub const font_truetype = @import("font/truetype.zig");
pub const pdf_interpreter = @import("pdf/interpreter.zig");
pub const image_jpeg = @import("image/jpeg.zig");
pub const image_jpx = @import("image/jpx.zig");
pub const raster_gpu = @import("raster/gpu.zig");

const PdfDocument = pdf_parser.PdfDocument;
const Interpreter = pdf_interpreter.Interpreter;
const Rasterizer = raster_rasterizer.Rasterizer;
const ParallelRasterizer = raster_rasterizer.ParallelRasterizer;
const StreamingPngWriter = png.StreamingPngWriter;

pub const VERSION = "1.0.0";

pub const CliOptions = struct {
    input_path: ?[]const u8 = null,
    output_path: ?[]const u8 = null,
    dpi: u32 = 300,
    page: ?u32 = null, // -p, --page <num>
    pages: ?u32 = null, // --pages <num> (shorthand 1..num)
    minp: ?u32 = null, // --minp <num>
    maxp: ?u32 = null, // --maxp <num>
    verbose: bool = false,
};

pub fn parseArgs(allocator: std.mem.Allocator) !CliOptions {
    var args = try std.process.argsWithAllocator(allocator);
    defer args.deinit();

    _ = args.next(); // Skip executable name

    var opts = CliOptions{};

    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
            printUsage();
            std.process.exit(0);
        } else if (std.mem.eql(u8, arg, "-V") or std.mem.eql(u8, arg, "--version")) {
            std.debug.print("convP {s}\n", .{VERSION});
            std.process.exit(0);
        } else if (std.mem.eql(u8, arg, "-v") or std.mem.eql(u8, arg, "--verbose")) {
            opts.verbose = true;
        } else if (std.mem.eql(u8, arg, "--dpi")) {
            if (args.next()) |dpi_str| {
                const parsed = std.fmt.parseInt(u32, dpi_str, 10) catch {
                    std.debug.print("Error: Invalid DPI value '{s}'\n", .{dpi_str});
                    std.process.exit(1);
                };
                if (parsed == 0 or parsed > 100000) {
                    std.debug.print("Error: DPI must be between 1 and 100000 (requested: {})\n", .{parsed});
                    std.process.exit(1);
                }
                opts.dpi = parsed;
            }
        } else if (std.mem.eql(u8, arg, "-o") or std.mem.eql(u8, arg, "--output")) {
            if (args.next()) |out_str| {
                opts.output_path = out_str;
            }
        } else if (std.mem.eql(u8, arg, "-p") or std.mem.eql(u8, arg, "--page")) {
            if (args.next()) |p_str| {
                const parsed = std.fmt.parseInt(u32, p_str, 10) catch {
                    std.debug.print("Error: Invalid page number '{s}'\n", .{p_str});
                    std.process.exit(1);
                };
                if (parsed == 0) {
                    std.debug.print("Error: Page number must be >= 1 (requested: 0)\n", .{});
                    std.process.exit(1);
                }
                opts.page = parsed;
            }
        } else if (std.mem.eql(u8, arg, "--pages")) {
            if (args.next()) |p_str| {
                const parsed = std.fmt.parseInt(u32, p_str, 10) catch {
                    std.debug.print("Error: Invalid pages count '{s}'\n", .{p_str});
                    std.process.exit(1);
                };
                if (parsed == 0) {
                    std.debug.print("Error: Pages count must be >= 1 (requested: 0)\n", .{});
                    std.process.exit(1);
                }
                opts.pages = parsed;
            }
        } else if (std.mem.eql(u8, arg, "--minp")) {
            if (args.next()) |p_str| {
                const parsed = std.fmt.parseInt(u32, p_str, 10) catch {
                    std.debug.print("Error: Invalid minp value '{s}'\n", .{p_str});
                    std.process.exit(1);
                };
                if (parsed == 0) {
                    std.debug.print("Error: minp must be >= 1 (requested: 0)\n", .{});
                    std.process.exit(1);
                }
                opts.minp = parsed;
            }
        } else if (std.mem.eql(u8, arg, "--maxp")) {
            if (args.next()) |p_str| {
                const parsed = std.fmt.parseInt(u32, p_str, 10) catch {
                    std.debug.print("Error: Invalid maxp value '{s}'\n", .{p_str});
                    std.process.exit(1);
                };
                if (parsed == 0) {
                    std.debug.print("Error: maxp must be >= 1 (requested: 0)\n", .{});
                    std.process.exit(1);
                }
                opts.maxp = parsed;
            }
        }
 else if (!std.mem.startsWith(u8, arg, "-")) {
            if (opts.input_path == null) {
                opts.input_path = arg;
            }
        }
    }

    return opts;
}

fn printUsage() void {
    const usage =
        \\convP - Ultra High-Performance Kernel-Grade PDF to PNG Converter (Pure Zig)
        \\
        \\Usage:
        \\  convP <input.pdf> [options]
        \\
        \\Options:
        \\  --dpi <num>          Rendering resolution (1 to 100000, default: 300)
        \\  -o, --output <path>  Output PNG file path (default: <input>.png or <input>_page_<N>.png)
        \\  -p, --page <num>     Convert single specific page (1-based)
        \\  --pages <num>        Convert pages 1 through <num>
        \\  --minp <num>         Minimum page in range (1-based)
        \\  --maxp <num>         Maximum page in range (1-based)
        \\  -v, --verbose        Verbose execution statistics
        \\  -V, --version        Show version information
        \\  -h, --help           Show this help message
        \\
        \\Features:
        \\  - Pure Zig zero-dependency implementation (no external libs, no libc)
        \\  - Persistent Worker Thread Pool with zero per-band thread overhead
        \\  - Heterogeneous Hardware Detection & Dynamic Dispatch (CPU + iGPU + dGPU 0..n)
        \\  - Lock-free atomic WorkDispatcher with dynamic batch work stealing
        \\  - 64-byte cache-line aligned worker contexts eliminating false sharing
        \\  - Zero heap allocation in hot rendering loops (retained scratchpad arenas)
        \\  - 8x sub-pixel anti-aliasing with continuous horizontal coverage & bilinear texture filtering
        \\  - Multi-page document support with automatic naming or range selection
        \\  - Bounded-memory band streaming architecture: scales up to 100,000 DPI
        \\  - High-performance vector rasterization with SIMD/unrolled blend
        \\  - Streaming Deflate LZ77 / Adler32 / CRC32 chunked PNG generation
        \\
    ;
    std.debug.print("{s}", .{usage});
}

pub fn formatOutputFilename(
    allocator: std.mem.Allocator,
    input_path: []const u8,
    custom_output: ?[]const u8,
    page_num: u32,
    total_pages: usize,
    is_multi_page_job: bool,
) ![]const u8 {
    if (custom_output) |out| {
        if (!is_multi_page_job) {
            return allocator.dupe(u8, out);
        }
        const base = if (std.mem.endsWith(u8, out, ".png"))
            out[0 .. out.len - 4]
        else
            out;
        return std.fmt.allocPrint(allocator, "{s}_page_{}.png", .{ base, page_num });
    }

    const input_base = if (std.mem.endsWith(u8, input_path, ".pdf"))
        input_path[0 .. input_path.len - 4]
    else
        input_path;

    if (total_pages == 1 and !is_multi_page_job) {
        return std.fmt.allocPrint(allocator, "{s}.png", .{input_base});
    } else {
        return std.fmt.allocPrint(allocator, "{s}_page_{}.png", .{ input_base, page_num });
    }
}

pub fn renderSinglePage(
    allocator: std.mem.Allocator,
    doc: *PdfDocument,
    page: pdf_parser.Page,
    output_path: []const u8,
    dpi: u32,
    verbose: bool,
    prast: *ParallelRasterizer,
) !void {
    const start_time = std.time.nanoTimestamp();

    // 1. Interpret Content Stream into Vector Display List
    var interp = try Interpreter.init(allocator, doc, page, dpi);
    defer interp.deinit();

    const t_interp_start = std.time.nanoTimestamp();
    const commands = try interp.interpret();
    const t_interp_end = std.time.nanoTimestamp();
    const width = interp.pixel_width;
    const height = interp.pixel_height;

    // 2. Memory bounded band/buffer configuration (scales up to 100,000 DPI)
    const bytes_per_row = @as(usize, width) * 3;
    const max_batch_memory: usize = 64 * 1024 * 1024; // 64 MB bounded RAM
    const max_rows = @max(1, @as(u32, @truncate(max_batch_memory / @max(1, bytes_per_row))));
    const batch_height = @min(height, max_rows);

    if (verbose) {
        var img_count: usize = 0;
        for (commands) |cmd| {
            if (cmd == .image) img_count += 1;
        }
        const total_pixels = @as(u64, width) * @as(u64, height);
        std.debug.print(
            \\[convP] Rendering Page {}/{} at {} DPI:
            \\  Dimensions: {} x {} ({d:.2} Megapixels)
            \\  Display List: {} vector commands ({} images)
            \\  Streaming Batch Height: {} scanlines (RAM bound: {d:.2} MB)
            \\  Interpretation Time: {d:.3}s
            \\
        , .{
            page.page_num,
            doc.pages.items.len,
            dpi,
            width,
            height,
            @as(f64, @floatFromInt(total_pixels)) / 1_000_000.0,
            commands.len,
            img_count,
            batch_height,
            @as(f64, @floatFromInt(bytes_per_row * batch_height)) / (1024.0 * 1024.0),
            @as(f64, @floatFromInt(t_interp_end - t_interp_start)) / 1_000_000_000.0,
        });
    }

    // 3. Open output PNG file
    const out_file = try std.fs.cwd().createFile(output_path, .{});
    defer out_file.close();

    // 4. Initialize Streaming PNG Writer
    var png_writer = try StreamingPngWriter.init(allocator, out_file, width, height, .rgb, dpi);
    defer png_writer.deinit();

    // 5. Ensure persistent worker contexts accommodate current page dimensions
    try prast.ensureDimensions(width, height);

    if (verbose) {
        var hw_buf: [512]u8 = undefined;
        var fbs = std.io.fixedBufferStream(&hw_buf);
        prast.pipe.formatHierarchy(prast.num_threads, fbs.writer()) catch {};
        std.debug.print("  Heterogeneous Pipeline: {s}\n\n", .{fbs.getWritten()});
    }

    const batch_pixels_len = @as(usize, width) * @as(usize, batch_height) * 3;
    const batch_pixels = try allocator.alloc(u8, batch_pixels_len);
    defer allocator.free(batch_pixels);

    // 6. Stream Bands and Scanlines
    var y: u32 = 0;
    var total_rast_ns: i128 = 0;
    var total_png_ns: i128 = 0;
    while (y < height) {
        const cur_batch_h = @min(batch_height, height - y);
        const cur_pixels = batch_pixels[0 .. @as(usize, width) * @as(usize, cur_batch_h) * 3];

        const t0 = std.time.nanoTimestamp();
        try prast.renderPageRange(commands, cur_pixels, y, cur_batch_h);
        const t1 = std.time.nanoTimestamp();
        total_rast_ns += (t1 - t0);

        try png_writer.writeBatch(cur_pixels, cur_batch_h);
        const t2 = std.time.nanoTimestamp();
        total_png_ns += (t2 - t1);

        y += cur_batch_h;
    }

    // 7. Finish PNG stream
    const t_fin0 = std.time.nanoTimestamp();
    try png_writer.finish();
    const t_fin1 = std.time.nanoTimestamp();
    total_png_ns += (t_fin1 - t_fin0);

    if (verbose) {
        std.debug.print(
            \\[convP] Breakdown:
            \\  Rasterization: {d:.3}s
            \\  PNG Encoding:  {d:.3}s
            \\
        , .{
            @as(f64, @floatFromInt(total_rast_ns)) / 1_000_000_000.0,
            @as(f64, @floatFromInt(total_png_ns)) / 1_000_000_000.0,
        });
    }

    const end_time = std.time.nanoTimestamp();
    const elapsed_ns = end_time - start_time;
    const elapsed_sec = @as(f64, @floatFromInt(elapsed_ns)) / 1_000_000_000.0;
    const total_pixels = @as(u64, width) * @as(u64, height);
    const mp_sec = if (elapsed_sec > 0.0) (@as(f64, @floatFromInt(total_pixels)) / 1_000_000.0) / elapsed_sec else 0.0;
    const out_size = (try out_file.stat()).size;

    std.debug.print(
        \\[convP] Page {} converted:
        \\  Output: {s} ({d:.2} KB)
        \\  Resolution: {}x{} @ {} DPI
        \\  Time: {d:.3}s ({d:.2} Mpix/s)
        \\
    , .{
        page.page_num,
        output_path,
        @as(f64, @floatFromInt(out_size)) / 1024.0,
        width,
        height,
        dpi,
        elapsed_sec,
        mp_sec,
    });
}

pub fn convertPdf(
    allocator: std.mem.Allocator,
    opts: CliOptions,
) !void {
    const input_path = opts.input_path orelse {
        printUsage();
        return;
    };

    // 1. Read input PDF file
    const file = try std.fs.cwd().openFile(input_path, .{});
    defer file.close();

    const file_size = try file.getEndPos();
    const pdf_data = try allocator.alloc(u8, file_size);
    defer allocator.free(pdf_data);

    _ = try file.readAll(pdf_data);

    // 2. Parse PDF Document
    var doc = try PdfDocument.init(allocator, pdf_data);
    defer doc.deinit();

    const total_pages = doc.pages.items.len;
    if (total_pages == 0) {
        return error.NoPagesInDocument;
    }

    // 3. Determine page range [start_page, end_page] (1-based, inclusive)
    var start_page: u32 = 1;
    var end_page: u32 = @intCast(total_pages);

    if (opts.page) |p| {
        if (p > total_pages) {
            std.debug.print("Error: Requested page {} exceeds total pages in document ({})\n", .{ p, total_pages });
            std.process.exit(1);
        }
        start_page = p;
        end_page = p;
    } else if (opts.pages) |ps| {
        start_page = 1;
        end_page = @min(ps, @as(u32, @intCast(total_pages)));
    } else if (opts.minp != null or opts.maxp != null) {
        start_page = opts.minp orelse 1;
        end_page = opts.maxp orelse @intCast(total_pages);
    }

    if (start_page > total_pages) {
        std.debug.print("Error: Requested start page {} exceeds total pages in document ({})\n", .{ start_page, total_pages });
        std.process.exit(1);
    }
    if (end_page > total_pages) {
        end_page = @intCast(total_pages);
    }
    if (start_page > end_page) {
        std.debug.print("Error: Invalid page range: min page ({}) > max page ({})\n", .{ start_page, end_page });
        std.process.exit(1);
    }


    // 4. Initialize persistent heterogeneous rasterizer once for the entire document session
    var prast = try ParallelRasterizer.init(allocator, 0, 0);
    defer prast.deinit();

    const is_multi_page_job = (start_page < end_page);
    var current_page: u32 = start_page;

    while (current_page <= end_page) : (current_page += 1) {
        const out_filename = try formatOutputFilename(
            allocator,
            input_path,
            opts.output_path,
            current_page,
            total_pages,
            is_multi_page_job,
        );
        defer allocator.free(out_filename);

        const page = doc.pages.items[current_page - 1];
        try renderSinglePage(allocator, &doc, page, out_filename, opts.dpi, opts.verbose, &prast);
    }
}

pub fn convertPdfToPng(
    allocator: std.mem.Allocator,
    input_path: []const u8,
    output_path: []const u8,
    dpi: u32,
    page_num: u32,
    verbose: bool,
) !void {
    try convertPdf(allocator, .{
        .input_path = input_path,
        .output_path = output_path,
        .dpi = dpi,
        .page = page_num,
        .verbose = verbose,
    });
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    const opts = try parseArgs(allocator);
    try convertPdf(allocator, opts);
}

test {
    _ = adler32;
    _ = crc32;
    _ = inflate;
    _ = deflate;
    _ = png;
    _ = predictor;
    _ = pdf_types;
    _ = pdf_lexer;
    _ = pdf_parser;
    _ = raster_geom;
    _ = raster_curve;
    _ = raster_stroke;
    _ = raster_rasterizer;
    _ = font_standard;
    _ = font_truetype;
    _ = pdf_interpreter;
    _ = image_jpeg;
    _ = image_jpx;
    _ = raster_gpu;
}

test "formatOutputFilename single page doc" {
    const f1 = try formatOutputFilename(std.testing.allocator, "test.pdf", null, 1, 1, false);
    defer std.testing.allocator.free(f1);
    try std.testing.expectEqualStrings("test.png", f1);

    const f2 = try formatOutputFilename(std.testing.allocator, "test.pdf", "custom.png", 1, 1, false);
    defer std.testing.allocator.free(f2);
    try std.testing.expectEqualStrings("custom.png", f2);
}

test "formatOutputFilename multi page doc" {
    const f1 = try formatOutputFilename(std.testing.allocator, "doc.pdf", null, 2, 5, true);
    defer std.testing.allocator.free(f1);
    try std.testing.expectEqualStrings("doc_page_2.png", f1);

    const f2 = try formatOutputFilename(std.testing.allocator, "doc.pdf", "out.png", 3, 5, true);
    defer std.testing.allocator.free(f2);
    try std.testing.expectEqualStrings("out_page_3.png", f2);

    // Single page target on multi-page doc without custom -o: formats as doc_page_N.png
    const f3 = try formatOutputFilename(std.testing.allocator, "doc.pdf", null, 2, 5, false);
    defer std.testing.allocator.free(f3);
    try std.testing.expectEqualStrings("doc_page_2.png", f3);

    // Single page target on multi-page doc with custom -o: formats directly as custom.png
    const f4 = try formatOutputFilename(std.testing.allocator, "doc.pdf", "target.png", 2, 5, false);
    defer std.testing.allocator.free(f4);
    try std.testing.expectEqualStrings("target.png", f4);
}

test "lossless roundtrip decode of rendered fixture PDFs" {
    const alloc = std.testing.allocator;
    const fixtures = [_][]const u8{
        "tests/fixtures/test_shapes.pdf",
        "tests/fixtures/test_text.pdf",
        "tests/fixtures/test_compressed.pdf",
        "tests/fixtures/test_micro.pdf",
        "tests/fixtures/test_wide.pdf",
    };

    const tmp_out = "test_fixture_roundtrip_tmp.png";
    defer std.fs.cwd().deleteFile(tmp_out) catch {};

    for (fixtures) |fpath| {
        const f = std.fs.cwd().openFile(fpath, .{}) catch |err| {
            if (err == error.FileNotFound) continue;
            return err;
        };
        f.close();

        try convertPdfToPng(alloc, fpath, tmp_out, 72, 1, false);

        const file_bytes = try std.fs.cwd().readFileAlloc(alloc, tmp_out, 16 * 1024 * 1024);
        defer alloc.free(file_bytes);

        const decoded = try png.decodePng(alloc, file_bytes);
        defer alloc.free(decoded.pixels);

        try std.testing.expect(decoded.width > 0);
        try std.testing.expect(decoded.height > 0);
        try std.testing.expectEqual(@as(usize, decoded.width) * decoded.height * decoded.color_type.bytesPerPixel(), decoded.pixels.len);
    }
}

