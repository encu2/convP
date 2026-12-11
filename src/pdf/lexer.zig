const std = @import("std");

pub const CharClass = enum(u8) {
    regular = 0,
    whitespace = 1,
    delimiter = 2,
};

/// 256-byte lookup table for kernel-speed branchless character classification
pub const CHAR_LUT: [256]CharClass = blk: {
    @setEvalBranchQuota(10000);
    var lut = [_]CharClass{.regular} ** 256;

    // Whitespace: NUL (0), TAB (9), LF (10), FF (12), CR (13), SP (32)
    lut[0] = .whitespace;
    lut[9] = .whitespace;
    lut[10] = .whitespace;
    lut[12] = .whitespace;
    lut[13] = .whitespace;
    lut[32] = .whitespace;

    // Delimiters: ( ) < > [ ] { } / %
    lut['('] = .delimiter;
    lut[')'] = .delimiter;
    lut['<'] = .delimiter;
    lut['>'] = .delimiter;
    lut['['] = .delimiter;
    lut[']'] = .delimiter;
    lut['{'] = .delimiter;
    lut['}'] = .delimiter;
    lut['/'] = .delimiter;
    lut['%'] = .delimiter;

    break :blk lut;
};

pub inline fn isWhitespace(byte: u8) bool {
    return CHAR_LUT[byte] == .whitespace;
}

pub inline fn isDelimiter(byte: u8) bool {
    return CHAR_LUT[byte] == .delimiter;
}

pub const TokenType = enum {
    eof,
    integer,
    real,
    name,
    string,
    dict_begin, // <<
    dict_end, // >>
    array_begin, // [
    array_end, // ]
    keyword,
};

pub const Token = struct {
    token_type: TokenType,
    slice: []const u8,
    int_val: i64 = 0,
    real_val: f64 = 0.0,
};

pub const Lexer = struct {
    buffer: []const u8,
    cursor: usize = 0,

    pub fn init(buffer: []const u8) Lexer {
        return .{ .buffer = buffer };
    }

    pub fn skipWhitespaceAndComments(self: *Lexer) void {
        while (self.cursor < self.buffer.len) {
            const b = self.buffer[self.cursor];
            if (isWhitespace(b)) {
                self.cursor += 1;
            } else if (b == '%') {
                // Comment: skip until LF or CR
                self.cursor += 1;
                while (self.cursor < self.buffer.len) : (self.cursor += 1) {
                    const c = self.buffer[self.cursor];
                    if (c == '\r' or c == '\n') break;
                }
            } else {
                break;
            }
        }
    }

    pub fn nextToken(self: *Lexer, allocator: ?std.mem.Allocator) !Token {
        self.skipWhitespaceAndComments();
        if (self.cursor >= self.buffer.len) {
            return Token{ .token_type = .eof, .slice = &.{} };
        }

        const b = self.buffer[self.cursor];

        // Delimiters
        if (b == '<') {
            if (self.cursor + 1 < self.buffer.len and self.buffer[self.cursor + 1] == '<') {
                self.cursor += 2;
                return Token{ .token_type = .dict_begin, .slice = "<<" };
            }
            // Hex string: <48656c6c6f>
            self.cursor += 1;
            const start = self.cursor;
            while (self.cursor < self.buffer.len and self.buffer[self.cursor] != '>') : (self.cursor += 1) {}
            const hex_slice = self.buffer[start..self.cursor];
            if (self.cursor < self.buffer.len) self.cursor += 1; // consume '>'

            // Parse hex bytes if allocator provided
            if (allocator) |alloc| {
                var out: std.ArrayListUnmanaged(u8) = .{};
                errdefer out.deinit(alloc);
                var nibble: ?u8 = null;
                for (hex_slice) |ch| {
                    if (isWhitespace(ch)) continue;
                    const val: u8 = hexDigitVal(ch) orelse continue;
                    if (nibble) |n| {
                        try out.append(alloc, (n << 4) | val);
                        nibble = null;
                    } else {
                        nibble = val;
                    }
                }
                if (nibble) |n| {
                    try out.append(alloc, n << 4);
                }
                return Token{ .token_type = .string, .slice = try out.toOwnedSlice(alloc) };
            }
            return Token{ .token_type = .string, .slice = hex_slice };
        }

        if (b == '>') {
            if (self.cursor + 1 < self.buffer.len and self.buffer[self.cursor + 1] == '>') {
                self.cursor += 2;
                return Token{ .token_type = .dict_end, .slice = ">>" };
            }
            self.cursor += 1;
            return Token{ .token_type = .keyword, .slice = ">" };
        }

        if (b == '[') {
            self.cursor += 1;
            return Token{ .token_type = .array_begin, .slice = "[" };
        }

        if (b == ']') {
            self.cursor += 1;
            return Token{ .token_type = .array_end, .slice = "]" };
        }

        if (b == ')' or b == '{' or b == '}') {
            const slice = self.buffer[self.cursor .. self.cursor + 1];
            self.cursor += 1;
            return Token{ .token_type = .keyword, .slice = slice };
        }

        // Literal string: (...) with balanced parentheses
        if (b == '(') {
            self.cursor += 1;
            const start = self.cursor;
            var depth: usize = 1;
            var is_escaped: bool = false;

            while (self.cursor < self.buffer.len and depth > 0) : (self.cursor += 1) {
                const c = self.buffer[self.cursor];
                if (is_escaped) {
                    is_escaped = false;
                } else if (c == '\\') {
                    is_escaped = true;
                } else if (c == '(') {
                    depth += 1;
                } else if (c == ')') {
                    depth -= 1;
                }
            }

            const end = if (depth == 0) self.cursor - 1 else self.cursor;
            const raw_str = self.buffer[start..end];
            // Decode escape sequences if allocator is provided
            if (allocator) |alloc| {
                var out: std.ArrayListUnmanaged(u8) = .{};
                errdefer out.deinit(alloc);
                var i: usize = 0;
                while (i < raw_str.len) : (i += 1) {
                    if (raw_str[i] == '\\' and i + 1 < raw_str.len) {
                        i += 1;
                        switch (raw_str[i]) {
                            'n' => try out.append(alloc, '\n'),
                            'r' => try out.append(alloc, '\r'),
                            't' => try out.append(alloc, '\t'),
                            'b' => try out.append(alloc, 0x08),
                            'f' => try out.append(alloc, 0x0C),
                            '(' => try out.append(alloc, '('),
                            ')' => try out.append(alloc, ')'),
                            '\\' => try out.append(alloc, '\\'),
                            '\r' => {
                                // Line continuation: \<CR> or \<CR><LF> is ignored
                                if (i + 1 < raw_str.len and raw_str[i + 1] == '\n') {
                                    i += 1;
                                }
                            },
                            '\n' => {
                                // Line continuation: \<LF> is ignored
                            },
                            '0'...'7' => {
                                var oct: u16 = raw_str[i] - '0';
                                if (i + 1 < raw_str.len and raw_str[i + 1] >= '0' and raw_str[i + 1] <= '7') {
                                    i += 1;
                                    oct = (oct << 3) | (raw_str[i] - '0');
                                    if (i + 1 < raw_str.len and raw_str[i + 1] >= '0' and raw_str[i + 1] <= '7') {
                                        i += 1;
                                        oct = (oct << 3) | (raw_str[i] - '0');
                                    }
                                }
                                try out.append(alloc, @truncate(oct));
                            },
                            else => try out.append(alloc, raw_str[i]),
                        }
                    } else if (raw_str[i] == '\r') {
                        // PDF 1.7 §7.3.4.2: unescaped CR or CRLF normalized to LF
                        if (i + 1 < raw_str.len and raw_str[i + 1] == '\n') {
                            i += 1;
                        }
                        try out.append(alloc, '\n');
                    } else {
                        try out.append(alloc, raw_str[i]);
                    }
                }
                return Token{ .token_type = .string, .slice = try out.toOwnedSlice(alloc) };
            }
            return Token{ .token_type = .string, .slice = raw_str };
        }

        // Name: /Name (with optional #XX hex escapes per PDF 1.7 §7.3.5)
        if (b == '/') {
            self.cursor += 1;
            const start = self.cursor;
            while (self.cursor < self.buffer.len) {
                const c = self.buffer[self.cursor];
                if (isWhitespace(c) or isDelimiter(c)) break;
                self.cursor += 1;
            }
            const name_slice = self.buffer[start..self.cursor];
            if (allocator) |alloc| {
                if (std.mem.indexOfScalar(u8, name_slice, '#') != null) {
                    var out: std.ArrayListUnmanaged(u8) = .{};
                    errdefer out.deinit(alloc);
                    var i: usize = 0;
                    while (i < name_slice.len) : (i += 1) {
                        if (name_slice[i] == '#' and i + 2 < name_slice.len) {
                            if (hexDigitVal(name_slice[i + 1])) |hi| {
                                if (hexDigitVal(name_slice[i + 2])) |lo| {
                                    try out.append(alloc, (hi << 4) | lo);
                                    i += 2;
                                    continue;
                                }
                            }
                        }
                        try out.append(alloc, name_slice[i]);
                    }
                    return Token{ .token_type = .name, .slice = try out.toOwnedSlice(alloc) };
                }
            }
            return Token{ .token_type = .name, .slice = name_slice };
        }

        // Numbers or Keywords
        const start = self.cursor;
        while (self.cursor < self.buffer.len) {
            const c = self.buffer[self.cursor];
            if (isWhitespace(c) or isDelimiter(c)) break;
            self.cursor += 1;
        }
        if (self.cursor == start) {
            self.cursor += 1;
        }
        const slice = self.buffer[start..self.cursor];

        // Numbers or Keywords
        if (slice.len > 0) {
            const first = slice[0];
            if ((first >= '0' and first <= '9') or first == '-' or first == '+' or first == '.') {
                if (parseFastNumber(slice)) |num_tok| {
                    return num_tok;
                }
            }
        }

        return Token{ .token_type = .keyword, .slice = slice };
    }

    inline fn hexDigitVal(ch: u8) ?u8 {
        return switch (ch) {
            '0'...'9' => ch - '0',
            'a'...'f' => ch - 'a' + 10,
            'A'...'F' => ch - 'A' + 10,
            else => null,
        };
    }

    inline fn safeFloatToI64(fv: f64) i64 {
        if (!std.math.isFinite(fv)) return 0;
        if (fv >= 9223372036854775808.0) return std.math.maxInt(i64);
        if (fv <= -9223372036854775808.0) return std.math.minInt(i64);
        return @intFromFloat(fv);
    }

    pub fn parseFastNumber(slice: []const u8) ?Token {
        if (slice.len == 0) return null;
        var i: usize = 0;
        var negative = false;
        if (slice[i] == '-') {
            negative = true;
            i += 1;
        } else if (slice[i] == '+') {
            i += 1;
        }
        if (i >= slice.len) return null;

        var uval: u64 = 0;
        var has_int = false;
        var int_overflow = false;
        const max_mag: u64 = if (negative)
            @as(u64, 1) << 63
        else
            @as(u64, std.math.maxInt(i64));

        while (i < slice.len and slice[i] >= '0' and slice[i] <= '9') : (i += 1) {
            has_int = true;
            if (!int_overflow) {
                const digit: u64 = slice[i] - '0';
                if (uval > (max_mag - digit) / 10) {
                    int_overflow = true;
                } else {
                    uval = uval * 10 + digit;
                }
            }
        }

        if (i == slice.len) {
            if (!has_int) return null;
            if (!int_overflow) {
                const final_int: i64 = if (negative) blk: {
                    if (uval == (@as(u64, 1) << 63)) break :blk std.math.minInt(i64);
                    break :blk -@as(i64, @intCast(uval));
                } else @as(i64, @intCast(uval));
                return Token{
                    .token_type = .integer,
                    .slice = slice,
                    .int_val = final_int,
                    .real_val = @floatFromInt(final_int),
                };
            }
            // Integer exceeded i64 range: parse as finite real without silent wrap
            if (std.fmt.parseFloat(f64, slice)) |fv| {
                const finite_fv: f64 = if (std.math.isFinite(fv)) fv else if (negative) -1e300 else 1e300;
                return Token{
                    .token_type = .real,
                    .slice = slice,
                    .int_val = safeFloatToI64(finite_fv),
                    .real_val = finite_fv,
                };
            } else |_| return null;
        }

        if (slice[i] == '.') {
            i += 1;
            var frac_val: f64 = 0.0;
            var divisor: f64 = 1.0;
            var has_frac = false;
            var frac_digits: usize = 0;
            while (i < slice.len and slice[i] >= '0' and slice[i] <= '9') : (i += 1) {
                has_frac = true;
                if (frac_digits < 18) {
                    frac_val = frac_val * 10.0 + @as(f64, @floatFromInt(slice[i] - '0'));
                    divisor *= 10.0;
                }
                frac_digits += 1;
            }
            if (!has_int and !has_frac) return null;

            if (i == slice.len and !int_overflow and frac_digits <= 18) {
                const raw_f = @as(f64, @floatFromInt(uval)) + (frac_val / divisor);
                const final_f = if (negative) -raw_f else raw_f;
                return Token{
                    .token_type = .real,
                    .slice = slice,
                    .int_val = safeFloatToI64(final_f),
                    .real_val = final_f,
                };
            }
        }

        // Strict numeric syntax check before std.fmt fallback so Zig-only tokens
        // like "+nan", "-inf", "0x10", and "1_000" tokenize as keywords instead of floats.
        if (!has_int and i <= (if (slice[0] == '-' or slice[0] == '+') @as(usize, 2) else @as(usize, 1))) {
            return null;
        }
        var rest = i;
        if (rest < slice.len and (slice[rest] == 'e' or slice[rest] == 'E')) {
            rest += 1;
            if (rest < slice.len and (slice[rest] == '+' or slice[rest] == '-')) rest += 1;
            const exp_start = rest;
            while (rest < slice.len and slice[rest] >= '0' and slice[rest] <= '9') : (rest += 1) {}
            if (rest == exp_start) return null;
        }
        if (rest != slice.len) return null;

        // Fallback to std.fmt for scientific notation, large decimals, or edge cases
        if (std.fmt.parseFloat(f64, slice)) |fv| {
            const finite_fv: f64 = if (std.math.isFinite(fv)) fv else if (negative) -1e300 else 1e300;
            return Token{
                .token_type = .real,
                .slice = slice,
                .int_val = safeFloatToI64(finite_fv),
                .real_val = finite_fv,
            };
        } else |_| {}

        return null;
    }
};

test "pdf lexer basic tokens" {
    const input =
        \\% PDF comment
        \\/Type /Pages /Count 5 << /Length 42 >> [ 1 2 3.14 ] (Hello \(World\))
    ;
    var lexer = Lexer.init(input);
    const t1 = try lexer.nextToken(null);
    try std.testing.expectEqual(TokenType.name, t1.token_type);
    try std.testing.expectEqualStrings("Type", t1.slice);

    const t2 = try lexer.nextToken(null);
    try std.testing.expectEqual(TokenType.name, t2.token_type);
    try std.testing.expectEqualStrings("Pages", t2.slice);

    const t3 = try lexer.nextToken(null);
    try std.testing.expectEqual(TokenType.name, t3.token_type);
    try std.testing.expectEqualStrings("Count", t3.slice);

    const t4 = try lexer.nextToken(null);
    try std.testing.expectEqual(TokenType.integer, t4.token_type);
    try std.testing.expectEqual(@as(i64, 5), t4.int_val);

    const t5 = try lexer.nextToken(null);
    try std.testing.expectEqual(TokenType.dict_begin, t5.token_type);
}

test "pdf lexer edge cases: delimiters, unterminated strings, escapes, names, extreme numbers" {
    const alloc = std.testing.allocator;

    // 1. Delimiters ), {, } must never infinite-loop
    {
        var lx = Lexer.init(") { } end");
        const t0 = try lx.nextToken(null);
        try std.testing.expectEqualStrings(")", t0.slice);
        const t1 = try lx.nextToken(null);
        try std.testing.expectEqualStrings("{", t1.slice);
        const t2 = try lx.nextToken(null);
        try std.testing.expectEqualStrings("}", t2.slice);
        const t3 = try lx.nextToken(null);
        try std.testing.expectEqualStrings("end", t3.slice);
        try std.testing.expectEqual(TokenType.eof, (try lx.nextToken(null)).token_type);
    }

    // 2. Unterminated literal string at EOF and single '(' at EOF
    {
        var lx1 = Lexer.init("(");
        const t1 = try lx1.nextToken(alloc);
        defer alloc.free(t1.slice);
        try std.testing.expectEqual(TokenType.string, t1.token_type);
        try std.testing.expectEqualStrings("", t1.slice);

        var lx2 = Lexer.init("(abc");
        const t2 = try lx2.nextToken(alloc);
        defer alloc.free(t2.slice);
        try std.testing.expectEqual(TokenType.string, t2.token_type);
        try std.testing.expectEqualStrings("abc", t2.slice);
    }

    // 3. Literal string line continuation, CR/CRLF normalization, and octal overflow
    {
        var lx = Lexer.init("(ab\\\ncd\\\r\nef\r\ngh\rij\\225)");
        const t = try lx.nextToken(alloc);
        defer alloc.free(t.slice);
        try std.testing.expectEqualStrings("abcdef\ngh\nij\x95", t.slice);
    }

    // 4. PDF Name #XX escapes
    {
        var lx = Lexer.init("/Font#20Name#2F1 /Plain");
        const t1 = try lx.nextToken(alloc);
        defer alloc.free(t1.slice);
        try std.testing.expectEqual(TokenType.name, t1.token_type);
        try std.testing.expectEqualStrings("Font Name/1", t1.slice);

        const t2 = try lx.nextToken(alloc);
        try std.testing.expectEqual(TokenType.name, t2.token_type);
        try std.testing.expectEqualStrings("Plain", t2.slice);
    }

    // 5. Huge integer & float overflow must not silently wrap or panic
    {
        var lx = Lexer.init("99999999999999999999999999 1e300 -1e300 1.234567890123456789012345");
        const t1 = try lx.nextToken(null);
        try std.testing.expectEqual(TokenType.real, t1.token_type);
        try std.testing.expect(t1.real_val > 1e20);

        const t2 = try lx.nextToken(null);
        try std.testing.expectEqual(TokenType.real, t2.token_type);
        try std.testing.expectEqual(std.math.maxInt(i64), t2.int_val);

        const t3 = try lx.nextToken(null);
        try std.testing.expectEqual(TokenType.real, t3.token_type);
        try std.testing.expectEqual(std.math.minInt(i64), t3.int_val);

        const t4 = try lx.nextToken(null);
        try std.testing.expectEqual(TokenType.real, t4.token_type);
        try std.testing.expect(@abs(t4.real_val - 1.2345678901234567) < 1e-12);
    }
}
