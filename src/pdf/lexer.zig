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

pub inline fn isRegular(byte: u8) bool {
    return CHAR_LUT[byte] == .regular;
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
                var nibble: ?u8 = null;
                for (hex_slice) |ch| {
                    if (isWhitespace(ch)) continue;
                    const val: u8 = switch (ch) {
                        '0'...'9' => ch - '0',
                        'a'...'f' => ch - 'a' + 10,
                        'A'...'F' => ch - 'A' + 10,
                        else => continue,
                    };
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

            const raw_str = self.buffer[start .. self.cursor - 1];
            // Decode escape sequences if allocator is provided
            if (allocator) |alloc| {
                var out: std.ArrayListUnmanaged(u8) = .{};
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
                            '0'...'7' => {
                                var oct: u8 = raw_str[i] - '0';
                                if (i + 1 < raw_str.len and raw_str[i + 1] >= '0' and raw_str[i + 1] <= '7') {
                                    i += 1;
                                    oct = (oct << 3) | (raw_str[i] - '0');
                                    if (i + 1 < raw_str.len and raw_str[i + 1] >= '0' and raw_str[i + 1] <= '7') {
                                        i += 1;
                                        oct = (oct << 3) | (raw_str[i] - '0');
                                    }
                                }
                                try out.append(alloc, oct);
                            },
                            else => try out.append(alloc, raw_str[i]),
                        }
                    } else {
                        try out.append(alloc, raw_str[i]);
                    }
                }
                return Token{ .token_type = .string, .slice = try out.toOwnedSlice(alloc) };
            }
            return Token{ .token_type = .string, .slice = raw_str };
        }

        // Name: /Name
        if (b == '/') {
            self.cursor += 1;
            const start = self.cursor;
            while (self.cursor < self.buffer.len) {
                const c = self.buffer[self.cursor];
                if (isWhitespace(c) or isDelimiter(c)) break;
                self.cursor += 1;
            }
            const name_slice = self.buffer[start..self.cursor];
            return Token{ .token_type = .name, .slice = name_slice };
        }

        // Numbers or Keywords
        const start = self.cursor;
        while (self.cursor < self.buffer.len) {
            const c = self.buffer[self.cursor];
            if (isWhitespace(c) or isDelimiter(c)) break;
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

        var int_val: i64 = 0;
        var has_int = false;
        while (i < slice.len and slice[i] >= '0' and slice[i] <= '9') : (i += 1) {
            has_int = true;
            int_val = int_val *% 10 +% (slice[i] - '0');
        }

        if (i == slice.len) {
            if (!has_int) return null;
            const final_int = if (negative) -%int_val else int_val;
            return Token{
                .token_type = .integer,
                .slice = slice,
                .int_val = final_int,
                .real_val = @floatFromInt(final_int),
            };
        }

        if (slice[i] == '.') {
            i += 1;
            var frac_val: f64 = 0.0;
            var divisor: f64 = 1.0;
            var has_frac = false;
            while (i < slice.len and slice[i] >= '0' and slice[i] <= '9') : (i += 1) {
                has_frac = true;
                frac_val = frac_val * 10.0 + @as(f64, @floatFromInt(slice[i] - '0'));
                divisor *= 10.0;
            }
            if (!has_int and !has_frac) return null;

            if (i == slice.len) {
                const raw_f = @as(f64, @floatFromInt(int_val)) + (frac_val / divisor);
                const final_f = if (negative) -raw_f else raw_f;
                return Token{
                    .token_type = .real,
                    .slice = slice,
                    .int_val = @intFromFloat(final_f),
                    .real_val = final_f,
                };
            }
        }

        // Fallback to std.fmt for scientific notation or edge cases
        if (std.fmt.parseInt(i64, slice, 10)) |iv| {
            return Token{ .token_type = .integer, .slice = slice, .int_val = iv, .real_val = @floatFromInt(iv) };
        } else |_| {}
        if (std.fmt.parseFloat(f64, slice)) |fv| {
            return Token{ .token_type = .real, .slice = slice, .int_val = if (std.math.isNan(fv) or std.math.isInf(fv)) 0 else @intFromFloat(fv), .real_val = fv };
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
