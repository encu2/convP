const std = @import("std");
const Crc32 = @import("../compress/crc32.zig").Crc32;
const Adler32 = @import("../compress/adler32.zig").Adler32;
const StreamingDeflate = @import("../compress/deflate.zig").StreamingDeflate;
const inflate = @import("../compress/inflate.zig");
const predictor = @import("../pdf/predictor.zig");

pub const ColorType = enum(u8) {
    grayscale = 0,
    rgb = 2,
    palette = 3,
    grayscale_alpha = 4,
    rgba = 6,

    pub fn bytesPerPixel(self: ColorType) usize {
        return switch (self) {
            .grayscale => 1,
            .rgb => 3,
            .palette => 1,
            .grayscale_alpha => 2,
            .rgba => 4,
        };
    }
};

inline fn paethVec16(a: @Vector(16, u8), b: @Vector(16, u8), c: @Vector(16, u8)) @Vector(16, u8) {
    const ai: @Vector(16, i16) = a;
    const bi: @Vector(16, i16) = b;
    const ci: @Vector(16, i16) = c;
    const p = ai + bi - ci;
    const pa: @Vector(16, u16) = @abs(p - ai);
    const pb: @Vector(16, u16) = @abs(p - bi);
    const pc: @Vector(16, u16) = @abs(p - ci);

    const false_vec: @Vector(16, bool) = @splat(false);
    const cond_a = @select(bool, pa <= pb, pa <= pc, false_vec);
    const cond_b = pb <= pc;
    const bc = @select(u8, cond_b, b, c);
    return @select(u8, cond_a, a, bc);
}

inline fn sadByte(b: u8) u64 {
    const sb: i8 = @bitCast(b);
    return @abs(sb);
}

inline fn sadVec16(v: @Vector(16, u8)) u64 {
    const sv: @Vector(16, i8) = @bitCast(v);
    const av: @Vector(16, u8) = @abs(sv);
    return @reduce(.Add, @as(@Vector(16, u16), av));
}

/// Counts how many pixels in `row` are identical to their immediate left neighbor (`pixel[x] == pixel[x - 1]`).
pub fn countHorizontalPixelRepeats(row: []const u8, bpp: usize) usize {
    if (row.len < bpp * 2) return 0;
    var count: usize = 0;

    switch (bpp) {
        3 => {
            var i: usize = 3;
            while (i + 32 <= row.len) : (i += 30) {
                const v_cur: @Vector(32, u8) = row[i..][0..32].*;
                const v_left: @Vector(32, u8) = row[i - 3 ..][0..32].*;
                const eq: u32 = @bitCast(v_cur == v_left);
                const pix_eq: u32 = eq & (eq >> 1) & (eq >> 2) & 0x09249249;
                count += @popCount(pix_eq);
            }
            while (i + 3 <= row.len) : (i += 3) {
                if (row[i] == row[i - 3] and row[i + 1] == row[i - 2] and row[i + 2] == row[i - 1]) {
                    count += 1;
                }
            }
        },
        4 => {
            var i: usize = 4;
            while (i + 32 <= row.len) : (i += 32) {
                const v_cur: @Vector(32, u8) = row[i..][0..32].*;
                const v_left: @Vector(32, u8) = row[i - 4 ..][0..32].*;
                const eq: u32 = @bitCast(v_cur == v_left);
                const pix_eq: u32 = eq & (eq >> 1) & (eq >> 2) & (eq >> 3) & 0x11111111;
                count += @popCount(pix_eq);
            }
            while (i + 4 <= row.len) : (i += 4) {
                if (std.mem.eql(u8, row[i..][0..4], row[i - 4 ..][0..4])) {
                    count += 1;
                }
            }
        },
        2 => {
            var i: usize = 2;
            while (i + 32 <= row.len) : (i += 32) {
                const v_cur: @Vector(32, u8) = row[i..][0..32].*;
                const v_left: @Vector(32, u8) = row[i - 2 ..][0..32].*;
                const eq: u32 = @bitCast(v_cur == v_left);
                const pix_eq: u32 = eq & (eq >> 1) & 0x55555555;
                count += @popCount(pix_eq);
            }
            while (i + 2 <= row.len) : (i += 2) {
                if (row[i] == row[i - 2] and row[i + 1] == row[i - 1]) {
                    count += 1;
                }
            }
        },
        else => {
            var i: usize = 1;
            while (i + 32 <= row.len) : (i += 32) {
                const v_cur: @Vector(32, u8) = row[i..][0..32].*;
                const v_left: @Vector(32, u8) = row[i - 1 ..][0..32].*;
                const eq: u32 = @bitCast(v_cur == v_left);
                count += @popCount(eq);
            }
            while (i < row.len) : (i += 1) {
                if (row[i] == row[i - 1]) count += 1;
            }
        },
    }

    return count;
}

fn applyPngFilter(filter_type: u8, row: []const u8, prev_row: ?[]const u8, bpp: usize, out_payload: []u8) void {
    switch (filter_type) {
        0 => {
            @memcpy(out_payload, row);
        },
        1 => {
            const head = @min(bpp, row.len);
            @memcpy(out_payload[0..head], row[0..head]);
            var i: usize = head;
            while (i + 16 <= row.len) : (i += 16) {
                const x: @Vector(16, u8) = row[i..][0..16].*;
                const a: @Vector(16, u8) = row[i - bpp ..][0..16].*;
                out_payload[i..][0..16].* = x -% a;
            }
            while (i < row.len) : (i += 1) {
                out_payload[i] = row[i] -% row[i - bpp];
            }
        },
        2 => {
            if (prev_row) |prev| {
                var i: usize = 0;
                while (i + 16 <= row.len) : (i += 16) {
                    const x: @Vector(16, u8) = row[i..][0..16].*;
                    const b: @Vector(16, u8) = prev[i..][0..16].*;
                    out_payload[i..][0..16].* = x -% b;
                }
                while (i < row.len) : (i += 1) {
                    out_payload[i] = row[i] -% prev[i];
                }
            } else {
                @memcpy(out_payload, row);
            }
        },
        3 => {
            const head = @min(bpp, row.len);
            const shift1: @Vector(16, u3) = @splat(1);
            if (prev_row) |prev| {
                for (0..head) |k| {
                    out_payload[k] = row[k] -% (prev[k] >> 1);
                }
                var i: usize = head;
                while (i + 16 <= row.len) : (i += 16) {
                    const x: @Vector(16, u8) = row[i..][0..16].*;
                    const a: @Vector(16, u8) = row[i - bpp ..][0..16].*;
                    const b: @Vector(16, u8) = prev[i..][0..16].*;
                    const avg = (a & b) + ((a ^ b) >> shift1);
                    out_payload[i..][0..16].* = x -% avg;
                }
                while (i < row.len) : (i += 1) {
                    const a = row[i - bpp];
                    const b = prev[i];
                    const avg = (a & b) + ((a ^ b) >> 1);
                    out_payload[i] = row[i] -% avg;
                }
            } else {
                @memcpy(out_payload[0..head], row[0..head]);
                var i: usize = head;
                while (i + 16 <= row.len) : (i += 16) {
                    const x: @Vector(16, u8) = row[i..][0..16].*;
                    const a: @Vector(16, u8) = row[i - bpp ..][0..16].*;
                    out_payload[i..][0..16].* = x -% (a >> shift1);
                }
                while (i < row.len) : (i += 1) {
                    out_payload[i] = row[i] -% (row[i - bpp] >> 1);
                }
            }
        },
        4 => {
            if (prev_row) |prev| {
                const head = @min(bpp, row.len);
                for (0..head) |k| {
                    out_payload[k] = row[k] -% prev[k]; // paeth(0, b, 0) == b
                }
                var i: usize = head;
                while (i + 16 <= row.len) : (i += 16) {
                    const x: @Vector(16, u8) = row[i..][0..16].*;
                    const a: @Vector(16, u8) = row[i - bpp ..][0..16].*;
                    const b: @Vector(16, u8) = prev[i..][0..16].*;
                    const c: @Vector(16, u8) = prev[i - bpp ..][0..16].*;
                    out_payload[i..][0..16].* = x -% paethVec16(a, b, c);
                }
                while (i < row.len) : (i += 1) {
                    out_payload[i] = row[i] -% predictor.paethPredictor(row[i - bpp], prev[i], prev[i - bpp]);
                }
            } else {
                // When prev_row is all zeros, paeth(a, 0, 0) == a (Sub filter)
                applyPngFilter(1, row, null, bpp, out_payload);
            }
        },
        else => unreachable,
    }
}

/// Lossless adaptive PNG scanline filter selector.
/// Uses horizontal pixel-repeat gating (`>= 73%` -> Filter 0 None) to preserve cross-scanline LZ77
/// and avoid ghost edges on flat/vector/text rows, and SIMD signed min-SAD across Filters 0..4
/// on continuous-tone/photographic rows.
pub fn filterScanlineAdaptive(row: []const u8, prev_row: ?[]const u8, bpp: usize, out: []u8) void {
    std.debug.assert(out.len == row.len + 1);
    if (row.len == 0) {
        out[0] = 0;
        return;
    }

    const num_pixels = row.len / bpp;
    if (num_pixels >= 2) {
        const repeats = countHorizontalPixelRepeats(row, bpp);
        if (@as(u64, repeats) * 100 >= @as(u64, num_pixels - 1) * 73) {
            out[0] = 0;
            @memcpy(out[1..], row);
            return;
        }
    }

    const head = @min(bpp, row.len);
    const shift1: @Vector(16, u3) = @splat(1);

    var best_filter: u8 = 0;
    if (prev_row) |prev| {
        var sad0: u64 = 0;
        var sad1: u64 = 0;
        var sad2: u64 = 0;
        var sad3: u64 = 0;
        var sad4: u64 = 0;

        for (0..head) |k| {
            const x = row[k];
            const b = prev[k];
            sad0 += sadByte(x);
            sad1 += sadByte(x);
            sad2 += sadByte(x -% b);
            sad3 += sadByte(x -% (b >> 1));
            sad4 += sadByte(x -% b);
        }

        var i: usize = head;
        while (i + 16 <= row.len) : (i += 16) {
            const x: @Vector(16, u8) = row[i..][0..16].*;
            const a: @Vector(16, u8) = row[i - bpp ..][0..16].*;
            const b: @Vector(16, u8) = prev[i..][0..16].*;
            const c: @Vector(16, u8) = prev[i - bpp ..][0..16].*;

            const avg = (a & b) + ((a ^ b) >> shift1);
            const paeth = paethVec16(a, b, c);

            sad0 += sadVec16(x);
            sad1 += sadVec16(x -% a);
            sad2 += sadVec16(x -% b);
            sad3 += sadVec16(x -% avg);
            sad4 += sadVec16(x -% paeth);
        }

        while (i < row.len) : (i += 1) {
            const x = row[i];
            const a = row[i - bpp];
            const b = prev[i];
            const c = prev[i - bpp];
            const avg = (a & b) + ((a ^ b) >> 1);
            const paeth = predictor.paethPredictor(a, b, c);

            sad0 += sadByte(x);
            sad1 += sadByte(x -% a);
            sad2 += sadByte(x -% b);
            sad3 += sadByte(x -% avg);
            sad4 += sadByte(x -% paeth);
        }

        var best_sad = sad0;
        if (sad1 < best_sad) {
            best_sad = sad1;
            best_filter = 1;
        }
        if (sad2 < best_sad) {
            best_sad = sad2;
            best_filter = 2;
        }
        if (sad3 < best_sad) {
            best_sad = sad3;
            best_filter = 3;
        }
        if (sad4 < best_sad) {
            best_filter = 4;
        }
    } else {
        // First scanline (prev_row is implicitly zero: Up==None, Paeth==Sub)
        var sad0: u64 = 0;
        var sad1: u64 = 0;
        var sad3: u64 = 0;

        for (0..head) |k| {
            const x = row[k];
            sad0 += sadByte(x);
            sad1 += sadByte(x);
            sad3 += sadByte(x);
        }

        var i: usize = head;
        while (i + 16 <= row.len) : (i += 16) {
            const x: @Vector(16, u8) = row[i..][0..16].*;
            const a: @Vector(16, u8) = row[i - bpp ..][0..16].*;
            sad0 += sadVec16(x);
            sad1 += sadVec16(x -% a);
            sad3 += sadVec16(x -% (a >> shift1));
        }

        while (i < row.len) : (i += 1) {
            const x = row[i];
            const a = row[i - bpp];
            sad0 += sadByte(x);
            sad1 += sadByte(x -% a);
            sad3 += sadByte(x -% (a >> 1));
        }

        var best_sad = sad0;
        if (sad1 < best_sad) {
            best_sad = sad1;
            best_filter = 1;
        }
        if (sad3 < best_sad) {
            best_filter = 3;
        }
    }

    out[0] = best_filter;
    applyPngFilter(best_filter, row, prev_row, bpp, out[1..]);
}

const ParallelChunkTask = struct {
    start_row: usize,
    end_row: usize,
    adler: u32 = 1,
    uncompressed_len: usize = 0,
    compressed: std.ArrayList(u8) = .empty,
    err: ?anyerror = null,
};

const ParallelJob = struct {
    pixels: []const u8,
    batch_prev_row: ?[]const u8,
    bytes_per_row: usize,
    bpp: usize,
    tasks: []ParallelChunkTask,
    next_idx: std.atomic.Value(usize),
};

var dummy_deflate_ctx: u8 = 0;

const PngWorkerState = struct {
    compressor: *StreamingDeflate,
    chunk_buf: []u8,
    row_scratch: []u8,

    fn init(allocator: std.mem.Allocator, row_scratch_len: usize) !PngWorkerState {
        const chunk_buf = try allocator.alloc(u8, 16384);
        errdefer allocator.free(chunk_buf);

        const row_scratch = try allocator.alloc(u8, @max(1, row_scratch_len));
        errdefer allocator.free(row_scratch);

        const DummyCb = struct {
            fn write(_: *anyopaque, _: []const u8) anyerror!void {}
        };
        const comp = try StreamingDeflate.initOptions(allocator, chunk_buf, DummyCb.write, &dummy_deflate_ctx, false);
        errdefer comp.deinit(allocator);

        return .{
            .compressor = comp,
            .chunk_buf = chunk_buf,
            .row_scratch = row_scratch,
        };
    }

    fn ensureRowScratch(self: *PngWorkerState, allocator: std.mem.Allocator, needed_len: usize) !void {
        if (needed_len > self.row_scratch.len) {
            const new_buf = try allocator.alloc(u8, needed_len);
            allocator.free(self.row_scratch);
            self.row_scratch = new_buf;
        }
    }

    fn deinit(self: *PngWorkerState, allocator: std.mem.Allocator) void {
        self.compressor.deinit(allocator);
        allocator.free(self.row_scratch);
        allocator.free(self.chunk_buf);
    }
};

pub const PngWorkerPool = struct {
    mutex: std.Io.Mutex = std.Io.Mutex.init,
    cond: std.Io.Condition = std.Io.Condition.init,
    done_cond: std.Io.Condition = std.Io.Condition.init,
    job_gen: u64 = 0,
    remaining: usize = 0,
    shutdown: bool = false,
    current_job: ?*ParallelJob = null,

    threads: []?std.Thread,
    states: []PngWorkerState,
    num_workers: usize,
    allocator: std.mem.Allocator,
    io: std.Io,

    pub fn init(allocator: std.mem.Allocator, io: std.Io, num_workers: usize, row_scratch_len: usize) !*PngWorkerPool {
        const actual_workers = @max(1, num_workers);
        const self = try allocator.create(PngWorkerPool);
        errdefer allocator.destroy(self);

        const states = try allocator.alloc(PngWorkerState, actual_workers);
        var states_init: usize = 0;
        errdefer {
            for (0..states_init) |i| states[i].deinit(allocator);
            allocator.free(states);
        }
        for (states) |*st| {
            st.* = try PngWorkerState.init(allocator, row_scratch_len);
            states_init += 1;
        }

        const threads = try allocator.alloc(?std.Thread, actual_workers);
        errdefer allocator.free(threads);
        @memset(threads, null);

        self.* = .{
            .threads = threads,
            .states = states,
            .num_workers = actual_workers,
            .allocator = allocator,
            .io = io,
        };

        for (1..actual_workers) |i| {
            self.threads[i] = std.Thread.spawn(.{}, threadMain, .{ self, i, io }) catch |err| {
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

    pub fn ensureRowScratch(self: *PngWorkerPool, needed_len: usize) !void {
        for (self.states) |*st| {
            try st.ensureRowScratch(self.allocator, needed_len);
        }
    }

    pub fn deinit(self: *PngWorkerPool) void {
        self.mutex.lockUncancelable(self.io);
        self.shutdown = true;
        self.cond.broadcast(self.io);
        self.mutex.unlock(self.io);

        for (1..self.num_workers) |i| {
            if (self.threads[i]) |t| {
                t.join();
                self.threads[i] = null;
            }
        }

        for (self.states) |*st| st.deinit(self.allocator);
        self.allocator.free(self.states);
        self.allocator.free(self.threads);
        self.allocator.destroy(self);
    }

    fn threadMain(self: *PngWorkerPool, worker_idx: usize, io: std.Io) void {
        var seen_gen: u64 = 0;
        while (true) {
            self.mutex.lockUncancelable(io);
            while (self.job_gen == seen_gen and !self.shutdown) {
                self.cond.waitUncancelable(io, &self.mutex);
            }
            if (self.shutdown) {
                self.mutex.unlock(io);
                break;
            }
            seen_gen = self.job_gen;
            const job = self.current_job.?;
            self.mutex.unlock(io);

            self.runWorker(worker_idx, job);

            self.mutex.lockUncancelable(io);
            self.remaining -= 1;
            if (self.remaining == 0) {
                self.done_cond.signal(io);
            }
            self.mutex.unlock(io);
        }
    }

    fn dispatch(self: *PngWorkerPool, job: *ParallelJob) void {
        if (self.num_workers <= 1) {
            self.runWorker(0, job);
            return;
        }

        self.mutex.lockUncancelable(self.io);
        self.current_job = job;
        self.job_gen +%= 1;
        self.remaining = self.num_workers - 1;
        self.cond.broadcast(self.io);
        self.mutex.unlock(self.io);

        self.runWorker(0, job);

        self.mutex.lockUncancelable(self.io);
        while (self.remaining > 0) {
            self.done_cond.waitUncancelable(self.io, &self.mutex);
        }
        self.current_job = null;
        self.mutex.unlock(self.io);
    }

    fn runWorker(self: *PngWorkerPool, worker_idx: usize, job: *ParallelJob) void {
        const st = &self.states[worker_idx];
        const bpr = job.bytes_per_row;
        const bpp = job.bpp;
        const filtered_stride = bpr + 1;
        const row_buf = st.row_scratch[0..filtered_stride];

        const OutCb = struct {
            list: *std.ArrayList(u8),
            alloc: std.mem.Allocator,
            fn write(ctx: *anyopaque, chunk: []const u8) anyerror!void {
                const c: *@This() = @ptrCast(@alignCast(ctx));
                try c.list.appendSlice(c.alloc, chunk);
            }
        };

        while (true) {
            const task_idx = job.next_idx.fetchAdd(1, .monotonic);
            if (task_idx >= job.tasks.len) break;

            const task = &job.tasks[task_idx];
            task.compressed.clearRetainingCapacity();
            task.err = null;

            var cb = OutCb{ .list = &task.compressed, .alloc = self.allocator };
            st.compressor.reset(st.chunk_buf, OutCb.write, &cb, false);

            var adler = Adler32.init();
            var r = task.start_row;
            while (r < task.end_row) : (r += 1) {
                const cur_row = job.pixels[r * bpr .. (r + 1) * bpr];
                const prev_row: ?[]const u8 = if (r > 0)
                    job.pixels[(r - 1) * bpr .. r * bpr]
                else
                    job.batch_prev_row;

                filterScanlineAdaptive(cur_row, prev_row, bpp, row_buf);
                adler.update(row_buf);
                st.compressor.update(row_buf) catch |e| {
                    task.err = e;
                    break;
                };
            }

            if (task.err == null) {
                st.compressor.flushSync() catch |e| {
                    task.err = e;
                };
            }

            task.adler = adler.final();
            task.uncompressed_len = (task.end_row - task.start_row) * filtered_stride;
        }
    }
};

/// Reusable PNG worker pool handle shared across multiple pages in a session.
pub const PngPoolHandle = struct {
    pool: ?*PngWorkerPool = null,

    pub fn deinit(self: *PngPoolHandle) void {
        if (self.pool) |p| {
            p.deinit();
            self.pool = null;
        }
    }
};

/// High-Ratio Lossless Streaming PNG Encoder.
/// Supports both row-by-row `writeScanline` and multi-threaded `writeBatch` while maintaining
/// strictly bounded streaming memory up to 100,000 DPI.
pub const StreamingPngWriter = struct {
    const FILE_WRITE_BUF_SIZE: usize = 256 * 1024;
    const IDAT_CHUNK_TARGET: usize = 65536;
    const PARALLEL_MIN_BYTES: usize = 128 * 1024;
    const MAX_WORKER_MEM_BUDGET: usize = 16 * 1024 * 1024;
    const MAX_WAVE_TASKS: usize = 16;

    file: std.Io.File,
    io: std.Io,
    width: u32,
    height: u32,
    color_type: ColorType,
    dpi: u32,
    bpp: usize,
    bytes_per_row: usize,

    compressor: *StreamingDeflate,
    deflate_chunk_buf: []u8,
    idat_buf: []u8,
    idat_pos: usize = 0,
    file_buf: []u8,
    file_buf_pos: usize = 0,
    bytes_written: u64 = 0,

    prev_row_buf: []u8,
    has_prev_row: bool = false,
    filtered_row_scratch: []u8,

    stream_adler: Adler32 = Adler32.init(),
    zlib_header_emitted: bool = false,
    compressor_has_unflushed: bool = false,

    worker_pool: ?*PngWorkerPool = null,
    shared_pool_handle: ?*PngPoolHandle = null,
    wave_tasks: [MAX_WAVE_TASKS]ParallelChunkTask = @splat(ParallelChunkTask{ .start_row = 0, .end_row = 0 }),

    allocator: std.mem.Allocator,

    pub fn init(
        allocator: std.mem.Allocator,
        io: std.Io,
        file: std.Io.File,
        width: u32,
        height: u32,
        color_type: ColorType,
        dpi: u32,
    ) !*StreamingPngWriter {
        return initWithPool(allocator, io, file, width, height, color_type, dpi, null);
    }

    pub fn initWithPool(
        allocator: std.mem.Allocator,
        io: std.Io,
        file: std.Io.File,
        width: u32,
        height: u32,
        color_type: ColorType,
        dpi: u32,
        shared_pool: ?*PngPoolHandle,
    ) !*StreamingPngWriter {
        if (width == 0 or height == 0) return error.InvalidDimensions;

        const self = try allocator.create(StreamingPngWriter);
        errdefer allocator.destroy(self);

        const bpp = color_type.bytesPerPixel();
        const bytes_per_row = std.math.mul(usize, @as(usize, width), bpp) catch return error.ImageTooLarge;
        const filtered_row_len = std.math.add(usize, bytes_per_row, 1) catch return error.ImageTooLarge;

        const deflate_chunk_buf = try allocator.alloc(u8, 32768);
        errdefer allocator.free(deflate_chunk_buf);

        const idat_buf = try allocator.alloc(u8, IDAT_CHUNK_TARGET);
        errdefer allocator.free(idat_buf);

        const file_buf = try allocator.alloc(u8, FILE_WRITE_BUF_SIZE);
        errdefer allocator.free(file_buf);

        const prev_row_buf = try allocator.alloc(u8, @max(1, bytes_per_row));
        errdefer allocator.free(prev_row_buf);

        const filtered_row_scratch = try allocator.alloc(u8, filtered_row_len);
        errdefer allocator.free(filtered_row_scratch);

        self.* = .{
            .file = file,
            .io = io,
            .width = width,
            .height = height,
            .color_type = color_type,
            .dpi = dpi,
            .bpp = bpp,
            .bytes_per_row = bytes_per_row,
            .compressor = undefined,
            .deflate_chunk_buf = deflate_chunk_buf,
            .idat_buf = idat_buf,
            .file_buf = file_buf,
            .prev_row_buf = prev_row_buf,
            .filtered_row_scratch = filtered_row_scratch,
            .shared_pool_handle = shared_pool,
            .allocator = allocator,
        };

        self.compressor = try StreamingDeflate.initOptions(
            allocator,
            self.deflate_chunk_buf,
            appendCompressedCallback,
            self,
            false,
        );
        errdefer self.compressor.deinit(allocator);

        try self.writeSignature();
        try self.writeIhdr();
        if (dpi > 0) {
            try self.writePhys(dpi);
        }

        return self;
    }

    pub fn deinit(self: *StreamingPngWriter) void {
        const alloc = self.allocator;
        if (self.worker_pool) |pool| {
            pool.deinit();
        }
        for (&self.wave_tasks) |*t| {
            t.compressed.deinit(alloc);
        }
        self.compressor.deinit(alloc);
        alloc.free(self.filtered_row_scratch);
        alloc.free(self.prev_row_buf);
        alloc.free(self.file_buf);
        alloc.free(self.idat_buf);
        alloc.free(self.deflate_chunk_buf);
        alloc.destroy(self);
    }

    fn bufferedWrite(self: *StreamingPngWriter, bytes: []const u8) !void {
        if (bytes.len == 0) return;
        if (self.file_buf_pos + bytes.len <= self.file_buf.len) {
            @memcpy(self.file_buf[self.file_buf_pos .. self.file_buf_pos + bytes.len], bytes);
            self.file_buf_pos += bytes.len;
            return;
        }

        try self.flushFileBuf();
        if (bytes.len >= self.file_buf.len) {
            try self.file.writeStreamingAll(self.io, bytes);
            self.bytes_written += bytes.len;
        } else {
            @memcpy(self.file_buf[0..bytes.len], bytes);
            self.file_buf_pos = bytes.len;
        }
    }

    fn flushFileBuf(self: *StreamingPngWriter) !void {
        if (self.file_buf_pos > 0) {
            try self.file.writeStreamingAll(self.io, self.file_buf[0..self.file_buf_pos]);
            self.bytes_written += self.file_buf_pos;
            self.file_buf_pos = 0;
        }
    }

    fn writeSignature(self: *StreamingPngWriter) !void {
        const signature = [_]u8{ 137, 80, 78, 71, 13, 10, 26, 10 };
        try self.bufferedWrite(&signature);
    }

    fn writeChunk(self: *StreamingPngWriter, tag: *const [4]u8, data: []const u8) !void {
        var hdr: [8]u8 = undefined;
        std.mem.writeInt(u32, hdr[0..4], @intCast(data.len), .big);
        @memcpy(hdr[4..8], tag);
        try self.bufferedWrite(&hdr);

        var crc = Crc32.init();
        crc.update(tag);
        if (data.len > 0) {
            try self.bufferedWrite(data);
            crc.update(data);
        }

        var crc_buf: [4]u8 = undefined;
        std.mem.writeInt(u32, &crc_buf, crc.final(), .big);
        try self.bufferedWrite(&crc_buf);
    }

    fn writeIhdr(self: *StreamingPngWriter) !void {
        var ihdr_data: [13]u8 = undefined;
        std.mem.writeInt(u32, ihdr_data[0..4], self.width, .big);
        std.mem.writeInt(u32, ihdr_data[4..8], self.height, .big);
        ihdr_data[8] = 8; // 8-bit depth
        ihdr_data[9] = @backingInt(self.color_type);
        ihdr_data[10] = 0; // Deflate compression
        ihdr_data[11] = 0; // Adaptive PNG filter method 0
        ihdr_data[12] = 0; // Interlace method (no interlace)

        try self.writeChunk("IHDR", &ihdr_data);
    }

    fn writePhys(self: *StreamingPngWriter, dpi: u32) !void {
        const raw_ppu = @round(@as(f64, @floatFromInt(dpi)) * 39.37007874);
        const max_u32_f: f64 = @floatFromInt(std.math.maxInt(u32));
        const ppu: u32 = @intFromFloat(@min(raw_ppu, max_u32_f));
        var phys_data: [9]u8 = undefined;
        std.mem.writeInt(u32, phys_data[0..4], ppu, .big);
        std.mem.writeInt(u32, phys_data[4..8], ppu, .big);
        phys_data[8] = 1; // unit: meter

        try self.writeChunk("pHYs", &phys_data);
    }

    fn ensureZlibHeader(self: *StreamingPngWriter) !void {
        if (!self.zlib_header_emitted) {
            self.zlib_header_emitted = true;
            try self.appendIdatBytes(&[_]u8{ 0x78, 0x9C });
        }
    }

    fn appendIdatBytes(self: *StreamingPngWriter, bytes: []const u8) !void {
        var off: usize = 0;
        while (off < bytes.len) {
            const avail = self.idat_buf.len - self.idat_pos;
            const n = @min(avail, bytes.len - off);
            @memcpy(self.idat_buf[self.idat_pos .. self.idat_pos + n], bytes[off .. off + n]);
            self.idat_pos += n;
            off += n;
            if (self.idat_pos == self.idat_buf.len) {
                try self.writeChunk("IDAT", self.idat_buf);
                self.idat_pos = 0;
            }
        }
    }

    fn appendCompressedCallback(ctx: *anyopaque, chunk: []const u8) anyerror!void {
        const self: *StreamingPngWriter = @ptrCast(@alignCast(ctx));
        try self.appendIdatBytes(chunk);
    }

    /// Feeds one scanline of pixels (`len == width * bytesPerPixel`).
    pub fn writeScanline(self: *StreamingPngWriter, pixels: []const u8) !void {
        std.debug.assert(pixels.len == self.bytes_per_row);
        try self.ensureZlibHeader();

        const prev: ?[]const u8 = if (self.has_prev_row) self.prev_row_buf[0..self.bytes_per_row] else null;
        filterScanlineAdaptive(pixels, prev, self.bpp, self.filtered_row_scratch);

        self.stream_adler.update(self.filtered_row_scratch);
        try self.compressor.update(self.filtered_row_scratch);
        self.compressor_has_unflushed = true;

        if (self.bytes_per_row > 0) {
            @memcpy(self.prev_row_buf[0..self.bytes_per_row], pixels);
        }
        self.has_prev_row = true;
    }

    /// Feeds a contiguous band of `num_rows` scanlines (`pixels.len == num_rows * width * bytesPerPixel`).
    /// Automatically dispatches multi-threaded SIMD filtering + Dynamic Huffman Z_SYNC_FLUSH compression
    /// across CPU cores while maintaining strictly bounded memory up to 100,000 DPI.
    pub fn writeBatch(self: *StreamingPngWriter, pixels: []const u8, num_rows: u32) !void {
        if (num_rows == 0) return;
        std.debug.assert(pixels.len == @as(usize, num_rows) * self.bytes_per_row);

        const cpus = std.Thread.getCpuCount() catch 1;
        const per_worker_mem = self.bytes_per_row + 786_432;
        const max_by_mem = @max(1, MAX_WORKER_MEM_BUDGET / @max(1, per_worker_mem));
        const target_workers = @min(@min(cpus, max_by_mem), MAX_WAVE_TASKS / 2);

        if (target_workers <= 1 or num_rows < 4 or pixels.len < PARALLEL_MIN_BYTES) {
            var r: usize = 0;
            while (r < num_rows) : (r += 1) {
                const row = pixels[r * self.bytes_per_row .. (r + 1) * self.bytes_per_row];
                try self.writeScanline(row);
            }
            return;
        }

        try self.ensureZlibHeader();
        if (self.compressor_has_unflushed) {
            try self.compressor.flushSync();
            self.compressor.reset(self.deflate_chunk_buf, appendCompressedCallback, self, false);
            self.compressor_has_unflushed = false;
        }

        const pool: *PngWorkerPool = if (self.shared_pool_handle) |handle| blk: {
            if (handle.pool) |existing| {
                // Re-enforce MAX_WORKER_MEM_BUDGET when page width shifts across memory budget tiers
                if (existing.num_workers != target_workers) {
                    existing.deinit();
                    handle.pool = null;
                }
            }
            if (handle.pool == null) {
                handle.pool = try PngWorkerPool.init(self.allocator, self.io, target_workers, self.bytes_per_row + 1);
            } else {
                try handle.pool.?.ensureRowScratch(self.bytes_per_row + 1);
            }
            break :blk handle.pool.?;
        } else blk: {
            if (self.worker_pool == null) {
                self.worker_pool = try PngWorkerPool.init(self.allocator, self.io, target_workers, self.bytes_per_row + 1);
            }
            break :blk self.worker_pool.?;
        };

        // Process batch in bounded waves so compressed chunk buffers remain strictly bounded
        const max_rows_per_wave: usize = @max(
            pool.num_workers * 4,
            (32 * 1024 * 1024) / @max(1, self.bytes_per_row),
        );

        var wave_row_start: usize = 0;
        const total_rows: usize = num_rows;
        while (wave_row_start < total_rows) {
            const wave_rows = @min(max_rows_per_wave, total_rows - wave_row_start);
            const desired_tasks = @min(MAX_WAVE_TASKS, @min(wave_rows, pool.num_workers * 2));
            const rows_per_task = (wave_rows + desired_tasks - 1) / desired_tasks;

            var num_tasks: usize = 0;
            var rel_r: usize = 0;
            while (rel_r < wave_rows and num_tasks < MAX_WAVE_TASKS) : (num_tasks += 1) {
                const s = rel_r;
                const e = if (num_tasks + 1 == desired_tasks) wave_rows else @min(wave_rows, rel_r + rows_per_task);
                self.wave_tasks[num_tasks].start_row = s;
                self.wave_tasks[num_tasks].end_row = e;
                rel_r = e;
            }

            const wave_pixels = pixels[wave_row_start * self.bytes_per_row .. (wave_row_start + wave_rows) * self.bytes_per_row];
            const wave_prev: ?[]const u8 = if (wave_row_start > 0)
                pixels[(wave_row_start - 1) * self.bytes_per_row .. wave_row_start * self.bytes_per_row]
            else if (self.has_prev_row)
                self.prev_row_buf[0..self.bytes_per_row]
            else
                null;

            var job = ParallelJob{
                .pixels = wave_pixels,
                .batch_prev_row = wave_prev,
                .bytes_per_row = self.bytes_per_row,
                .bpp = self.bpp,
                .tasks = self.wave_tasks[0..num_tasks],
                .next_idx = std.atomic.Value(usize).init(0),
            };

            pool.dispatch(&job);

            for (self.wave_tasks[0..num_tasks]) |*t| {
                if (t.err) |e| return e;
                const combined = Adler32.combine(self.stream_adler.final(), t.adler, t.uncompressed_len);
                self.stream_adler = .{ .s1 = combined & 0xFFFF, .s2 = combined >> 16 };
                try self.appendIdatBytes(t.compressed.items);
            }

            wave_row_start += wave_rows;
        }

        if (self.bytes_per_row > 0) {
            const last_off = (total_rows - 1) * self.bytes_per_row;
            @memcpy(self.prev_row_buf[0..self.bytes_per_row], pixels[last_off .. last_off + self.bytes_per_row]);
        }
        self.has_prev_row = true;
    }

    /// Finishes Deflate compression, writes trailing Adler32, IDAT, IEND, and flushes output buffer.
    pub fn finish(self: *StreamingPngWriter) !void {
        try self.ensureZlibHeader();

        if (self.compressor_has_unflushed or !self.has_prev_row) {
            try self.compressor.finish();
            self.compressor_has_unflushed = false;
        } else {
            // Parallel chunks already ended on byte-aligned Z_SYNC_FLUSH; close ZLIB with BFINAL=1 Fixed EOB
            try self.appendIdatBytes(&[_]u8{ 0x03, 0x00 });
        }

        var adler_be: [4]u8 = undefined;
        std.mem.writeInt(u32, &adler_be, self.stream_adler.final(), .big);
        try self.appendIdatBytes(&adler_be);

        if (self.idat_pos > 0) {
            try self.writeChunk("IDAT", self.idat_buf[0..self.idat_pos]);
            self.idat_pos = 0;
        }

        try self.writeChunk("IEND", &.{});
        try self.flushFileBuf();
    }
};

pub const DecodedPng = struct {
    width: u32,
    height: u32,
    color_type: ColorType,
    pixels: []u8,
};

/// Pure-Zig PNG Decoder & Verifier: validates signature, every chunk's CRC-32, ZLIB Adler-32,
/// and reconstructs exact unfiltered pixel bytes for bit-for-bit lossless verification.
pub fn decodePng(allocator: std.mem.Allocator, png_bytes: []const u8) !DecodedPng {
    const expected_sig = [_]u8{ 137, 80, 78, 71, 13, 10, 26, 10 };
    if (png_bytes.len < 8 or !std.mem.eql(u8, png_bytes[0..8], &expected_sig)) {
        return error.InvalidPngSignature;
    }

    var pos: usize = 8;
    var width: u32 = 0;
    var height: u32 = 0;
    var color_type: ColorType = .rgb;
    var seen_ihdr = false;
    var seen_iend = false;

    var idat_concat: std.ArrayList(u8) = .empty;
    defer idat_concat.deinit(allocator);

    while (pos < png_bytes.len) {
        if (pos + 12 > png_bytes.len) return error.TruncatedChunk;
        const len = std.mem.readInt(u32, png_bytes[pos..][0..4], .big);
        const tag = png_bytes[pos + 4 .. pos + 8];
        if (len > png_bytes.len - (pos + 12)) return error.TruncatedChunk;

        const payload = png_bytes[pos + 8 .. pos + 8 + len];
        const expected_crc = std.mem.readInt(u32, png_bytes[pos + 8 + len ..][0..4], .big);

        var crc = Crc32.init();
        crc.update(tag);
        crc.update(payload);
        if (crc.final() != expected_crc) return error.ChunkCrcMismatch;

        if (std.mem.eql(u8, tag, "IHDR")) {
            if (len != 13) return error.InvalidIhdr;
            width = std.mem.readInt(u32, payload[0..4], .big);
            height = std.mem.readInt(u32, payload[4..8], .big);
            if (width == 0 or height == 0) return error.InvalidDimensions;
            if (payload[8] != 8) return error.UnsupportedBitDepth;
            color_type = std.enums.fromInt(ColorType, payload[9]) orelse return error.UnsupportedColorType;
            if (color_type == .palette) return error.UnsupportedColorType;
            if (payload[10] != 0 or payload[11] != 0 or payload[12] != 0) return error.UnsupportedPngMethod;
            seen_ihdr = true;
        } else if (std.mem.eql(u8, tag, "IDAT")) {
            try idat_concat.appendSlice(allocator, payload);
        } else if (std.mem.eql(u8, tag, "IEND")) {
            seen_iend = true;
            pos += 12 + len;
            break;
        }

        pos += 12 + len;
    }

    if (!seen_ihdr or !seen_iend) return error.MissingRequiredChunk;

    const filtered = try inflate.decompress(allocator, idat_concat.items, true);
    defer allocator.free(filtered);

    const bpp: usize = color_type.bytesPerPixel();
    const row_len = std.math.mul(usize, width, bpp) catch return error.ImageTooLarge;
    const stride = std.math.add(usize, row_len, 1) catch return error.ImageTooLarge;
    const expected_filtered_len = std.math.mul(usize, height, stride) catch return error.ImageTooLarge;
    if (filtered.len != expected_filtered_len) return error.FilteredSizeMismatch;

    const pixels = try predictor.decodePredictor(allocator, filtered, 15, @intCast(bpp), 8, width);
    return .{
        .width = width,
        .height = height,
        .color_type = color_type,
        .pixels = pixels,
    };
}

test "streaming png writer test pattern" {
    const io = std.testing.io;
    const tmp_path = "test_output.png";
    defer std.Io.Dir.cwd().deleteFile(io, tmp_path) catch {};

    const red_row = [_]u8{
        255, 0, 0,
        255, 0, 0,
        255, 0, 0,
        255, 0, 0,
    };
    {
        const file = try std.Io.Dir.cwd().createFile(io, tmp_path, .{});
        defer file.close(io);

        var writer = try StreamingPngWriter.init(std.testing.allocator, io, file, 4, 4, .rgb, 300);
        defer writer.deinit();
        for (0..4) |_| {
            try writer.writeScanline(&red_row);
        }
        try writer.finish();
    }

    const png_bytes = try std.Io.Dir.cwd().readFileAlloc(io, tmp_path, std.testing.allocator, .limited(1024 * 1024));
    defer std.testing.allocator.free(png_bytes);

    const decoded = try decodePng(std.testing.allocator, png_bytes);
    defer std.testing.allocator.free(decoded.pixels);

    try std.testing.expectEqual(@as(u32, 4), decoded.width);
    try std.testing.expectEqual(@as(u32, 4), decoded.height);
    for (0..4) |r| {
        try std.testing.expectEqualSlices(u8, &red_row, decoded.pixels[r * 12 .. (r + 1) * 12]);
    }
}

test "SIMD countHorizontalPixelRepeats matches scalar reference across all bpp and widths" {
    var raw: [512]u8 = undefined;
    for (&raw, 0..) |*b, i| {
        // Mix of repeats and variations
        b.* = if ((i / 6) % 2 == 0) 42 else @truncate(i *% 37);
    }

    for ([_]usize{ 1, 2, 3, 4 }) |bpp| {
        for (1..90) |w| {
            const slice = raw[0 .. w * bpp];
            var expected: usize = 0;
            for (1..w) |px| {
                if (std.mem.eql(u8, slice[px * bpp .. (px + 1) * bpp], slice[(px - 1) * bpp .. px * bpp])) {
                    expected += 1;
                }
            }
            try std.testing.expectEqual(expected, countHorizontalPixelRepeats(slice, bpp));
        }
    }
}

test "lossless PNG roundtrip across continuous-tone, vector/flat, parallel writeBatch, and color types" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;
    const tmp_path = "test_lossless_roundtrip.png";
    defer std.Io.Dir.cwd().deleteFile(io, tmp_path) catch {};

    // 1. Large mixed photo + flat vector image (> 512 KB to exercise multi-threaded writeBatch + Z_SYNC_FLUSH + multi-band)
    {
        const w: u32 = 333; // Intentionally non-SIMD-aligned odd width
        const h: u32 = 620;
        const pixels = try alloc.alloc(u8, @as(usize, w) * h * 3);
        defer alloc.free(pixels);

        for (0..h) |y| {
            for (0..w) |x| {
                const off = (y * w + x) * 3;
                if (y < 150) {
                    // Flat vector/table region (high horizontal repeat -> Filter 0 gate)
                    if (x > 20 and x < 300 and (y % 25 == 0 or x % 60 == 0)) {
                        pixels[off] = 20;
                        pixels[off + 1] = 40;
                        pixels[off + 2] = 60;
                    } else {
                        pixels[off] = 255;
                        pixels[off + 1] = 255;
                        pixels[off + 2] = 255;
                    }
                } else {
                    // Continuous-tone 2D gradient + texture (low horizontal repeat -> Filters 1..4)
                    pixels[off] = @truncate((x * 3 + y * 2) & 0xFF);
                    pixels[off + 1] = @truncate((x * 5 -% y) & 0xFF);
                    pixels[off + 2] = @truncate(((x ^ y) + x * 2 + y * 3) & 0xFF);
                }
            }
        }

        {
            const f = try std.Io.Dir.cwd().createFile(io, tmp_path, .{});
            defer f.close(io);
            var writer = try StreamingPngWriter.init(alloc, io, f, w, h, .rgb, 300);
            defer writer.deinit();
            // Feed in 2 bands to verify cross-band prev_row continuity + parallel pool reuse
            const split_y: u32 = 310;
            const split_bytes = @as(usize, w) * split_y * 3;
            try writer.writeBatch(pixels[0..split_bytes], split_y);
            try writer.writeBatch(pixels[split_bytes..], h - split_y);
            try writer.finish();
        }

        const png_bytes = try std.Io.Dir.cwd().readFileAlloc(io, tmp_path, alloc, .limited(16 * 1024 * 1024));
        defer alloc.free(png_bytes);
        // Must achieve genuine compression compared to raw 619,380 bytes
        try std.testing.expect(png_bytes.len < pixels.len / 2);

        const dec = try decodePng(alloc, png_bytes);
        defer alloc.free(dec.pixels);
        try std.testing.expectEqual(w, dec.width);
        try std.testing.expectEqual(h, dec.height);
        try std.testing.expectEqualSlices(u8, pixels, dec.pixels);
    }

    // 2. Edge cases: 1x1 RGB, Grayscale (bpp=1), Grayscale+Alpha (bpp=2), RGBA (bpp=4)
    for ([_]ColorType{ .grayscale, .grayscale_alpha, .rgb, .rgba }) |ct| {
        const bpp = ct.bytesPerPixel();
        for ([_][2]u32{ .{ 1, 1 }, .{ 1, 7 }, .{ 19, 13 } }) |dims| {
            const w = dims[0];
            const h = dims[1];
            const raw = try alloc.alloc(u8, @as(usize, w) * h * bpp);
            defer alloc.free(raw);
            for (raw, 0..) |*b, idx| {
                b.* = @truncate(idx *% 97 +% 13);
            }

            {
                const f = try std.Io.Dir.cwd().createFile(io, tmp_path, .{});
                defer f.close(io);
                var writer = try StreamingPngWriter.init(alloc, io, f, w, h, ct, 72);
                defer writer.deinit();
                try writer.writeBatch(raw, h);
                try writer.finish();
            }

            const png_bytes = try std.Io.Dir.cwd().readFileAlloc(io, tmp_path, alloc, .limited(1024 * 1024));
            defer alloc.free(png_bytes);
            const dec = try decodePng(alloc, png_bytes);
            defer alloc.free(dec.pixels);
            try std.testing.expectEqualSlices(u8, raw, dec.pixels);
        }
    }

    // 3. 1-pixel wide grayscale image with > 128 KB batch exercising multi-threaded writeBatch fallback & SIMD boundaries
    {
        const w: u32 = 1;
        const h: u32 = 135_000;
        const raw = try alloc.alloc(u8, h);
        defer alloc.free(raw);
        for (raw, 0..) |*b, idx| {
            b.* = @truncate((idx / 100) & 0xFF);
        }

        {
            const f = try std.Io.Dir.cwd().createFile(io, tmp_path, .{});
            defer f.close(io);
            var writer = try StreamingPngWriter.init(alloc, io, f, w, h, .grayscale, 300);
            defer writer.deinit();
            try writer.writeBatch(raw, h);
            try writer.finish();
        }

        const png_bytes = try std.Io.Dir.cwd().readFileAlloc(io, tmp_path, alloc, .limited(10 * 1024 * 1024));
        defer alloc.free(png_bytes);
        const dec = try decodePng(alloc, png_bytes);
        defer alloc.free(dec.pixels);
        try std.testing.expectEqual(w, dec.width);
        try std.testing.expectEqual(h, dec.height);
        try std.testing.expectEqualSlices(u8, raw, dec.pixels);
    }

    // 4. Attack decodePng on mutated corrupt bytes to verify robust error return without panic
    {
        // Generate a fresh valid PNG in tmp_path so the test is completely self-contained
        const raw_micro = [_]u8{
            255, 0, 0,   0,   255, 0,
            0,   0, 255, 255, 255, 255,
        };
        {
            const f = try std.Io.Dir.cwd().createFile(io, tmp_path, .{});
            defer f.close(io);
            var writer = try StreamingPngWriter.init(alloc, io, f, 2, 2, .rgb, 72);
            defer writer.deinit();
            try writer.writeBatch(&raw_micro, 2);
            try writer.finish();
        }
        const valid_png = try std.Io.Dir.cwd().readFileAlloc(io, tmp_path, alloc, .limited(64 * 1024));
        defer alloc.free(valid_png);

        // Mutate random bytes
        var prng = std.Random.DefaultPrng.init(0x98765432);
        const rand = prng.random();
        var corrupt_buf = try alloc.alloc(u8, valid_png.len);
        defer alloc.free(corrupt_buf);

        for (0..200) |_| {
            @memcpy(corrupt_buf, valid_png);
            const num_corruptions = rand.intRangeAtMost(usize, 1, 8);
            for (0..num_corruptions) |_| {
                const idx = rand.intRangeLessThan(usize, 0, corrupt_buf.len);
                corrupt_buf[idx] ^= rand.intRangeAtMost(u8, 1, 255);
            }

            // decodePng must return an error or decode safely, but NEVER panic or leak memory
            if (decodePng(alloc, corrupt_buf)) |res| {
                alloc.free(res.pixels);
            } else |_| {}
        }
    }

    // 5. Reject unsupported palette PNGs cleanly & verify PngPoolHandle reuse across varying widths
    {
        var handle = PngPoolHandle{};
        defer handle.deinit();

        const dims_list = [_][2]u32{ .{ 200, 300 }, .{ 420, 200 } };
        for (dims_list) |d| {
            const raw = try alloc.alloc(u8, @as(usize, d[0]) * d[1] * 3);
            defer alloc.free(raw);
            for (raw, 0..) |*b, idx| b.* = @truncate(idx *% 41 +% 7);

            const reported_written = blk: {
                const f = try std.Io.Dir.cwd().createFile(io, tmp_path, .{});
                defer f.close(io);
                var writer = try StreamingPngWriter.initWithPool(alloc, io, f, d[0], d[1], .rgb, 150, &handle);
                defer writer.deinit();
                try writer.writeBatch(raw, d[1]);
                try writer.finish();
                break :blk writer.bytes_written;
            };

            const png_bytes = try std.Io.Dir.cwd().readFileAlloc(io, tmp_path, alloc, .limited(4 * 1024 * 1024));
            defer alloc.free(png_bytes);
            try std.testing.expectEqual(@as(u64, png_bytes.len), reported_written);
            const dec = try decodePng(alloc, png_bytes);
            defer alloc.free(dec.pixels);
            try std.testing.expectEqualSlices(u8, raw, dec.pixels);
        }

        // Verify shared PngPoolHandle shrinks worker count to respect MAX_WORKER_MEM_BUDGET on much wider pages
        const cpus = std.Thread.getCpuCount() catch 1;
        if (cpus >= 2) {
            var wide_handle = PngPoolHandle{
                .pool = try PngWorkerPool.init(alloc, io, 8, 601),
            };
            defer wide_handle.deinit();

            const wide_w: u32 = 2_500_000; // bytes_per_row = 7.5 MB => max_by_mem = 2 (for 16 MB budget)
            const wide_h: u32 = 4;
            const wide_raw = try alloc.alloc(u8, @as(usize, wide_w) * wide_h * 3);
            defer alloc.free(wide_raw);
            @memset(wide_raw, 0);

            {
                const wf = try std.Io.Dir.cwd().createFile(io, tmp_path, .{});
                defer wf.close(io);
                var wide_writer = try StreamingPngWriter.initWithPool(alloc, io, wf, wide_w, wide_h, .rgb, 72, &wide_handle);
                defer wide_writer.deinit();
                try wide_writer.writeBatch(wide_raw, wide_h);
                try wide_writer.finish();
            }

            try std.testing.expect(wide_handle.pool != null);
            try std.testing.expectEqual(@as(usize, 2), wide_handle.pool.?.num_workers);
        }

        // Synthesize minimal palette (color_type=3) IHDR chunk and verify UnsupportedColorType
        var pal_png: [8 + 25 + 12]u8 = undefined;
        @memcpy(pal_png[0..8], &[_]u8{ 137, 80, 78, 71, 13, 10, 26, 10 });
        std.mem.writeInt(u32, pal_png[8..12], 13, .big);
        @memcpy(pal_png[12..16], "IHDR");
        std.mem.writeInt(u32, pal_png[16..20], 1, .big);
        std.mem.writeInt(u32, pal_png[20..24], 1, .big);
        pal_png[24] = 8; // bit depth
        pal_png[25] = 3; // ColorType.palette
        pal_png[26] = 0;
        pal_png[27] = 0;
        pal_png[28] = 0;
        var ihdr_crc = Crc32.init();
        ihdr_crc.update(pal_png[12..29]);
        std.mem.writeInt(u32, pal_png[29..33], ihdr_crc.final(), .big);
        std.mem.writeInt(u32, pal_png[33..37], 0, .big);
        @memcpy(pal_png[37..41], "IEND");
        var iend_crc = Crc32.init();
        iend_crc.update("IEND");
        std.mem.writeInt(u32, pal_png[41..45], iend_crc.final(), .big);
        try std.testing.expectError(error.UnsupportedColorType, decodePng(alloc, &pal_png));

        // Zero dimensions must return InvalidDimensions and extreme DPI must clamp pHYs instead of panicking
        {
            const f0 = try std.Io.Dir.cwd().createFile(io, tmp_path, .{});
            defer f0.close(io);
            try std.testing.expectError(error.InvalidDimensions, StreamingPngWriter.init(alloc, io, f0, 0, 1, .rgb, 72));
            try std.testing.expectError(error.InvalidDimensions, StreamingPngWriter.init(alloc, io, f0, 1, 0, .rgb, 72));
        }
        {
            {
                const f_dpi = try std.Io.Dir.cwd().createFile(io, tmp_path, .{});
                defer f_dpi.close(io);
                var w_dpi = try StreamingPngWriter.init(alloc, io, f_dpi, 1, 1, .rgb, std.math.maxInt(u32));
                defer w_dpi.deinit();
                try w_dpi.writeScanline(&.{ 10, 20, 30 });
                try w_dpi.finish();
            }

            const png_bytes = try std.Io.Dir.cwd().readFileAlloc(io, tmp_path, alloc, .limited(64 * 1024));
            defer alloc.free(png_bytes);
            const dec = try decodePng(alloc, png_bytes);
            defer alloc.free(dec.pixels);
            try std.testing.expectEqualSlices(u8, &.{ 10, 20, 30 }, dec.pixels);
        }
    }
}

test "PngWorkerPool clamps num_workers=0 and handles 16-worker dispatch contention" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    // 1. num_workers == 0 must clamp safely to 1 worker instead of panicking
    {
        const pool0 = try PngWorkerPool.init(alloc, io, 0, 64);
        defer pool0.deinit();
        try std.testing.expectEqual(@as(usize, 1), pool0.num_workers);
    }

    // 2. High-contention 16-worker pool dispatching multiple waves
    {
        const w: usize = 64;
        const h: usize = 32;
        const bpr = w * 3;
        const pixels = try alloc.alloc(u8, bpr * h);
        defer alloc.free(pixels);
        for (pixels, 0..) |*b, idx| b.* = @truncate(idx *% 31 +% 5);

        const pool16 = try PngWorkerPool.init(alloc, io, 16, bpr + 1);
        defer pool16.deinit();
        try std.testing.expectEqual(@as(usize, 16), pool16.num_workers);

        var tasks: [16]ParallelChunkTask = @splat(ParallelChunkTask{ .start_row = 0, .end_row = 0 });
        defer for (&tasks) |*t| t.compressed.deinit(alloc);

        for (0..16) |ti| {
            tasks[ti].start_row = ti * 2;
            tasks[ti].end_row = (ti + 1) * 2;
        }

        for (0..4) |_| {
            var job = ParallelJob{
                .pixels = pixels,
                .batch_prev_row = null,
                .bytes_per_row = bpr,
                .bpp = 3,
                .tasks = &tasks,
                .next_idx = std.atomic.Value(usize).init(0),
            };
            pool16.dispatch(&job);
            for (&tasks) |*t| {
                try std.testing.expect(t.err == null);
                try std.testing.expect(t.compressed.items.len > 0);
                try std.testing.expectEqual(@as(usize, 2 * (bpr + 1)), t.uncompressed_len);
            }
        }
    }
}
