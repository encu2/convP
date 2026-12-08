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
    gen: u16 = 0,
    in_use: bool = true,
    is_compressed: bool = false,
    stream_obj_id: u32 = 0,
    stream_index: u32 = 0,
};

pub const Page = struct {
    page_num: u32,
    media_box: Rect,
    crop_box: Rect,
    contents_data: []const u8,
    resources: ?Dict = null,
};

pub const PdfDocument = struct {
    arena: std.heap.ArenaAllocator,
    data: []const u8,
    xref: std.AutoHashMap(u32, XRefEntry),
    root_dict: Dict,
    pages: std.ArrayList(Page),

    pub fn init(allocator: std.mem.Allocator, data: []const u8) !PdfDocument {
        var doc = PdfDocument{
            .arena = std.heap.ArenaAllocator.init(allocator),
            .data = data,
            .xref = undefined,
            .root_dict = .{ .entries = &.{} },
            .pages = .empty,
        };
        const alloc = doc.arena.allocator();
        doc.xref = std.AutoHashMap(u32, XRefEntry).init(alloc);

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
        if (tok.int_val < 0 or tok.int_val >= self.data.len) return error.InvalidStartXRefOffset;
        return @intCast(tok.int_val);
    }

    fn parseXRefAndCatalog(self: *PdfDocument) !void {
        const start_offset = try self.findStartXRef();
        var trailer_dict: ?Dict = null;

        var cur_offset = start_offset;
        while (true) {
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

                    const first_id: u32 = @intCast(start_tok.int_val);
                    const count: u32 = @intCast(count_tok.int_val);

                    for (0..count) |i| {
                        const off_tok = try lexer.nextToken(null);
                        const gen_tok = try lexer.nextToken(null);
                        const flag_tok = try lexer.nextToken(null);

                        const obj_id = first_id + @as(u32, @intCast(i));
                        const off: usize = @intCast(off_tok.int_val);
                        const gen: u16 = @intCast(gen_tok.int_val);
                        const in_use = flag_tok.slice.len > 0 and flag_tok.slice[0] == 'n';

                        if (!self.xref.contains(obj_id)) {
                            try self.xref.put(obj_id, .{
                                .offset = off,
                                .gen = gen,
                                .in_use = in_use,
                            });
                        }
                    }
                }

                // Read trailer dictionary
                const dict_obj = try self.parseObjectAt(&lexer);
                if (dict_obj == .dict) {
                    if (trailer_dict == null) trailer_dict = dict_obj.dict;
                    if (dict_obj.dict.getInt("Prev")) |prev_off| {
                        cur_offset = @intCast(prev_off);
                        continue;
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
                        if (trailer_dict == null) trailer_dict = obj.stream.dict;
                        if (obj.stream.dict.getInt("Prev")) |prev_off| {
                            cur_offset = @intCast(prev_off);
                            continue;
                        }
                    }
                }
                break;
            } else {
                break;
            }
        }

        const tdict = trailer_dict orelse return error.MissingTrailer;
        const root_obj = tdict.get("Root") orelse return error.MissingRootCatalog;
        const resolved_root = try self.resolveObject(root_obj);
        self.root_dict = switch (resolved_root) {
            .dict => |d| d,
            else => return error.InvalidRootCatalog,
        };
    }

    fn parseXRefStream(self: *PdfDocument, stream: types.Stream) !void {
        const decomp = try self.decompressStream(stream);
        const w_arr = stream.dict.getArray("W") orelse return error.InvalidXRefStream;
        if (w_arr.len < 3) return error.InvalidXRefStream;

        const w0: usize = @intCast(w_arr[0].asInt() orelse 0);
        const w1: usize = @intCast(w_arr[1].asInt() orelse 0);
        const w2: usize = @intCast(w_arr[2].asInt() orelse 0);
        const entry_size = w0 + w1 + w2;
        if (entry_size == 0) return;

        var start_id: u32 = 0;
        const total_entries: u32 = @intCast(stream.dict.getInt("Size") orelse 0);

        if (stream.dict.getArray("Index")) |idx_arr| {
            var i: usize = 0;
            var offset: usize = 0;
            while (i + 1 < idx_arr.len) : (i += 2) {
                start_id = @intCast(idx_arr[i].asInt() orelse 0);
                const count: u32 = @intCast(idx_arr[i + 1].asInt() orelse 0);
                for (0..count) |k| {
                    if (offset + entry_size > decomp.len) break;
                    const chunk = decomp[offset .. offset + entry_size];
                    offset += entry_size;

                    const t = readBE(chunk[0..w0], 1);
                    const f2 = readBE(chunk[w0 .. w0 + w1], 0);
                    const f3 = readBE(chunk[w0 + w1 .. entry_size], 0);

                    const obj_id = start_id + @as(u32, @intCast(k));
                    if (!self.xref.contains(obj_id)) {
                        if (t == 1) {
                            try self.xref.put(obj_id, .{
                                .offset = f2,
                                .gen = @truncate(f3),
                                .in_use = true,
                            });
                        } else if (t == 2) {
                            try self.xref.put(obj_id, .{
                                .is_compressed = true,
                                .stream_obj_id = @truncate(f2),
                                .stream_index = @truncate(f3),
                                .in_use = true,
                            });
                        }
                    }
                }
            }
        } else {
            var offset: usize = 0;
            for (0..total_entries) |k| {
                if (offset + entry_size > decomp.len) break;
                const chunk = decomp[offset .. offset + entry_size];
                offset += entry_size;

                const t = readBE(chunk[0..w0], 1);
                const f2 = readBE(chunk[w0 .. w0 + w1], 0);
                const f3 = readBE(chunk[w0 + w1 .. entry_size], 0);

                const obj_id = start_id + @as(u32, @intCast(k));
                if (!self.xref.contains(obj_id)) {
                    if (t == 1) {
                        try self.xref.put(obj_id, .{
                            .offset = f2,
                            .gen = @truncate(f3),
                            .in_use = true,
                        });
                    } else if (t == 2) {
                        try self.xref.put(obj_id, .{
                            .is_compressed = true,
                            .stream_obj_id = @truncate(f2),
                            .stream_index = @truncate(f3),
                            .in_use = true,
                        });
                    }
                }
            }
        }
    }

    fn readBE(bytes: []const u8, default_val: usize) usize {
        if (bytes.len == 0) return default_val;
        var val: usize = 0;
        for (bytes) |b| {
            val = (val << 8) | b;
        }
        return val;
    }

    pub fn resolveObject(self: *PdfDocument, obj: Object) anyerror!Object {
        return switch (obj) {
            .ref => |r| try self.getObjectById(r.id),
            else => obj,
        };
    }

    pub fn getObjectById(self: *PdfDocument, id: u32) anyerror!Object {
        const entry = self.xref.get(id) orelse return error.ObjectNotFound;
        if (!entry.in_use) return .null;

        if (entry.is_compressed) {
            // Read from ObjStm
            const parent_stream_obj = try self.getObjectById(entry.stream_obj_id);
            const stm = switch (parent_stream_obj) {
                .stream => |s| s,
                else => return error.InvalidObjectStream,
            };
            const decomp = try self.decompressStream(stm);
            const first: usize = @intCast(stm.dict.getInt("First") orelse 0);
            const count: usize = @intCast(stm.dict.getInt("N") orelse 0);

            var lexer = Lexer.init(decomp);
            var target_offset: ?usize = null;
            for (0..count) |_| {
                const oid_tok = try lexer.nextToken(null);
                const off_tok = try lexer.nextToken(null);
                if (oid_tok.token_type == .integer and off_tok.token_type == .integer) {
                    if (oid_tok.int_val == id) {
                        target_offset = first + @as(usize, @intCast(off_tok.int_val));
                        break;
                    }
                }
            }

            if (target_offset) |off| {
                if (off < decomp.len) {
                    var obj_lexer = Lexer.init(decomp[off..]);
                    return try self.parseObjectAt(&obj_lexer);
                }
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

        return try self.parseObjectAt(&lexer);
    }

    pub fn parseObjectAt(self: *PdfDocument, lexer: *Lexer) anyerror!Object {
        const alloc = self.arena.allocator();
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
                        return Object{
                            .ref = .{
                                .id = @intCast(tok.int_val),
                                .gen = @truncate(@as(u64, @intCast(next1.int_val))),
                            },
                        };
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
                while (true) {
                    lexer.skipWhitespaceAndComments();
                    if (lexer.cursor >= lexer.buffer.len) break;
                    if (lexer.buffer[lexer.cursor] == '>') {
                        _ = try lexer.nextToken(null);
                        break;
                    }
                    const key_tok = try lexer.nextToken(null);
                    if (key_tok.token_type == .dict_end) break;
                    if (key_tok.token_type != .name) break;

                    const val_obj = try self.parseObjectAt(lexer);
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

                    // Determine length
                    var len_bytes: ?usize = null;
                    if (dict.get("Length")) |len_obj| {
                        const resolved_len = try self.resolveObject(len_obj);
                        if (resolved_len.asInt()) |l| {
                            if (l >= 0 and stream_start + @as(usize, @intCast(l)) <= lexer.buffer.len) {
                                len_bytes = @intCast(l);
                            }
                        }
                    }

                    const stream_data = if (len_bytes) |l| blk: {
                        lexer.cursor = stream_start + l;
                        _ = try lexer.nextToken(null); // consume "endstream"
                        break :blk lexer.buffer[stream_start .. stream_start + l];
                    } else blk: {
                        // Scan forward for "endstream"
                        const end_pos = std.mem.indexOf(u8, lexer.buffer[stream_start..], "endstream") orelse lexer.buffer.len;
                        var end = stream_start + end_pos;
                        // trim trailing \r or \n
                        while (end > stream_start and (lexer.buffer[end - 1] == '\r' or lexer.buffer[end - 1] == '\n')) {
                            end -= 1;
                        }
                        lexer.cursor = stream_start + end_pos + "endstream".len;
                        break :blk lexer.buffer[stream_start..end];
                    };

                    return Object{ .stream = .{ .dict = dict, .data = stream_data } };
                }

                lexer.cursor = saved_cursor;
                return Object{ .dict = dict };
            },
            .array_begin => {
                var items: std.ArrayList(Object) = .empty;
                while (true) {
                    lexer.skipWhitespaceAndComments();
                    if (lexer.cursor >= lexer.buffer.len) break;
                    if (lexer.buffer[lexer.cursor] == ']') {
                        _ = try lexer.nextToken(null);
                        break;
                    }
                    const item = try self.parseObjectAt(lexer);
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
        var tuple: u32 = 0;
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
                try out.append(alloc, @truncate(tuple >> 24));
                try out.append(alloc, @truncate(tuple >> 16));
                try out.append(alloc, @truncate(tuple >> 8));
                try out.append(alloc, @truncate(tuple));
                tuple = 0;
                count = 0;
            }
        }

        if (count > 0) {
            var k = count;
            while (k < 5) : (k += 1) {
                tuple = tuple * 85 + 84;
            }
            var j: usize = 0;
            while (j < count - 1) : (j += 1) {
                const shift = @as(u5, @intCast((3 - j) * 8));
                try out.append(alloc, @truncate(tuple >> shift));
            }
        }

        return try out.toOwnedSlice(alloc);
    }

    pub fn decodeRunLength(alloc: std.mem.Allocator, data: []const u8) ![]const u8 {
        var out: std.ArrayListUnmanaged(u8) = .{};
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
                for (0..count) |_| {
                    try out.append(alloc, b);
                }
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

    pub fn decompressStream(self: *PdfDocument, stream: types.Stream) ![]const u8 {
        const alloc = self.arena.allocator();
        var raw_data = stream.data;

        // Collect filter names and decode parms
        var filter_names: std.ArrayListUnmanaged([]const u8) = .{};
        var decode_parms_list: std.ArrayListUnmanaged(?Dict) = .{};

        const filter_entry = stream.dict.get("Filter") orelse stream.dict.get("F");
        if (filter_entry) |filter_obj| {
            const resolved_f = try self.resolveObject(filter_obj);
            switch (resolved_f) {
                .name => |n| {
                    try filter_names.append(alloc, n);
                    var parm_dict: ?Dict = null;
                    const dp_entry = stream.dict.get("DecodeParms") orelse stream.dict.get("DP");
                    if (dp_entry) |dp_obj| {
                        const resolved_dp = try self.resolveObject(dp_obj);
                        if (resolved_dp == .dict) parm_dict = resolved_dp.dict;
                    }
                    try decode_parms_list.append(alloc, parm_dict);
                },
                .array => |arr| {
                    var dp_arr: ?[]Object = null;
                    const dp_entry = stream.dict.get("DecodeParms") orelse stream.dict.get("DP");
                    if (dp_entry) |dp_obj| {
                        const resolved_dp = try self.resolveObject(dp_obj);
                        if (resolved_dp == .array) {
                            dp_arr = resolved_dp.array;
                        } else if (resolved_dp == .dict) {
                            // Single parms dict for all
                        }
                    }

                    for (arr, 0..) |item, idx| {
                        const resolved_item = try self.resolveObject(item);
                        if (resolved_item == .name) {
                            try filter_names.append(alloc, resolved_item.name);
                            var pdict: ?Dict = null;
                            if (dp_arr) |dpa| {
                                if (idx < dpa.len) {
                                    const r_dp = try self.resolveObject(dpa[idx]);
                                    if (r_dp == .dict) pdict = r_dp.dict;
                                }
                            } else if (stream.dict.getDict("DecodeParms") orelse stream.dict.getDict("DP")) |single_dp| {
                                pdict = single_dp;
                            }
                            try decode_parms_list.append(alloc, pdict);
                        }
                    }
                },
                else => {},
            }
        }

        // Apply filters in pipeline order (per PDF 1.7 spec Table 5 & §7.4.1)
        for (filter_names.items, 0..) |f, i| {
            const parms = decode_parms_list.items[i];

            if (std.mem.eql(u8, f, "FlateDecode") or std.mem.eql(u8, f, "Fl")) {
                const decompressed = try inflate.decompress(alloc, raw_data, true);
                raw_data = decompressed;

                if (parms) |p| {
                    const pred = @as(u32, @intCast(p.getInt("Predictor") orelse 1));
                    if (pred > 1) {
                        const cols = @as(u32, @intCast(p.getInt("Columns") orelse 1));
                        const colors = @as(u32, @intCast(p.getInt("Colors") orelse 1));
                        const bpc = @as(u32, @intCast(p.getInt("BitsPerComponent") orelse 8));
                        const predicted = try predictor.decodePredictor(alloc, decompressed, pred, colors, bpc, cols);
                        raw_data = predicted;
                    }
                }
            } else if (std.mem.eql(u8, f, "ASCIIHexDecode") or std.mem.eql(u8, f, "AHx")) {
                raw_data = try decodeAsciiHex(alloc, raw_data);
            } else if (std.mem.eql(u8, f, "ASCII85Decode") or std.mem.eql(u8, f, "A85")) {
                raw_data = try decodeAscii85(alloc, raw_data);
            } else if (std.mem.eql(u8, f, "RunLengthDecode") or std.mem.eql(u8, f, "RL")) {
                raw_data = try decodeRunLength(alloc, raw_data);
            } else if (std.mem.eql(u8, f, "DCTDecode") or std.mem.eql(u8, f, "DCT")) {
                if (jpeg.decode(alloc, raw_data)) |img| {
                    raw_data = img.data;
                } else |_| {}
            } else if (std.mem.eql(u8, f, "JPXDecode") or std.mem.eql(u8, f, "JPX")) {
                if (jpx.decode(alloc, raw_data)) |img| {
                    raw_data = img.data;
                } else |_| {}
            }
        }

        return raw_data;
    }

    fn loadPages(self: *PdfDocument) !void {
        const pages_ref = self.root_dict.get("Pages") orelse return error.MissingPagesTree;
        const resolved_pages = try self.resolveObject(pages_ref);
        const pages_dict = switch (resolved_pages) {
            .dict => |d| d,
            else => return error.InvalidPagesTree,
        };

        try self.collectPagesFromNode(pages_dict, null, null);
    }

    fn collectPagesFromNode(self: *PdfDocument, node: Dict, inherited_media_box: ?Rect, inherited_resources: ?Dict) !void {
        const alloc = self.arena.allocator();
        const node_type = node.getName("Type") orelse "";

        var media_box = inherited_media_box;
        if (node.getArray("MediaBox")) |box_arr| {
            if (box_arr.len >= 4) {
                media_box = Rect{
                    .llx = box_arr[0].asReal() orelse 0,
                    .lly = box_arr[1].asReal() orelse 0,
                    .urx = box_arr[2].asReal() orelse 612,
                    .ury = box_arr[3].asReal() orelse 792,
                };
            }
        }

        var resources_dict = inherited_resources;
        if (node.get("Resources")) |res_obj| {
            const resolved_res = try self.resolveObject(res_obj);
            if (resolved_res == .dict) {
                resources_dict = resolved_res.dict;
            }
        }

        if (std.mem.eql(u8, node_type, "Page")) {
            const mbox = media_box orelse Rect{ .llx = 0, .lly = 0, .urx = 612, .ury = 792 };
            var crop_box = mbox;
            if (node.getArray("CropBox")) |cbox_arr| {
                if (cbox_arr.len >= 4) {
                    crop_box = Rect{
                        .llx = cbox_arr[0].asReal() orelse mbox.llx,
                        .lly = cbox_arr[1].asReal() orelse mbox.lly,
                        .urx = cbox_arr[2].asReal() orelse mbox.urx,
                        .ury = cbox_arr[3].asReal() orelse mbox.ury,
                    };
                }
            }

            // Concatenate Contents streams
            var contents_buf: std.ArrayList(u8) = .empty;
            if (node.get("Contents")) |contents_obj| {
                const resolved_contents = try self.resolveObject(contents_obj);
                switch (resolved_contents) {
                    .stream => |s| {
                        const decomp = try self.decompressStream(s);
                        try contents_buf.appendSlice(alloc, decomp);
                    },
                    .array => |arr| {
                        for (arr) |item| {
                            const resolved_item = try self.resolveObject(item);
                            if (resolved_item == .stream) {
                                const decomp = try self.decompressStream(resolved_item.stream);
                                try contents_buf.appendSlice(alloc, decomp);
                                try contents_buf.append(alloc, '\n');
                            }
                        }
                    },
                    else => {},
                }
            }

            try self.pages.append(alloc, .{
                .page_num = @intCast(self.pages.items.len + 1),
                .media_box = mbox,
                .crop_box = crop_box,
                .contents_data = try contents_buf.toOwnedSlice(alloc),
                .resources = resources_dict,
            });
        } else if (std.mem.eql(u8, node_type, "Pages")) {
            if (node.getArray("Kids")) |kids| {
                for (kids) |kid_obj| {
                    const resolved_kid = try self.resolveObject(kid_obj);
                    if (resolved_kid == .dict) {
                        try self.collectPagesFromNode(resolved_kid.dict, media_box, resources_dict);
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
    const p1 = doc.pages.items[0];
    try std.testing.expectEqual(@as(f64, 300), p1.media_box.width());
    try std.testing.expectEqual(@as(f64, 200), p1.media_box.height());
    try std.testing.expectEqualStrings("0 0 100 100 re f", p1.contents_data);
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
}

