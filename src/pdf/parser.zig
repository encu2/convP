const std = @import("std");
const types = @import("types.zig");
const Object = types.Object;
const Dict = types.Dict;
const DictEntry = types.DictEntry;
const Ref = types.Ref;
const Rect = types.Rect;
const Lexer = @import("lexer.zig").Lexer;
const TokenType = @import("lexer.zig").TokenType;
const Token = @import("lexer.zig").Token;
const inflate = @import("../compress/inflate.zig");
const deflate = @import("../compress/deflate.zig");
const predictor = @import("predictor.zig");
const jpeg = @import("../image/jpeg.zig");
const jpx = @import("../image/jpx.zig");

pub const XRefEntry = struct {
    offset: usize = 0,
    in_use: bool = true,
    is_compressed: bool = false,
    stream_obj_id: u32 = 0,
};

pub const DecodedStream = struct {
    data: []const u8,
    owned: bool = false,
    image_width: ?u32 = null,
    image_height: ?u32 = null,
    image_channels: ?u8 = null,
    jpx_bpc: ?u8 = null,
    jpx_has_alpha: bool = false,
};

pub const Page = struct {
    page_num: u32,
    media_box: Rect,
    crop_box: Rect,
    contents_obj: ?Object = null,
    contents_data: ?[]const u8 = null,
    resources: ?Dict = null,
};

const CachedObjStm = struct {
    data: []const u8,
    offsets: std.AutoHashMapUnmanaged(u32, usize) = .empty,
};

pub const PdfDocument = struct {
    const MAX_RECURSION_DEPTH: u32 = 64;
    const MAX_REF_HOPS: u32 = 16;
    const MAX_XREF_PREV_CHAIN: usize = 64;

    arena: std.heap.ArenaAllocator,
    data: []const u8,
    xref: std.AutoHashMapUnmanaged(u32, XRefEntry),
    obj_cache: std.AutoHashMapUnmanaged(u32, Object),
    objstm_cache: std.AutoHashMapUnmanaged(u32, CachedObjStm),
    active_obj_ids: [MAX_RECURSION_DEPTH]u32 = undefined,
    active_obj_count: usize = 0,
    root_dict: Dict,
    pages: std.ArrayList(Page),

    pub fn init(allocator: std.mem.Allocator, data: []const u8) !PdfDocument {
        var doc = PdfDocument{
            .arena = std.heap.ArenaAllocator.init(allocator),
            .data = data,
            .xref = .empty,
            .obj_cache = .empty,
            .objstm_cache = .empty,
            .root_dict = .{ .entries = &.{} },
            .pages = .empty,
        };

        errdefer doc.deinit();

        try doc.parseXRefAndCatalog();
        try doc.loadPages();

        return doc;
    }

    pub fn deinit(self: *PdfDocument) void {
        self.arena.deinit();
    }

    fn findStartXRef(self: *PdfDocument) !usize {
        const scan_len = @min(self.data.len, 2048);
        const tail = self.data[self.data.len - scan_len ..];
        var pos = std.mem.lastIndexOf(u8, tail, "startxref") orelse return error.MissingStartXRef;
        pos += "startxref".len;

        var lexer = Lexer.init(tail[pos..]);
        const tok = try lexer.nextToken(null);
        if (tok.token_type != .integer) return error.InvalidStartXRef;
        if (tok.int_val < 0) return error.InvalidStartXRefOffset;
        const off = std.math.cast(usize, tok.int_val) orelse return error.InvalidStartXRefOffset;
        if (off >= self.data.len) return error.InvalidStartXRefOffset;
        return off;
    }

    fn parseXRefAndCatalog(self: *PdfDocument) !void {
        const alloc = self.arena.allocator();
        const start_offset = try self.findStartXRef();
        var has_trailer = false;
        var root_obj_opt: ?Object = null;
        var encrypt_obj_opt: ?Object = null;

        var visited_offsets: [MAX_XREF_PREV_CHAIN]usize = undefined;
        var visited_count: usize = 0;

        var cur_offset = start_offset;
        while (true) {
            if (cur_offset >= self.data.len) break;

            // Detect /Prev cycles or excessive incremental chains
            var seen = false;
            for (visited_offsets[0..visited_count]) |prev| {
                if (prev == cur_offset) {
                    seen = true;
                    break;
                }
            }
            if (seen or visited_count >= MAX_XREF_PREV_CHAIN) break;
            visited_offsets[visited_count] = cur_offset;
            visited_count += 1;

            var lexer = Lexer.init(self.data[cur_offset..]);
            const first_tok = try lexer.nextToken(null);

            if (first_tok.token_type == .keyword and std.mem.eql(u8, first_tok.slice, "xref")) {
                while (true) {
                    const start_tok = try lexer.nextToken(null);
                    if (start_tok.token_type == .keyword and std.mem.eql(u8, start_tok.slice, "trailer")) {
                        break;
                    }
                    if (start_tok.token_type != .integer) break;
                    const count_tok = try lexer.nextToken(null);
                    if (count_tok.token_type != .integer) break;

                    const first_id = std.math.cast(u32, start_tok.int_val) orelse break;
                    const count = std.math.cast(u32, count_tok.int_val) orelse break;

                    for (0..count) |i| {
                        const off_tok = try lexer.nextToken(null);
                        if (off_tok.token_type != .integer) break;
                        const gen_tok = try lexer.nextToken(null);
                        if (gen_tok.token_type != .integer) break;
                        const flag_tok = try lexer.nextToken(null);
                        if (flag_tok.token_type != .keyword) break;

                        const obj_id = std.math.add(u32, first_id, @as(u32, @intCast(i))) catch break;
                        const off = std.math.cast(usize, off_tok.int_val) orelse continue;
                        const in_use = flag_tok.slice.len > 0 and flag_tok.slice[0] == 'n';

                        if (!self.xref.contains(obj_id)) {
                            try self.xref.put(alloc, obj_id, .{
                                .offset = off,
                                .in_use = in_use,
                            });
                        }
                    }
                }

                // Read trailer dictionary
                const dict_obj = try self.parseObjectAt(&lexer);
                if (dict_obj == .dict) {
                    has_trailer = true;
                    if (root_obj_opt == null) root_obj_opt = dict_obj.dict.get("Root");
                    if (encrypt_obj_opt == null) encrypt_obj_opt = dict_obj.dict.get("Encrypt");
                    // PDF 1.5+ hybrid-reference file: parse companion /XRefStm if present
                    if (dict_obj.dict.getInt("XRefStm")) |xref_stm_off| {
                        if (std.math.cast(usize, xref_stm_off)) |xso| {
                            if (xso < self.data.len) {
                                var xs_lexer = Lexer.init(self.data[xso..]);
                                const xs_id = try xs_lexer.nextToken(null);
                                const xs_gen = try xs_lexer.nextToken(null);
                                const xs_kw = try xs_lexer.nextToken(null);
                                if (xs_id.token_type == .integer and xs_gen.token_type == .integer and
                                    xs_kw.token_type == .keyword and std.mem.eql(u8, xs_kw.slice, "obj"))
                                {
                                    const xs_obj = try self.parseObjectAt(&xs_lexer);
                                    if (xs_obj == .stream) {
                                        if (root_obj_opt == null) root_obj_opt = xs_obj.stream.dict.get("Root");
                                        if (encrypt_obj_opt == null) encrypt_obj_opt = xs_obj.stream.dict.get("Encrypt");
                                        try self.parseXRefStream(xs_obj.stream);
                                    }
                                }
                            }
                        }
                    }
                    if (dict_obj.dict.getInt("Prev")) |prev_off| {
                        if (std.math.cast(usize, prev_off)) |po| {
                            if (po < self.data.len) {
                                cur_offset = po;
                                continue;
                            }
                        }
                    }
                }
                break;
            } else if (first_tok.token_type == .integer) {
                // Modern PDF 1.5+ compressed XRef Stream
                const gen_tok = try lexer.nextToken(null);
                const obj_kw = try lexer.nextToken(null);
                if (gen_tok.token_type == .integer and obj_kw.token_type == .keyword and std.mem.eql(u8, obj_kw.slice, "obj")) {
                    const obj = try self.parseObjectAt(&lexer);
                    if (obj == .stream) {
                        try self.parseXRefStream(obj.stream);
                        has_trailer = true;
                        if (root_obj_opt == null) root_obj_opt = obj.stream.dict.get("Root");
                        if (encrypt_obj_opt == null) encrypt_obj_opt = obj.stream.dict.get("Encrypt");
                        if (obj.stream.dict.getInt("Prev")) |prev_off| {
                            if (std.math.cast(usize, prev_off)) |po| {
                                if (po < self.data.len) {
                                    cur_offset = po;
                                    continue;
                                }
                            }
                        }
                    }
                }
                break;
            } else {
                break;
            }
        }

        if (!has_trailer) return error.MissingTrailer;
        if (encrypt_obj_opt) |enc_obj| {
            const resolved_enc: ?Object = self.resolveObject(enc_obj) catch |err| switch (err) {
                error.OutOfMemory, error.CircularReference => return err,
                else => null,
            };
            if (resolved_enc == null or resolved_enc.? != .null) {
                return error.EncryptedPdfUnsupported;
            }
        }
        const root_obj = root_obj_opt orelse return error.MissingRootCatalog;
        const resolved_root = try self.resolveObject(root_obj);
        self.root_dict = switch (resolved_root) {
            .dict => |d| d,
            else => return error.InvalidRootCatalog,
        };
    }

    fn parseXRefStreamEntries(
        self: *PdfDocument,
        decomp: []const u8,
        offset: *usize,
        w0: usize,
        w1: usize,
        w2: usize,
        start_id: u32,
        count: u32,
    ) !void {
        const alloc = self.arena.allocator();
        const entry_size = w0 + w1 + w2;
        for (0..count) |k| {
            if (offset.* + entry_size > decomp.len) break;
            const chunk = decomp[offset.* .. offset.* + entry_size];
            offset.* += entry_size;

            const t = readBE(chunk[0..w0], 1);
            const f2 = readBE(chunk[w0 .. w0 + w1], 0);
            _ = readBE(chunk[w0 + w1 .. entry_size], 0);

            const obj_id = std.math.add(u32, start_id, @as(u32, @intCast(k))) catch break;
            if (!self.xref.contains(obj_id)) {
                if (t == 0) {
                    // Free entry: record so older /Prev XRef sections do not resurrect freed objects
                    try self.xref.put(alloc, obj_id, .{
                        .offset = f2,
                        .in_use = false,
                    });
                } else if (t == 1) {
                    try self.xref.put(alloc, obj_id, .{
                        .offset = f2,
                        .in_use = true,
                    });
                } else if (t == 2) {
                    try self.xref.put(alloc, obj_id, .{
                        .is_compressed = true,
                        .stream_obj_id = @truncate(f2),
                        .in_use = true,
                    });
                }
            }
        }
    }

    fn parseXRefStream(self: *PdfDocument, stream: types.Stream) !void {
        const decomp = try self.decompressStream(stream);
        const w_arr = stream.dict.getArray("W") orelse return error.InvalidXRefStream;
        if (w_arr.len < 3) return error.InvalidXRefStream;

        const w0_i = w_arr[0].asInt() orelse return error.InvalidXRefStream;
        const w1_i = w_arr[1].asInt() orelse return error.InvalidXRefStream;
        const w2_i = w_arr[2].asInt() orelse return error.InvalidXRefStream;
        if (w0_i < 0 or w0_i > 8 or w1_i < 0 or w1_i > 8 or w2_i < 0 or w2_i > 8) {
            return error.InvalidXRefStream;
        }
        const w0: usize = @intCast(w0_i);
        const w1: usize = @intCast(w1_i);
        const w2: usize = @intCast(w2_i);
        const entry_size = w0 + w1 + w2;
        if (entry_size == 0) return;

        var offset: usize = 0;
        if (stream.dict.getArray("Index")) |idx_arr| {
            var i: usize = 0;
            while (i + 1 < idx_arr.len) : (i += 2) {
                const start_id = std.math.cast(u32, idx_arr[i].asInt() orelse 0) orelse return error.InvalidXRefStream;
                const count = std.math.cast(u32, idx_arr[i + 1].asInt() orelse 0) orelse return error.InvalidXRefStream;
                try self.parseXRefStreamEntries(decomp, &offset, w0, w1, w2, start_id, count);
            }
        } else {
            const total_entries = std.math.cast(u32, stream.dict.getInt("Size") orelse 0) orelse return error.InvalidXRefStream;
            try self.parseXRefStreamEntries(decomp, &offset, w0, w1, w2, 0, total_entries);
        }
    }

    fn readBE(bytes: []const u8, default_val: usize) usize {
        if (bytes.len == 0) return default_val;
        var val: u64 = 0;
        for (bytes) |b| {
            val = (val << 8) | b;
        }
        return @truncate(val);
    }

    pub fn resolveObject(self: *PdfDocument, obj: Object) anyerror!Object {
        var cur = obj;
        var hops: u32 = 0;
        while (cur == .ref) {
            if (hops >= MAX_REF_HOPS) return error.CircularReference;
            cur = try self.getObjectByIdDepth(cur.ref.id, hops);
            hops += 1;
        }
        return cur;
    }

    pub fn getObjectById(self: *PdfDocument, id: u32) anyerror!Object {
        return self.getObjectByIdDepth(id, 0);
    }

    fn getObjectByIdDepth(self: *PdfDocument, id: u32, depth: u32) anyerror!Object {
        if (depth >= MAX_REF_HOPS) return error.CircularReference;

        if (self.obj_cache.get(id)) |cached| {
            return cached;
        }

        // Guard against direct or indirect cycles across nested resolveObject/parseObjectAt/decompressStream calls
        for (self.active_obj_ids[0..self.active_obj_count]) |active_id| {
            if (active_id == id) return error.CircularReference;
        }
        if (self.active_obj_count >= MAX_RECURSION_DEPTH) return error.CircularReference;
        self.active_obj_ids[self.active_obj_count] = id;
        self.active_obj_count += 1;
        defer self.active_obj_count -= 1;

        const entry = self.xref.get(id) orelse return error.ObjectNotFound;
        if (!entry.in_use) return .null;

        const alloc = self.arena.allocator();

        if (entry.is_compressed) {
            if (entry.stream_obj_id == id) return error.CircularReference;

            // Reuse cached decompressed ObjStm and pre-parsed offset table
            const cached_stm = if (self.objstm_cache.getPtr(entry.stream_obj_id)) |ptr|
                ptr
            else blk: {
                const parent_stream_obj = try self.getObjectByIdDepth(entry.stream_obj_id, depth + 1);
                const stm = switch (parent_stream_obj) {
                    .stream => |s| s,
                    else => return error.InvalidObjectStream,
                };
                const decomp = try self.decompressStream(stm);
                const first = std.math.cast(usize, stm.dict.getInt("First") orelse 0) orelse return error.InvalidObjectStream;
                const count = std.math.cast(usize, stm.dict.getInt("N") orelse 0) orelse return error.InvalidObjectStream;

                var offsets: std.AutoHashMapUnmanaged(u32, usize) = .empty;
                var hdr_lexer = Lexer.init(decomp[0..@min(first, decomp.len)]);
                for (0..count) |_| {
                    const oid_tok = try hdr_lexer.nextToken(null);
                    const off_tok = try hdr_lexer.nextToken(null);
                    if (oid_tok.token_type != .integer or off_tok.token_type != .integer) break;
                    const oid = std.math.cast(u32, oid_tok.int_val) orelse continue;
                    const rel_off = std.math.cast(usize, off_tok.int_val) orelse continue;
                    const abs_off = std.math.add(usize, first, rel_off) catch continue;
                    if (abs_off < decomp.len) {
                        try offsets.put(alloc, oid, abs_off);
                    }
                }

                try self.objstm_cache.put(alloc, entry.stream_obj_id, .{
                    .data = decomp,
                    .offsets = offsets,
                });
                break :blk self.objstm_cache.getPtr(entry.stream_obj_id).?;
            };

            if (cached_stm.offsets.get(id)) |off| {
                var obj_lexer = Lexer.init(cached_stm.data[off..]);
                const parsed = try self.parseObjectAtDepth(&obj_lexer, 0, alloc);
                try self.obj_cache.put(alloc, id, parsed);
                return parsed;
            }
            return error.ObjectNotFoundInStream;
        }

        if (entry.offset >= self.data.len) return error.InvalidObjectOffset;

        var lexer = Lexer.init(self.data[entry.offset..]);
        const id_tok = try lexer.nextToken(null);
        const gen_tok = try lexer.nextToken(null);
        const obj_kw = try lexer.nextToken(null);

        if (id_tok.token_type != .integer or gen_tok.token_type != .integer or
            obj_kw.token_type != .keyword or !std.mem.eql(u8, obj_kw.slice, "obj"))
        {
            return error.MalformedObjectHeader;
        }

        const parsed = try self.parseObjectAtDepth(&lexer, 0, alloc);
        try self.obj_cache.put(alloc, id, parsed);
        return parsed;
    }

    pub fn parseObjectAt(self: *PdfDocument, lexer: *Lexer) anyerror!Object {
        return self.parseObjectAtDepth(lexer, 0, self.arena.allocator());
    }

    pub fn parseObjectAtAlloc(self: *PdfDocument, lexer: *Lexer, out_alloc: std.mem.Allocator) anyerror!Object {
        return self.parseObjectAtDepth(lexer, 0, out_alloc);
    }

    fn parseObjectAtDepth(self: *PdfDocument, lexer: *Lexer, depth: u32, alloc: std.mem.Allocator) anyerror!Object {
        if (depth >= MAX_RECURSION_DEPTH) return error.NestingTooDeep;

        const tok = try lexer.nextToken(alloc);

        switch (tok.token_type) {
            .eof => return .null,
            .integer => {
                // Lookahead for indirect reference: "id gen R"
                const saved_cursor = lexer.cursor;
                const next1 = try lexer.nextToken(null);
                if (next1.token_type == .integer) {
                    const next2 = try lexer.nextToken(null);
                    if (next2.token_type == .keyword and std.mem.eql(u8, next2.slice, "R")) {
                        if (std.math.cast(u32, tok.int_val)) |ref_id| {
                            if (std.math.cast(u16, next1.int_val) != null) {
                                return Object{
                                    .ref = .{
                                        .id = ref_id,
                                    },
                                };
                            }
                        }
                    }
                }
                lexer.cursor = saved_cursor;
                return Object{ .int = tok.int_val };
            },
            .real => return Object{ .real = tok.real_val },
            .name => return Object{ .name = tok.slice },
            .string => return Object{ .string = tok.slice },
            .dict_begin => {
                var entries: std.ArrayList(DictEntry) = .empty;
                errdefer entries.deinit(alloc);
                while (true) {
                    lexer.skipWhitespaceAndComments();
                    if (lexer.cursor >= lexer.buffer.len) break;
                    if (lexer.buffer[lexer.cursor] == '>') {
                        _ = try lexer.nextToken(null);
                        break;
                    }
                    const key_tok = try lexer.nextToken(alloc);
                    if (key_tok.token_type == .dict_end) break;
                    if (key_tok.token_type != .name) break;

                    const val_obj = try self.parseObjectAtDepth(lexer, depth + 1, alloc);
                    try entries.append(alloc, .{ .key = key_tok.slice, .val = val_obj });
                }

                const dict = Dict{ .entries = try entries.toOwnedSlice(alloc) };

                // Check if followed by "stream"
                const saved_cursor = lexer.cursor;
                const next = try lexer.nextToken(null);
                if (next.token_type == .keyword and std.mem.eql(u8, next.slice, "stream")) {
                    // Consume newline after "stream"
                    var cur = lexer.cursor;
                    if (cur < lexer.buffer.len and lexer.buffer[cur] == '\r') cur += 1;
                    if (cur < lexer.buffer.len and lexer.buffer[cur] == '\n') cur += 1;
                    const stream_start = cur;

                    // Determine length (overflow-safe across 32-bit and 64-bit)
                    var len_bytes: ?usize = null;
                    if (dict.get("Length")) |len_obj| {
                        const resolved_len: ?Object = self.resolveObject(len_obj) catch |err| switch (err) {
                            error.OutOfMemory, error.CircularReference => return err,
                            else => null,
                        };
                        if (resolved_len) |rl| {
                            if (rl.asInt()) |l| {
                                if (std.math.cast(usize, l)) |lu| {
                                    if (lu <= lexer.buffer.len - stream_start) {
                                        len_bytes = lu;
                                    }
                                }
                            }
                        }
                    }

                    const stream_data = if (len_bytes) |l| blk: {
                        lexer.cursor = stream_start + l;
                        _ = try lexer.nextToken(null); // consume "endstream"
                        break :blk lexer.buffer[stream_start .. stream_start + l];
                    } else blk: {
                        // Scan forward for "endstream" without OOB if missing
                        const maybe_end = std.mem.indexOf(u8, lexer.buffer[stream_start..], "endstream");
                        const rel_end = maybe_end orelse (lexer.buffer.len - stream_start);
                        var end = stream_start + rel_end;
                        while (end > stream_start and (lexer.buffer[end - 1] == '\r' or lexer.buffer[end - 1] == '\n')) {
                            end -= 1;
                        }
                        lexer.cursor = if (maybe_end != null)
                            @min(lexer.buffer.len, stream_start + rel_end + "endstream".len)
                        else
                            lexer.buffer.len;
                        break :blk lexer.buffer[stream_start..end];
                    };

                    return Object{ .stream = .{ .dict = dict, .data = stream_data } };
                }

                lexer.cursor = saved_cursor;
                return Object{ .dict = dict };
            },
            .array_begin => {
                var items: std.ArrayList(Object) = .empty;
                errdefer items.deinit(alloc);
                while (true) {
                    lexer.skipWhitespaceAndComments();
                    if (lexer.cursor >= lexer.buffer.len) break;
                    if (lexer.buffer[lexer.cursor] == ']') {
                        _ = try lexer.nextToken(null);
                        break;
                    }
                    const item = try self.parseObjectAtDepth(lexer, depth + 1, alloc);
                    try items.append(alloc, item);
                }
                return Object{ .array = try items.toOwnedSlice(alloc) };
            },
            .keyword => {
                if (std.mem.eql(u8, tok.slice, "true")) return Object{ .bool = true };
                if (std.mem.eql(u8, tok.slice, "false")) return Object{ .bool = false };
                if (std.mem.eql(u8, tok.slice, "null")) return .null;
                return .null;
            },
            else => return .null,
        }
    }

    pub fn decodeAsciiHex(alloc: std.mem.Allocator, data: []const u8) ![]const u8 {
        var out: std.ArrayListUnmanaged(u8) = .{};
        errdefer out.deinit(alloc);
        var first_nibble: ?u8 = null;
        for (data) |b| {
            if (b == '>') break;
            const nib: u8 = switch (b) {
                '0'...'9' => b - '0',
                'a'...'f' => b - 'a' + 10,
                'A'...'F' => b - 'A' + 10,
                else => continue,
            };
            if (first_nibble) |first| {
                try out.append(alloc, (first << 4) | nib);
                first_nibble = null;
            } else {
                first_nibble = nib;
            }
        }
        if (first_nibble) |first| {
            try out.append(alloc, first << 4);
        }
        return try out.toOwnedSlice(alloc);
    }

    pub fn decodeAscii85(alloc: std.mem.Allocator, data: []const u8) ![]const u8 {
        var out: std.ArrayListUnmanaged(u8) = .{};
        errdefer out.deinit(alloc);
        var tuple: u64 = 0;
        var count: usize = 0;
        var i: usize = 0;

        while (i < data.len) : (i += 1) {
            const c = data[i];
            if (c == '~' and i + 1 < data.len and data[i + 1] == '>') break;
            if (c <= ' ') continue;
            if (c == 'z') {
                if (count != 0) return error.CorruptedData;
                try out.appendSlice(alloc, &[_]u8{ 0, 0, 0, 0 });
                continue;
            }
            if (c < '!' or c > 'u') return error.CorruptedData;
            tuple = tuple * 85 + (c - '!');
            count += 1;
            if (count == 5) {
                if (tuple > std.math.maxInt(u32)) return error.CorruptedData;
                try out.append(alloc, @truncate(tuple >> 24));
                try out.append(alloc, @truncate(tuple >> 16));
                try out.append(alloc, @truncate(tuple >> 8));
                try out.append(alloc, @truncate(tuple));
                tuple = 0;
                count = 0;
            }
        }

        if (count == 1) return error.CorruptedData;
        if (count > 1) {
            var k = count;
            while (k < 5) : (k += 1) {
                tuple = tuple * 85 + 84;
            }
            if (tuple > std.math.maxInt(u32)) return error.CorruptedData;
            var j: usize = 0;
            while (j < count - 1) : (j += 1) {
                const shift = @as(u6, @intCast((3 - j) * 8));
                try out.append(alloc, @truncate(tuple >> shift));
            }
        }

        return try out.toOwnedSlice(alloc);
    }

    pub fn decodeRunLength(alloc: std.mem.Allocator, data: []const u8) ![]const u8 {
        var out: std.ArrayListUnmanaged(u8) = .{};
        errdefer out.deinit(alloc);
        var i: usize = 0;
        while (i < data.len) {
            const len_byte = data[i];
            i += 1;
            if (len_byte == 128) break;
            if (len_byte < 128) {
                const count = @as(usize, len_byte) + 1;
                if (i + count > data.len) return error.CorruptedData;
                try out.appendSlice(alloc, data[i .. i + count]);
                i += count;
            } else {
                const count = 257 - @as(usize, len_byte);
                if (i >= data.len) return error.CorruptedData;
                const b = data[i];
                i += 1;
                try out.appendNTimes(alloc, b, count);
            }
        }
        return try out.toOwnedSlice(alloc);
    }

    pub fn resolveDictEntry(self: *PdfDocument, dict: Dict, key: []const u8) !?Dict {
        if (dict.get(key)) |obj| {
            const resolved = try self.resolveObject(obj);
            if (resolved == .dict) return resolved.dict;
        }
        return null;
    }

    fn resolveRectArray(self: *PdfDocument, dict: Dict, key: []const u8, fallback: Rect) !?Rect {
        const obj = dict.get(key) orelse return null;
        const resolved = try self.resolveObject(obj);
        if (resolved != .array or resolved.array.len < 4) return null;
        const arr = resolved.array;
        const raw0 = (try self.resolveObject(arr[0])).asReal() orelse fallback.llx;
        const raw1 = (try self.resolveObject(arr[1])).asReal() orelse fallback.lly;
        const raw2 = (try self.resolveObject(arr[2])).asReal() orelse fallback.urx;
        const raw3 = (try self.resolveObject(arr[3])).asReal() orelse fallback.ury;
        const v0 = if (std.math.isFinite(raw0)) raw0 else fallback.llx;
        const v1 = if (std.math.isFinite(raw1)) raw1 else fallback.lly;
        const v2 = if (std.math.isFinite(raw2)) raw2 else fallback.urx;
        const v3 = if (std.math.isFinite(raw3)) raw3 else fallback.ury;
        // Normalize diagonally opposite corners per ISO 32000-1 §7.9.5
        return Rect{
            .llx = @min(v0, v2),
            .lly = @min(v1, v3),
            .urx = @max(v0, v2),
            .ury = @max(v1, v3),
        };
    }

    pub fn decompressStream(self: *PdfDocument, stream: types.Stream) ![]const u8 {
        return self.decompressStreamAlloc(stream, self.arena.allocator());
    }

    pub fn decompressStreamAlloc(self: *PdfDocument, stream: types.Stream, out_alloc: std.mem.Allocator) ![]const u8 {
        const res = try self.decompressImageStreamAlloc(stream, out_alloc);
        return res.data;
    }

    pub fn resolveDictInt(self: *PdfDocument, dict: Dict, key: []const u8) !?i64 {
        const obj = dict.get(key) orelse return null;
        const resolved = try self.resolveObject(obj);
        return resolved.asInt();
    }

    pub fn decompressImageStreamAlloc(self: *PdfDocument, stream: types.Stream, out_alloc: std.mem.Allocator) !DecodedStream {
        var raw_data = stream.data;
        var owned_buf: ?[]const u8 = null;
        errdefer if (owned_buf) |b| out_alloc.free(b);

        var img_w: ?u32 = null;
        var img_h: ?u32 = null;
        var img_ch: ?u8 = null;
        var jpx_bpc: ?u8 = null;
        var jpx_alpha = false;

        // Collect filter names and decode parms
        var filter_names: std.ArrayListUnmanaged([]const u8) = .{};
        defer filter_names.deinit(out_alloc);
        var decode_parms_list: std.ArrayListUnmanaged(?Dict) = .{};
        defer decode_parms_list.deinit(out_alloc);

        const filter_entry = stream.dict.get("Filter") orelse stream.dict.get("F");
        if (filter_entry) |filter_obj| {
            const resolved_f = try self.resolveObject(filter_obj);
            switch (resolved_f) {
                .null => {},
                .name => |n| {
                    try filter_names.append(out_alloc, n);
                    var parm_dict: ?Dict = null;
                    const dp_entry = stream.dict.get("DecodeParms") orelse stream.dict.get("DP");
                    if (dp_entry) |dp_obj| {
                        const resolved_dp = try self.resolveObject(dp_obj);
                        if (resolved_dp == .dict) parm_dict = resolved_dp.dict;
                    }
                    try decode_parms_list.append(out_alloc, parm_dict);
                },
                .array => |arr| {
                    var dp_arr: ?[]Object = null;
                    var dp_single: ?Dict = null;
                    const dp_entry = stream.dict.get("DecodeParms") orelse stream.dict.get("DP");
                    if (dp_entry) |dp_obj| {
                        const resolved_dp = try self.resolveObject(dp_obj);
                        if (resolved_dp == .array) {
                            dp_arr = resolved_dp.array;
                        } else if (resolved_dp == .dict) {
                            dp_single = resolved_dp.dict;
                        }
                    }

                    for (arr, 0..) |item, idx| {
                        const resolved_item = try self.resolveObject(item);
                        if (resolved_item == .name) {
                            try filter_names.append(out_alloc, resolved_item.name);
                            var pdict: ?Dict = null;
                            if (dp_arr) |dpa| {
                                if (idx < dpa.len) {
                                    const r_dp = try self.resolveObject(dpa[idx]);
                                    if (r_dp == .dict) pdict = r_dp.dict;
                                }
                            } else if (dp_single) |single_dp| {
                                pdict = single_dp;
                            }
                            try decode_parms_list.append(out_alloc, pdict);
                        } else if (resolved_item != .null) {
                            return error.UnsupportedFilter;
                        }
                    }
                },
                else => return error.UnsupportedFilter,
            }
        }

        // Apply filters in pipeline order (per PDF 1.7 spec Table 5 & §7.4.1)
        for (filter_names.items, 0..) |f, i| {
            const parms = decode_parms_list.items[i];

            if (std.mem.eql(u8, f, "FlateDecode") or std.mem.eql(u8, f, "Fl")) {
                const decompressed = try inflate.decompress(out_alloc, raw_data, true);
                if (owned_buf) |prev| out_alloc.free(prev);
                owned_buf = decompressed;
                raw_data = decompressed;
                img_w = null;
                img_h = null;
                img_ch = null;
                jpx_bpc = null;
                jpx_alpha = false;

                if (parms) |p| {
                    const pred = std.math.cast(u32, (try self.resolveDictInt(p, "Predictor")) orelse 1) orelse return error.InvalidParameters;
                    if (pred > 1) {
                        const cols = std.math.cast(u32, (try self.resolveDictInt(p, "Columns")) orelse 1) orelse return error.InvalidParameters;
                        const colors = std.math.cast(u32, (try self.resolveDictInt(p, "Colors")) orelse 1) orelse return error.InvalidParameters;
                        const bpc = std.math.cast(u32, (try self.resolveDictInt(p, "BitsPerComponent")) orelse 8) orelse return error.InvalidParameters;
                        const predicted = try predictor.decodePredictor(out_alloc, decompressed, pred, colors, bpc, cols);
                        if (owned_buf) |prev| out_alloc.free(prev);
                        owned_buf = predicted;
                        raw_data = predicted;
                    }
                }
            } else if (std.mem.eql(u8, f, "ASCIIHexDecode") or std.mem.eql(u8, f, "AHx")) {
                const next = try decodeAsciiHex(out_alloc, raw_data);
                if (owned_buf) |prev| out_alloc.free(prev);
                owned_buf = next;
                raw_data = next;
                img_w = null;
                img_h = null;
                img_ch = null;
                jpx_bpc = null;
                jpx_alpha = false;
            } else if (std.mem.eql(u8, f, "ASCII85Decode") or std.mem.eql(u8, f, "A85")) {
                const next = try decodeAscii85(out_alloc, raw_data);
                if (owned_buf) |prev| out_alloc.free(prev);
                owned_buf = next;
                raw_data = next;
                img_w = null;
                img_h = null;
                img_ch = null;
                jpx_bpc = null;
                jpx_alpha = false;
            } else if (std.mem.eql(u8, f, "RunLengthDecode") or std.mem.eql(u8, f, "RL")) {
                const next = try decodeRunLength(out_alloc, raw_data);
                if (owned_buf) |prev| out_alloc.free(prev);
                owned_buf = next;
                raw_data = next;
                img_w = null;
                img_h = null;
                img_ch = null;
                jpx_bpc = null;
                jpx_alpha = false;
            } else if (std.mem.eql(u8, f, "DCTDecode") or std.mem.eql(u8, f, "DCT")) {
                const color_transform: ?u8 = if (parms) |p|
                    if (try self.resolveDictInt(p, "ColorTransform")) |ct| std.math.cast(u8, ct) else null
                else
                    null;
                const img = try jpeg.decodePdf(out_alloc, raw_data, color_transform);
                if (owned_buf) |prev| out_alloc.free(prev);
                owned_buf = img.data;
                raw_data = img.data;
                img_w = img.width;
                img_h = img.height;
                img_ch = img.channels;
                jpx_bpc = null;
                jpx_alpha = false;
            } else if (std.mem.eql(u8, f, "JPXDecode") or std.mem.eql(u8, f, "JPX")) {
                const img = try jpx.decode(out_alloc, raw_data);
                if (owned_buf) |prev| out_alloc.free(prev);
                owned_buf = img.data;
                raw_data = img.data;
                img_w = img.width;
                img_h = img.height;
                img_ch = img.channels;
                jpx_bpc = img.bpc;
                jpx_alpha = img.has_alpha;
            } else {
                return error.UnsupportedFilter;
            }
        }

        return .{
            .data = raw_data,
            .owned = (owned_buf != null),
            .image_width = img_w,
            .image_height = img_h,
            .image_channels = img_ch,
            .jpx_bpc = jpx_bpc,
            .jpx_has_alpha = jpx_alpha,
        };
    }

    pub fn loadContentsObject(self: *PdfDocument, maybe_contents: ?Object) ![]const u8 {
        return self.loadContentsObjectAlloc(maybe_contents, self.arena.allocator());
    }

    pub fn loadContentsObjectAlloc(self: *PdfDocument, maybe_contents: ?Object, out_alloc: std.mem.Allocator) ![]const u8 {
        const contents_obj = maybe_contents orelse return &.{};
        const resolved_contents = try self.resolveObject(contents_obj);
        switch (resolved_contents) {
            .stream => |s| {
                const decoded = try self.decompressImageStreamAlloc(s, out_alloc);
                if (decoded.owned) return decoded.data;
                return try out_alloc.dupe(u8, decoded.data);
            },
            .array => |arr| {
                var contents_buf: std.ArrayList(u8) = .empty;
                errdefer contents_buf.deinit(out_alloc);
                for (arr) |item| {
                    const resolved_item = try self.resolveObject(item);
                    if (resolved_item == .stream) {
                        const decoded = try self.decompressImageStreamAlloc(resolved_item.stream, out_alloc);
                        defer if (decoded.owned) out_alloc.free(decoded.data);
                        try contents_buf.appendSlice(out_alloc, decoded.data);
                        try contents_buf.append(out_alloc, '\n');
                    }
                }
                return try contents_buf.toOwnedSlice(out_alloc);
            },
            else => return &.{},
        }
    }

    pub fn getPageContents(self: *PdfDocument, page: *Page) ![]const u8 {
        if (page.contents_data) |cd| return cd;
        const loaded = try self.loadContentsObject(page.contents_obj);
        page.contents_data = loaded;
        return loaded;
    }

    fn loadPages(self: *PdfDocument) !void {
        const pages_ref = self.root_dict.get("Pages") orelse return error.MissingPagesTree;
        const resolved_pages = try self.resolveObject(pages_ref);
        const pages_dict = switch (resolved_pages) {
            .dict => |d| d,
            else => return error.InvalidPagesTree,
        };

        try self.collectPagesFromNode(pages_dict, null, null, null, 0);
    }

    fn collectPagesFromNode(
        self: *PdfDocument,
        node: Dict,
        inherited_media_box: ?Rect,
        inherited_crop_box: ?Rect,
        inherited_resources: ?Dict,
        depth: u32,
    ) anyerror!void {
        if (depth >= MAX_RECURSION_DEPTH) return error.NestingTooDeep;

        const alloc = self.arena.allocator();
        const node_type = node.getName("Type") orelse "";

        const default_box = Rect{ .llx = 0, .lly = 0, .urx = 612, .ury = 792 };
        var media_box = inherited_media_box;
        if (try self.resolveRectArray(node, "MediaBox", default_box)) |mb| {
            media_box = mb;
        }

        var crop_box = inherited_crop_box;
        if (try self.resolveRectArray(node, "CropBox", media_box orelse default_box)) |cb| {
            crop_box = cb;
        }

        var resources_dict = inherited_resources;
        if (node.get("Resources")) |res_obj| {
            const resolved_res = try self.resolveObject(res_obj);
            if (resolved_res == .dict) {
                resources_dict = resolved_res.dict;
            }
        }

        if (std.mem.eql(u8, node_type, "Page")) {
            const mbox = media_box orelse default_box;
            // ISO 32000-1 §14.11.2.1: effective CropBox is bounded by MediaBox
            const cbox = if (crop_box) |cb| blk: {
                const ix0 = @max(mbox.llx, cb.llx);
                const iy0 = @max(mbox.lly, cb.lly);
                const ix1 = @min(mbox.urx, cb.urx);
                const iy1 = @min(mbox.ury, cb.ury);
                if (ix1 > ix0 and iy1 > iy0) {
                    break :blk Rect{ .llx = ix0, .lly = iy0, .urx = ix1, .ury = iy1 };
                }
                break :blk mbox;
            } else mbox;

            // Lazy: store /Contents reference without decompressing unrequested pages
            try self.pages.append(alloc, .{
                .page_num = @intCast(self.pages.items.len + 1),
                .media_box = mbox,
                .crop_box = cbox,
                .contents_obj = node.get("Contents"),
                .contents_data = null,
                .resources = resources_dict,
            });
        } else if (std.mem.eql(u8, node_type, "Pages")) {
            if (node.get("Kids")) |kids_obj| {
                const resolved_kids = try self.resolveObject(kids_obj);
                if (resolved_kids == .array) {
                    for (resolved_kids.array) |kid_obj| {
                        const resolved_kid = try self.resolveObject(kid_obj);
                        if (resolved_kid == .dict) {
                            try self.collectPagesFromNode(resolved_kid.dict, media_box, crop_box, resources_dict, depth + 1);
                        }
                    }
                }
            }
        }
    }
};

test "parse minimal pdf document" {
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

    try std.testing.expectEqual(@as(usize, 1), doc.pages.items.len);
    const p1 = &doc.pages.items[0];
    try std.testing.expectEqual(@as(f64, 300), p1.media_box.width());
    try std.testing.expectEqual(@as(f64, 200), p1.media_box.height());
    // Lazy content loading: not eagerly decompressed during init
    try std.testing.expect(p1.contents_data == null);
    const contents = try doc.getPageContents(p1);
    try std.testing.expectEqualStrings("0 0 100 100 re f", contents);
}

test "parser hardening: ASCII85 overflow, missing endstream, /Prev cycle, multi-hop refs, inherited CropBox" {
    const alloc = std.testing.allocator;

    // 1. ASCII85 u32 overflow ("uuuuu" > 2^32 - 1) and single trailing char must error cleanly
    try std.testing.expectError(error.CorruptedData, PdfDocument.decodeAscii85(alloc, "uuuuu~>"));
    try std.testing.expectError(error.CorruptedData, PdfDocument.decodeAscii85(alloc, "a~>"));

    // 2. Missing endstream without OOB slice panic + indirect MediaBox + inherited CropBox
    const pdf_indirect =
        "%PDF-1.4\n" ++
        "1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n" ++
        "2 0 obj\n<< /Type /Pages /Kids 6 0 R /Count 1 /MediaBox 7 0 R /CropBox [10 20 110 120] >>\nendobj\n" ++
        "3 0 obj\n<< /Type /Page /Parent 2 0 R /Contents 4 0 R >>\nendobj\n" ++
        "4 0 obj\n<< >>\nstream\n0 0 10 10 re f" ++
        "\nendobj\n" ++
        "6 0 obj\n[3 0 R]\nendobj\n" ++
        "7 0 obj\n[0 0 200 300]\nendobj\n";
    // Build xref dynamically for exact offsets
    var pdf_buf: std.ArrayList(u8) = .empty;
    defer pdf_buf.deinit(alloc);
    try pdf_buf.appendSlice(alloc, pdf_indirect);
    const xref_off = pdf_buf.items.len;
    const o1 = std.mem.indexOf(u8, pdf_indirect, "1 0 obj").?;
    const o2 = std.mem.indexOf(u8, pdf_indirect, "2 0 obj").?;
    const o3 = std.mem.indexOf(u8, pdf_indirect, "3 0 obj").?;
    const o4 = std.mem.indexOf(u8, pdf_indirect, "4 0 obj").?;
    const o6 = std.mem.indexOf(u8, pdf_indirect, "6 0 obj").?;
    const o7 = std.mem.indexOf(u8, pdf_indirect, "7 0 obj").?;
    try pdf_buf.writer(alloc).print(
        "xref\n0 8\n" ++
            "0000000000 65535 f \n" ++
            "{d:0>10} 00000 n \n" ++
            "{d:0>10} 00000 n \n" ++
            "{d:0>10} 00000 n \n" ++
            "{d:0>10} 00000 n \n" ++
            "0000000000 65535 f \n" ++
            "{d:0>10} 00000 n \n" ++
            "{d:0>10} 00000 n \n" ++
            "trailer\n<< /Size 8 /Root 1 0 R /Prev {d} >>\nstartxref\n{d}\n%%EOF\n",
        .{ o1, o2, o3, o4, o6, o7, xref_off, xref_off },
    );

    var doc = try PdfDocument.init(alloc, pdf_buf.items);
    defer doc.deinit();
    try std.testing.expectEqual(@as(usize, 1), doc.pages.items.len);
    const p = &doc.pages.items[0];
    try std.testing.expectEqual(@as(f64, 200), p.media_box.width());
    try std.testing.expectEqual(@as(f64, 100), p.crop_box.width());
    const cdata = try doc.getPageContents(p);
    try std.testing.expect(std.mem.startsWith(u8, cdata, "0 0 10 10 re f"));
}

test "decodeAsciiHex and decodeAscii85" {
    const hex_data = "48656c6c6f20576f726c64>";
    const hex_decoded = try PdfDocument.decodeAsciiHex(std.testing.allocator, hex_data);
    defer std.testing.allocator.free(hex_decoded);
    try std.testing.expectEqualStrings("Hello World", hex_decoded);

    // ASCII85 for "Hello World"
    const a85_data = "87cURD]i,\"Ebo7~>";
    const a85_decoded = try PdfDocument.decodeAscii85(std.testing.allocator, a85_data);
    defer std.testing.allocator.free(a85_decoded);
    try std.testing.expectEqualStrings("Hello World", a85_decoded);
}

test "decodeRunLength" {
    // 0x02 'A' 'B' 'C', 0xFD (257 - 253 = 4) 'D', 0x80 (128 EOD)
    const rl_data = [_]u8{ 2, 'A', 'B', 'C', 253, 'D', 128 };
    const rl_decoded = try PdfDocument.decodeRunLength(std.testing.allocator, &rl_data);
    defer std.testing.allocator.free(rl_decoded);
    try std.testing.expectEqualStrings("ABCDDDD", rl_decoded);
}

test "decompressStream multi-filter pipeline in array order" {
    // Raw payload: "Hello Pipeline!"
    // Step 1: Flate-compressed
    // Step 2: ASCIIHex-encoded
    const original = "Hello Pipeline!";
    const deflated = try deflate.compress(std.testing.allocator, original);
    defer std.testing.allocator.free(deflated);

    var hex_buf: std.ArrayList(u8) = .empty;
    defer hex_buf.deinit(std.testing.allocator);
    for (deflated) |b| {
        try hex_buf.writer(std.testing.allocator).print("{x:0>2}", .{b});
    }
    try hex_buf.append(std.testing.allocator, '>');

    // Build PDF stream with /Filter [ /ASCIIHexDecode /FlateDecode ]
    var filter_arr = [_]types.Object{
        types.Object{ .name = "ASCIIHexDecode" },
        types.Object{ .name = "FlateDecode" },
    };
    var entries = [_]types.DictEntry{
        .{
            .key = "Filter",
            .val = types.Object{
                .array = &filter_arr,
            },
        },
    };
    const stm = types.Stream{
        .dict = types.Dict{ .entries = &entries },
        .data = hex_buf.items,
    };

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

    const decomp = try doc.decompressStream(stm);
    try std.testing.expectEqualStrings(original, decomp);

    // Unsupported stream filter must return error.UnsupportedFilter instead of raw bytes
    var bad_entries = [_]types.DictEntry{
        .{ .key = "Filter", .val = types.Object{ .name = "CCITTFaxDecode" } },
    };
    const bad_stm = types.Stream{
        .dict = types.Dict{ .entries = &bad_entries },
        .data = "raw_compressed_garbage",
    };
    try std.testing.expectError(error.UnsupportedFilter, doc.decompressStream(bad_stm));

    // Separate per-page arena allocation must not leak or grow doc.arena
    var page_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer page_arena.deinit();
    const page_decomp = try doc.decompressStreamAlloc(stm, page_arena.allocator());
    try std.testing.expectEqualStrings(original, page_decomp);
}

test "parser rejects encrypted PDFs with /Encrypt in trailer" {
    const body =
        "%PDF-1.4\n" ++
        "1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n" ++
        "2 0 obj\n<< /Type /Pages /Kids [] /Count 0 >>\nendobj\n" ++
        "3 0 obj\n<< /Filter /Standard /V 2 /R 3 /Length 128 >>\nendobj\n";
    const off1 = std.mem.indexOf(u8, body, "1 0 obj").?;
    const off2 = std.mem.indexOf(u8, body, "2 0 obj").?;
    const off3 = std.mem.indexOf(u8, body, "3 0 obj").?;
    const xref_off = body.len;

    const encrypted_pdf = try std.fmt.allocPrint(
        std.testing.allocator,
        "{s}xref\n0 4\n0000000000 65535 f \n{d:0>10} 00000 n \n{d:0>10} 00000 n \n{d:0>10} 00000 n \ntrailer\n<< /Size 4 /Root 1 0 R /Encrypt 3 0 R >>\nstartxref\n{d}\n%%EOF\n",
        .{ body, off1, off2, off3, xref_off },
    );
    defer std.testing.allocator.free(encrypted_pdf);

    try std.testing.expectError(error.EncryptedPdfUnsupported, PdfDocument.init(std.testing.allocator, encrypted_pdf));

    // Explicit `/Encrypt null` should NOT be rejected as encrypted
    const null_encrypt_pdf = try std.fmt.allocPrint(
        std.testing.allocator,
        "{s}xref\n0 4\n0000000000 65535 f \n{d:0>10} 00000 n \n{d:0>10} 00000 n \n{d:0>10} 00000 n \ntrailer\n<< /Size 4 /Root 1 0 R /Encrypt null >>\nstartxref\n{d}\n%%EOF\n",
        .{ body, off1, off2, off3, xref_off },
    );
    defer std.testing.allocator.free(null_encrypt_pdf);
    var doc = try PdfDocument.init(std.testing.allocator, null_encrypt_pdf);
    defer doc.deinit();

    // Incremental update whose newest trailer omits /Encrypt and /Root, inheriting them from /Prev trailer
    const base_with_xref = try std.fmt.allocPrint(
        std.testing.allocator,
        "{s}xref\n0 4\n0000000000 65535 f \n{d:0>10} 00000 n \n{d:0>10} 00000 n \n{d:0>10} 00000 n \ntrailer\n<< /Size 4 /Root 1 0 R /Encrypt 3 0 R >>\n",
        .{ body, off1, off2, off3 },
    );
    defer std.testing.allocator.free(base_with_xref);
    const inc_xref_off = base_with_xref.len;
    const inc_encrypted_pdf = try std.fmt.allocPrint(
        std.testing.allocator,
        "{s}xref\n0 0\ntrailer\n<< /Size 4 /Prev {d} >>\nstartxref\n{d}\n%%EOF\n",
        .{ base_with_xref, xref_off, inc_xref_off },
    );
    defer std.testing.allocator.free(inc_encrypted_pdf);
    try std.testing.expectError(error.EncryptedPdfUnsupported, PdfDocument.init(std.testing.allocator, inc_encrypted_pdf));
}

test "parser loadContentsObjectAlloc GPA leak-free on multi-stream Flate array and CropBox clamped to MediaBox" {
    const alloc = std.testing.allocator;
    const part1 = try deflate.compress(alloc, "0 0 10 10 re ");
    defer alloc.free(part1);
    const part2 = try deflate.compress(alloc, "f");
    defer alloc.free(part2);

    var pdf_buf: std.ArrayList(u8) = .empty;
    defer pdf_buf.deinit(alloc);
    try pdf_buf.appendSlice(alloc, "%PDF-1.4\n");
    const o1 = pdf_buf.items.len;
    try pdf_buf.appendSlice(alloc, "1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n");
    const o2 = pdf_buf.items.len;
    try pdf_buf.appendSlice(alloc, "2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n");
    const o3 = pdf_buf.items.len;
    try pdf_buf.appendSlice(alloc, "3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] /CropBox [-50 -50 200 200] /Contents [4 0 R 5 0 R] >>\nendobj\n");
    const o4 = pdf_buf.items.len;
    try pdf_buf.writer(alloc).print("4 0 obj\n<< /Filter /FlateDecode /Length {d} >>\nstream\n", .{part1.len});
    try pdf_buf.appendSlice(alloc, part1);
    try pdf_buf.appendSlice(alloc, "\nendstream\nendobj\n");
    const o5 = pdf_buf.items.len;
    try pdf_buf.writer(alloc).print("5 0 obj\n<< /Filter /FlateDecode /Length {d} >>\nstream\n", .{part2.len});
    try pdf_buf.appendSlice(alloc, part2);
    try pdf_buf.appendSlice(alloc, "\nendstream\nendobj\n");
    const xref_off = pdf_buf.items.len;
    try pdf_buf.writer(alloc).print(
        "xref\n0 6\n0000000000 65535 f \n{d:0>10} 00000 n \n{d:0>10} 00000 n \n{d:0>10} 00000 n \n{d:0>10} 00000 n \n{d:0>10} 00000 n \ntrailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n{d}\n%%EOF\n",
        .{ o1, o2, o3, o4, o5, xref_off },
    );

    var doc = try PdfDocument.init(alloc, pdf_buf.items);
    defer doc.deinit();

    // Oversized CropBox [-50 -50 200 200] must be clamped to MediaBox [0 0 100 100]
    const page = doc.pages.items[0];
    try std.testing.expectEqual(@as(f64, 100.0), page.crop_box.width());
    try std.testing.expectEqual(@as(f64, 100.0), page.crop_box.height());

    // Non-arena std.testing.allocator must free all intermediate Flate buffers without leaking!
    const combined = try doc.loadContentsObjectAlloc(page.contents_obj, alloc);
    defer alloc.free(combined);
    try std.testing.expectEqualStrings("0 0 10 10 re \nf\n", combined);
}

