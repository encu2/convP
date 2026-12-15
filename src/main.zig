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

const PdfDocument = pdf_parser.PdfDocument;
const Interpreter = pdf_interpreter.Interpreter;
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
    show_help: bool = false,
    show_version: bool = false,

    pub fn deinit(self: *CliOptions, allocator: std.mem.Allocator) void {
        if (self.input_path) |p| {
            allocator.free(p);
            self.input_path = null;
        }
        if (self.output_path) |p| {
            allocator.free(p);
            self.output_path = null;
        }
    }
};

fn parseU32RangeOption(
    argv: []const []const u8,
    idx: *usize,
    flag: []const u8,
    label: []const u8,
    min_val: u32,
    max_val: u32,
) !u32 {
    if (idx.* + 1 >= argv.len) {
        std.debug.print("Error: Missing value for {s}\n", .{flag});
        return error.MissingOptionValue;
    }
    idx.* += 1;
    const raw = argv[idx.*];
    const parsed = std.fmt.parseInt(u32, raw, 10) catch {
        std.debug.print("Error: Invalid {s} '{s}'\n", .{ label, raw });
        return error.InvalidOptionValue;
    };
    if (parsed < min_val or parsed > max_val) {
        if (max_val == std.math.maxInt(u32)) {
            std.debug.print("Error: {s} must be >= {} (requested: {})\n", .{ label, min_val, parsed });
        } else {
            std.debug.print("Error: {s} must be between {} and {} (requested: {})\n", .{ label, min_val, max_val, parsed });
        }
        return error.InvalidOptionValue;
    }
    return parsed;
}

pub fn parseArgsFromSlice(allocator: std.mem.Allocator, argv: []const []const u8) !CliOptions {
    var opts = CliOptions{};
    errdefer opts.deinit(allocator);

    var end_of_opts = false;
    var i: usize = 0;
    while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        if (!end_of_opts and std.mem.eql(u8, arg, "--")) {
            end_of_opts = true;
            continue;
        }
        if (!end_of_opts and std.mem.startsWith(u8, arg, "-")) {
            if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
                opts.show_help = true;
                return opts;
            } else if (std.mem.eql(u8, arg, "-V") or std.mem.eql(u8, arg, "--version")) {
                opts.show_version = true;
                return opts;
            } else if (std.mem.eql(u8, arg, "-v") or std.mem.eql(u8, arg, "--verbose")) {
                opts.verbose = true;
            } else if (std.mem.eql(u8, arg, "--dpi")) {
                opts.dpi = try parseU32RangeOption(argv, &i, arg, "DPI", 1, 100000);
            } else if (std.mem.eql(u8, arg, "-o") or std.mem.eql(u8, arg, "--output")) {
                if (i + 1 >= argv.len) {
                    std.debug.print("Error: Missing value for {s}\n", .{arg});
                    return error.MissingOptionValue;
                }
                i += 1;
                const duped = try allocator.dupe(u8, argv[i]);
                if (opts.output_path) |prev| allocator.free(prev);
                opts.output_path = duped;
            } else if (std.mem.eql(u8, arg, "-p") or std.mem.eql(u8, arg, "--page")) {
                opts.page = try parseU32RangeOption(argv, &i, arg, "page number", 1, std.math.maxInt(u32));
            } else if (std.mem.eql(u8, arg, "--pages")) {
                opts.pages = try parseU32RangeOption(argv, &i, arg, "pages count", 1, std.math.maxInt(u32));
            } else if (std.mem.eql(u8, arg, "--minp")) {
                opts.minp = try parseU32RangeOption(argv, &i, arg, "minp", 1, std.math.maxInt(u32));
            } else if (std.mem.eql(u8, arg, "--maxp")) {
                opts.maxp = try parseU32RangeOption(argv, &i, arg, "maxp", 1, std.math.maxInt(u32));
            } else {
                std.debug.print("Error: Unknown option '{s}'\n", .{arg});
                return error.UnknownOption;
            }
        } else {
            if (opts.input_path != null) {
                std.debug.print("Error: Unexpected extra argument '{s}'\n", .{arg});
                return error.UnexpectedArgument;
            }
            opts.input_path = try allocator.dupe(u8, arg);
        }
    }

    return opts;
}

pub fn parseArgs(allocator: std.mem.Allocator, args: std.process.Args, arena: std.mem.Allocator) !CliOptions {
    const slice = try args.toSlice(arena);
    const argv = if (slice.len > 1) slice[1..] else slice[0..0];
    // Args.toSlice yields []const [:0]const u8; build temporary []const []const u8 view
    const views = try arena.alloc([]const u8, argv.len);
    for (argv, 0..) |s, idx| views[idx] = s;

    return parseArgsFromSlice(allocator, views);
}

fn writeStdout(io: std.Io, bytes: []const u8) void {
    std.Io.File.stdout().writeStreamingAll(io, bytes) catch {};
}

fn printUsage(io: std.Io) void {
    const usage =
        \\convP - High-Performance Pure Zig PDF to PNG Converter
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
        \\  - Persistent multi-threaded CPU Worker Pool with zero per-band spawn overhead
        \\  - Lock-free atomic WorkDispatcher with dynamic tile stealing
        \\  - 64-byte cache-line aligned worker contexts eliminating false sharing
        \\  - Retained per-worker scratchpad arenas for low-allocation hot scanline loops
        \\  - 8x sub-pixel anti-aliasing with exact coverage blending & bilinear image filtering
        \\  - Built-in Flate/JPEG/JPEG2000 decoders, TrueType & standard vector fonts, axial shadings
        \\  - Multi-page document support with lazy page loading and range selection
        \\  - Bounded-memory band streaming architecture: scales up to 100,000 DPI
        \\  - Parallel lossless Deflate LZ77 / Adler32 / CRC32 chunked PNG generation
        \\
    ;
    writeStdout(io, usage);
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
        return allocator.print("{s}_page_{}.png", .{ base, page_num });
    }

    const input_base = if (std.mem.endsWith(u8, input_path, ".pdf"))
        input_path[0 .. input_path.len - 4]
    else
        input_path;

    if (total_pages == 1 and !is_multi_page_job) {
        return allocator.print("{s}.png", .{input_base});
    } else {
        return allocator.print("{s}_page_{}.png", .{ input_base, page_num });
    }
}

pub fn renderSinglePage(
    allocator: std.mem.Allocator,
    io: std.Io,
    doc: *PdfDocument,
    page: pdf_parser.Page,
    output_path: []const u8,
    dpi: u32,
    verbose: bool,
    prast: *ParallelRasterizer,
    png_pool: ?*png.PngPoolHandle,
) !void {
    const start_time = std.Io.Clock.now(.awake, io);

    // 1. Interpret Content Stream into Vector Display List
    var interp = try Interpreter.init(allocator, doc, page, dpi);
    defer interp.deinit();

    const t_interp_start = std.Io.Clock.now(.awake, io);
    const commands = try interp.interpret();
    const t_interp_end = std.Io.Clock.now(.awake, io);
    const width = interp.pixel_width;
    const height = interp.pixel_height;

    // 2. Memory bounded band/buffer configuration (scales up to 100,000 DPI)
    const bytes_per_row = try std.math.mul(usize, @as(usize, width), 3);
    const max_batch_memory: usize = 64 * 1024 * 1024; // 64 MB bounded RAM
    const max_rows_usize = @max(@as(usize, 1), max_batch_memory / @max(@as(usize, 1), bytes_per_row));
    const max_rows: u32 = @intCast(@min(max_rows_usize, @as(usize, std.math.maxInt(u32))));
    const batch_height = @min(height, max_rows);
    const batch_pixels_len = try std.math.mul(usize, bytes_per_row, @as(usize, batch_height));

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
            @as(f64, @floatFromInt(batch_pixels_len)) / (1024.0 * 1024.0),
            @as(f64, @floatFromInt(t_interp_start.durationTo(t_interp_end).nanoseconds)) / 1_000_000_000.0,
        });
    }

    // 3. Open output PNG file
    const out_file = try std.Io.Dir.cwd().createFile(io, output_path, .{});
    defer out_file.close(io);

    // 4. Initialize Streaming PNG Writer (reusing session worker pool if provided)
    var png_writer = try StreamingPngWriter.initWithPool(allocator, io, out_file, width, height, .rgb, dpi, png_pool);
    defer png_writer.deinit();

    // 5. Ensure persistent worker contexts accommodate current page dimensions
    try prast.ensureDimensions(width, height);

    if (verbose) {
        std.debug.print("  Worker Pool: {} CPU threads\n\n", .{prast.num_threads});
    }

    const batch_pixels = try allocator.alloc(u8, batch_pixels_len);
    defer allocator.free(batch_pixels);

    // 6. Stream Bands and Scanlines
    var y: u32 = 0;
    var total_rast_ns: i128 = 0;
    var total_png_ns: i128 = 0;
    while (y < height) {
        const cur_batch_h = @min(batch_height, height - y);
        const cur_pixels = batch_pixels[0 .. @as(usize, width) * @as(usize, cur_batch_h) * 3];

        const t0 = std.Io.Clock.now(.awake, io);
        try prast.renderPageRange(commands, cur_pixels, y, cur_batch_h);
        const t1 = std.Io.Clock.now(.awake, io);
        total_rast_ns += @as(i128, t0.durationTo(t1).nanoseconds);

        try png_writer.writeBatch(cur_pixels, cur_batch_h);
        const t2 = std.Io.Clock.now(.awake, io);
        total_png_ns += @as(i128, t1.durationTo(t2).nanoseconds);

        y += cur_batch_h;
    }

    // 7. Finish PNG stream
    const t_fin0 = std.Io.Clock.now(.awake, io);
    try png_writer.finish();
    const t_fin1 = std.Io.Clock.now(.awake, io);
    total_png_ns += @as(i128, t_fin0.durationTo(t_fin1).nanoseconds);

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

    const end_time = std.Io.Clock.now(.awake, io);
    const elapsed_ns: i128 = @as(i128, start_time.durationTo(end_time).nanoseconds);
    const elapsed_sec = @as(f64, @floatFromInt(elapsed_ns)) / 1_000_000_000.0;
    const total_pixels = @as(u64, width) * @as(u64, height);
    const mp_sec = if (elapsed_sec > 0.0) (@as(f64, @floatFromInt(total_pixels)) / 1_000_000.0) / elapsed_sec else 0.0;
    const out_size = png_writer.bytes_written;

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

fn readInputFile(allocator: std.mem.Allocator, io: std.Io, input_path: []const u8) ![]u8 {
    const file = try std.Io.Dir.cwd().openFile(io, input_path, .{ .allow_directory = false });
    defer file.close(io);

    if (file.stat(io)) |file_stat| {
        if (file_stat.kind == .file and file_stat.size > 0) {
            const file_size = std.math.cast(usize, file_stat.size) orelse return error.FileTooBig;
            const buf = try allocator.alloc(u8, file_size);
            if (file.readPositionalAll(io, buf, 0)) |bytes_read| {
                if (bytes_read == file_size) return buf;
                return allocator.realloc(buf, bytes_read) catch |err| {
                    allocator.free(buf);
                    return err;
                };
            } else |err| {
                allocator.free(buf);
                if (err != error.Unseekable) return err;
            }
        }
    } else |err| {
        if (err == error.Canceled) return err;
    }

    var read_buf: [16 * 1024]u8 = undefined;
    var reader = file.readerStreaming(io, &read_buf);
    return reader.interface.allocRemaining(allocator, .unlimited) catch |err| switch (err) {
        error.ReadFailed => return reader.err.?,
        error.OutOfMemory => return error.OutOfMemory,
        error.StreamTooLong => return error.FileTooBig,
    };
}

pub fn convertPdf(
    allocator: std.mem.Allocator,
    io: std.Io,
    opts: CliOptions,
) !void {
    if (opts.dpi == 0 or opts.dpi > 100000) {
        return error.InvalidDpi;
    }
    if (opts.page) |p| {
        if (p == 0) return error.InvalidPageNumber;
    }
    if (opts.pages) |ps| {
        if (ps == 0) return error.InvalidPageNumber;
    }
    if (opts.minp) |mp| {
        if (mp == 0) return error.InvalidPageNumber;
    }
    if (opts.maxp) |xp| {
        if (xp == 0) return error.InvalidPageNumber;
    }

    const input_path = opts.input_path orelse {
        printUsage(io);
        return;
    };

    // 1. Read input PDF file (fast single-alloc for regular files, streaming fallback for pipes/FIFOs)
    const pdf_data = try readInputFile(allocator, io, input_path);
    defer allocator.free(pdf_data);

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
            return error.PageOutOfRange;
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
        return error.PageOutOfRange;
    }
    if (end_page > total_pages) {
        end_page = @intCast(total_pages);
    }
    if (start_page > end_page) {
        std.debug.print("Error: Invalid page range: min page ({}) > max page ({})\n", .{ start_page, end_page });
        return error.InvalidPageRange;
    }

    // 4. Initialize persistent CPU rasterizer & reusable PNG worker pool once for the entire session
    var prast = try ParallelRasterizer.init(allocator, io, 0, 0);
    defer prast.deinit();

    var png_pool = png.PngPoolHandle{};
    defer png_pool.deinit();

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
        try renderSinglePage(allocator, io, &doc, page, out_filename, opts.dpi, opts.verbose, &prast, &png_pool);
    }
}

pub fn convertPdfToPng(
    allocator: std.mem.Allocator,
    io: std.Io,
    input_path: []const u8,
    output_path: []const u8,
    dpi: u32,
    page_num: u32,
    verbose: bool,
) !void {
    if (page_num == 0) return error.InvalidPageNumber;
    try convertPdf(allocator, io, .{
        .input_path = input_path,
        .output_path = output_path,
        .dpi = dpi,
        .page = page_num,
        .verbose = verbose,
    });
}

fn runCli(allocator: std.mem.Allocator, io: std.Io, args: std.process.Args, arena: std.mem.Allocator) !void {
    var opts = try parseArgs(allocator, args, arena);
    defer opts.deinit(allocator);

    if (opts.show_help) {
        printUsage(io);
        return;
    }
    if (opts.show_version) {
        writeStdout(io, "convP " ++ VERSION ++ "\n");
        return;
    }

    try convertPdf(allocator, io, opts);
}

pub fn main(init: std.process.Init) u8 {
    const allocator = init.gpa;
    const io = init.io;
    const arena = init.arena.allocator();
    const args = init.minimal.args;

    runCli(allocator, io, args, arena) catch |err| {
        switch (err) {
            error.UnknownOption,
            error.UnexpectedArgument,
            error.MissingOptionValue,
            error.InvalidOptionValue,
            error.PageOutOfRange,
            error.InvalidPageRange,
            => {}, // Detailed message already printed to stderr
            error.EncryptedPdfUnsupported => {
                std.debug.print("Error: Encrypted PDF files are not supported\n", .{});
            },
            else => {
                std.debug.print("Error: {s}\n", .{@errorName(err)});
            },
        }
        return 1;
    };

    return 0;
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
    const io = std.testing.io;
    const fixture_names = [_][]const u8{
        "test_shapes.pdf",
        "test_text.pdf",
        "test_compressed.pdf",
        "test_micro.pdf",
        "test_wide.pdf",
        "test_multipage.pdf",
    };

    const tmp_out = "test_fixture_roundtrip_tmp.png";
    defer std.Io.Dir.cwd().deleteFile(io, tmp_out) catch {};

    var tested: usize = 0;
    for (fixture_names) |name| {
        const bundled = try alloc.print("tests/fixtures/{s}", .{name});
        defer alloc.free(bundled);

        const resolved_path: []const u8 = blk: {
            if (std.Io.Dir.cwd().openFile(io, bundled, .{})) |f| {
                f.close(io);
                break :blk bundled;
            } else |_| {}
            if (std.Io.Dir.cwd().openFile(io, name, .{})) |f| {
                f.close(io);
                break :blk name;
            } else |err| {
                if (err == error.FileNotFound) continue;
                return err;
            }
        };

        tested += 1;

        // Determine page count so multi-page fixtures verify EVERY page
        const pdf_bytes = try std.Io.Dir.cwd().readFileAlloc(io, resolved_path, alloc, .limited(32 * 1024 * 1024));
        defer alloc.free(pdf_bytes);
        var doc = try PdfDocument.init(alloc, pdf_bytes);
        const page_count = doc.pages.items.len;
        doc.deinit();

        for (1..page_count + 1) |pnum| {
            try convertPdfToPng(alloc, io, resolved_path, tmp_out, 72, @intCast(pnum), false);

            const file_bytes = try std.Io.Dir.cwd().readFileAlloc(io, tmp_out, alloc, .limited(16 * 1024 * 1024));
            defer alloc.free(file_bytes);

            const decoded = try png.decodePng(alloc, file_bytes);
            defer alloc.free(decoded.pixels);

            try std.testing.expect(decoded.width > 0);
            try std.testing.expect(decoded.height > 0);
            try std.testing.expectEqual(@as(usize, decoded.width) * decoded.height * decoded.color_type.bytesPerPixel(), decoded.pixels.len);
        }
    }
    try std.testing.expectEqual(fixture_names.len, tested);
}

test "CLI argument validation and convertPdfToPng page_num=0 rejection" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    // Unknown flags must be rejected
    try std.testing.expectError(error.UnknownOption, parseArgsFromSlice(alloc, &.{ "in.pdf", "--bogus" }));
    try std.testing.expectError(error.UnknownOption, parseArgsFromSlice(alloc, &.{"-z"}));

    // Extra positional args must be rejected
    try std.testing.expectError(error.UnexpectedArgument, parseArgsFromSlice(alloc, &.{ "a.pdf", "b.pdf" }));

    // Missing / invalid numeric values must be rejected
    try std.testing.expectError(error.MissingOptionValue, parseArgsFromSlice(alloc, &.{ "a.pdf", "--dpi" }));
    try std.testing.expectError(error.MissingOptionValue, parseArgsFromSlice(alloc, &.{ "a.pdf", "-o" }));
    try std.testing.expectError(error.InvalidOptionValue, parseArgsFromSlice(alloc, &.{ "a.pdf", "--dpi", "0" }));
    try std.testing.expectError(error.InvalidOptionValue, parseArgsFromSlice(alloc, &.{ "a.pdf", "--dpi", "100001" }));
    try std.testing.expectError(error.InvalidOptionValue, parseArgsFromSlice(alloc, &.{ "a.pdf", "--page", "0" }));
    try std.testing.expectError(error.InvalidOptionValue, parseArgsFromSlice(alloc, &.{ "a.pdf", "--pages", "0" }));
    try std.testing.expectError(error.InvalidOptionValue, parseArgsFromSlice(alloc, &.{ "a.pdf", "--minp", "0" }));
    try std.testing.expectError(error.InvalidOptionValue, parseArgsFromSlice(alloc, &.{ "a.pdf", "--maxp", "0" }));

    // --help and --version set flags cleanly without calling exit()
    {
        var h = try parseArgsFromSlice(alloc, &.{"--help"});
        defer h.deinit(alloc);
        try std.testing.expect(h.show_help);
        try std.testing.expect(!h.show_version);
    }
    {
        var v = try parseArgsFromSlice(alloc, &.{"-V"});
        defer v.deinit(alloc);
        try std.testing.expect(v.show_version);
        try std.testing.expect(!v.show_help);
    }

    // Valid combined options
    {
        var opts = try parseArgsFromSlice(alloc, &.{ "in.pdf", "--dpi", "150", "-o", "out.png", "--minp", "2", "--maxp", "4", "-v" });
        defer opts.deinit(alloc);
        try std.testing.expectEqualStrings("in.pdf", opts.input_path.?);
        try std.testing.expectEqualStrings("out.png", opts.output_path.?);
        try std.testing.expectEqual(@as(u32, 150), opts.dpi);
        try std.testing.expectEqual(@as(?u32, 2), opts.minp);
        try std.testing.expectEqual(@as(?u32, 4), opts.maxp);
        try std.testing.expect(opts.verbose);
    }

    // convertPdfToPng must reject page_num == 0 instead of underflowing (0 - 1)
    try std.testing.expectError(error.InvalidPageNumber, convertPdfToPng(alloc, io, "nonexistent.pdf", "out.png", 72, 0, false));
    try std.testing.expectError(error.InvalidDpi, convertPdf(alloc, io, .{ .input_path = "nonexistent.pdf", .dpi = 0 }));
}

test "multi-page rendering does not accumulate stream/image buffers in doc.arena" {
    const alloc = std.testing.allocator;

    // Build a 4-page synthetic PDF where every page has a 64 KB compressed image XObject + inline image
    const raw_img = try alloc.alloc(u8, 64 * 1024);
    defer alloc.free(raw_img);
    @memset(raw_img, 0x55);

    var compressed: std.ArrayList(u8) = .empty;
    defer compressed.deinit(alloc);
    const DeflateCb = struct {
        list: *std.ArrayList(u8),
        a: std.mem.Allocator,
        fn write(ctx: *anyopaque, chunk: []const u8) anyerror!void {
            const c: *@This() = @ptrCast(@alignCast(ctx));
            try c.list.appendSlice(c.a, chunk);
        }
    };
    var cb = DeflateCb{ .list = &compressed, .a = alloc };
    var chunk_buf: [4096]u8 = undefined;
    var comp = try deflate.StreamingDeflate.init(alloc, &chunk_buf, DeflateCb.write, &cb);
    defer comp.deinit(alloc);
    try comp.update(raw_img);
    try comp.finish();

    const page_stream = "q 20 0 0 20 0 0 cm /Im0 Do Q BI /W 2 /H 1 /CS /RGB /BPC 8 ID \xff\x00\x00\x00\xff\x00 EI\n";
    const img_obj = try alloc.print(
        "<< /Type /XObject /Subtype /Image /Width 256 /Height 256 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /FlateDecode /Length {d} >>\nstream\n{s}\nendstream",
        .{ compressed.items.len, compressed.items },
    );
    defer alloc.free(img_obj);
    const content_obj = try alloc.print("<< /Length {d} >>\nstream\n{s}endstream", .{ page_stream.len, page_stream });
    defer alloc.free(content_obj);

    const objs = [_][]const u8{
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [3 0 R 4 0 R 5 0 R 6 0 R] /Count 4 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Resources << /XObject << /Im0 8 0 R >> >> /Contents 7 0 R >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Resources << /XObject << /Im0 8 0 R >> >> /Contents 7 0 R >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Resources << /XObject << /Im0 8 0 R >> >> /Contents 7 0 R >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Resources << /XObject << /Im0 8 0 R >> >> /Contents 7 0 R >>",
        content_obj,
        img_obj,
    };

    var pdf_buf: std.ArrayList(u8) = .empty;
    defer pdf_buf.deinit(alloc);
    try pdf_buf.appendSlice(alloc, "%PDF-1.4\n");
    var offsets: [objs.len]usize = undefined;
    for (objs, 0..) |body, idx| {
        offsets[idx] = pdf_buf.items.len;
        const header = try alloc.print("{d} 0 obj\n", .{idx + 1});
        defer alloc.free(header);
        try pdf_buf.appendSlice(alloc, header);
        try pdf_buf.appendSlice(alloc, body);
        try pdf_buf.appendSlice(alloc, "\nendobj\n");
    }
    const xref_off = pdf_buf.items.len;
    const xref_hdr = try alloc.print("xref\n0 {d}\n0000000000 65535 f \n", .{objs.len + 1});
    defer alloc.free(xref_hdr);
    try pdf_buf.appendSlice(alloc, xref_hdr);
    for (offsets) |off| {
        const line = try alloc.print("{d:0>10} 00000 n \n", .{off});
        defer alloc.free(line);
        try pdf_buf.appendSlice(alloc, line);
    }
    const trailer = try alloc.print("trailer\n<< /Size {d} /Root 1 0 R >>\nstartxref\n{d}\n%%EOF\n", .{ objs.len + 1, xref_off });
    defer alloc.free(trailer);
    try pdf_buf.appendSlice(alloc, trailer);

    var doc = try PdfDocument.init(alloc, pdf_buf.items);
    defer doc.deinit();

    // Render page 1 once (caches parsed indirect object headers), then measure doc.arena across pages 2..4
    {
        var interp1 = try Interpreter.init(alloc, &doc, doc.pages.items[0], 72);
        defer interp1.deinit();
        const cmds = try interp1.interpret();
        try std.testing.expectEqual(@as(usize, 2), cmds.len);
    }
    const cap_after_p1 = doc.arena.queryCapacity();
    // 64 KB decompressed image must NOT have landed in doc.arena!
    try std.testing.expect(cap_after_p1 < 32 * 1024);

    for (1..4) |pi| {
        var interp = try Interpreter.init(alloc, &doc, doc.pages.items[pi], 72);
        defer interp.deinit();
        const cmds = try interp.interpret();
        try std.testing.expectEqual(@as(usize, 2), cmds.len);
    }
    const cap_after_p4 = doc.arena.queryCapacity();
    // doc.arena MUST stay completely flat across subsequent pages!
    try std.testing.expectEqual(cap_after_p1, cap_after_p4);
}

test "truncated and non-PDF bytes fail closed" {
    const alloc = std.testing.allocator;
    const cases = [_][]const u8{
        "",
        "NOT A PDF AT ALL",
        "%PDF-1.4\n1 0 obj\n<< >>\nendobj\n",
    };
    for (cases) |bytes| {
        try std.testing.expectError(error.MissingStartXRef, PdfDocument.init(alloc, bytes));
    }
}

test "readInputFile rejects directories and handles empty regular files" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    try std.testing.expectError(error.IsDir, readInputFile(alloc, io, "."));

    const tmp_empty = "test_empty_input_tmp.pdf";
    {
        const f = try std.Io.Dir.cwd().createFile(io, tmp_empty, .{});
        f.close(io);
    }
    defer std.Io.Dir.cwd().deleteFile(io, tmp_empty) catch {};

    const bytes = try readInputFile(alloc, io, tmp_empty);
    defer alloc.free(bytes);
    try std.testing.expectEqual(@as(usize, 0), bytes.len);
    try std.testing.expectError(error.MissingStartXRef, convertPdf(alloc, io, .{ .input_path = tmp_empty }));
}
