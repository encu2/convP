const std = @import("std");

pub const Ref = struct {
    id: u32,
    gen: u16,

    pub fn format(self: Ref, comptime _: []const u8, _: std.fmt.FormatOptions, writer: anytype) !void {
        try writer.print("{} {} R", .{ self.id, self.gen });
    }
};

pub const DictEntry = struct {
    key: []const u8,
    val: Object,
};

pub const Dict = struct {
    entries: []DictEntry,

    pub fn get(self: Dict, key: []const u8) ?Object {
        for (self.entries) |entry| {
            if (std.mem.eql(u8, entry.key, key)) {
                return entry.val;
            }
        }
        return null;
    }

    pub fn getInt(self: Dict, key: []const u8) ?i64 {
        if (self.get(key)) |obj| {
            return obj.asInt();
        }
        return null;
    }

    pub fn getReal(self: Dict, key: []const u8) ?f64 {
        if (self.get(key)) |obj| {
            return obj.asReal();
        }
        return null;
    }

    pub fn getName(self: Dict, key: []const u8) ?[]const u8 {
        if (self.get(key)) |obj| {
            return switch (obj) {
                .name => |n| n,
                else => null,
            };
        }
        return null;
    }

    pub fn getDict(self: Dict, key: []const u8) ?Dict {
        if (self.get(key)) |obj| {
            return switch (obj) {
                .dict => |d| d,
                else => null,
            };
        }
        return null;
    }

    pub fn getArray(self: Dict, key: []const u8) ?[]Object {
        if (self.get(key)) |obj| {
            return switch (obj) {
                .array => |a| a,
                else => null,
            };
        }
        return null;
    }
};

pub const Stream = struct {
    dict: Dict,
    data: []const u8,
};

pub const Object = union(enum) {
    null,
    bool: bool,
    int: i64,
    real: f64,
    name: []const u8,
    string: []const u8,
    array: []Object,
    dict: Dict,
    ref: Ref,
    stream: Stream,

    pub fn asInt(self: Object) ?i64 {
        return switch (self) {
            .int => |i| i,
            .real => |r| @intFromFloat(r),
            else => null,
        };
    }

    pub fn asReal(self: Object) ?f64 {
        return switch (self) {
            .real => |r| r,
            .int => |i| @floatFromInt(i),
            else => null,
        };
    }
};

pub const Rect = struct {
    llx: f64,
    lly: f64,
    urx: f64,
    ury: f64,

    pub fn width(self: Rect) f64 {
        return @abs(self.urx - self.llx);
    }

    pub fn height(self: Rect) f64 {
        return @abs(self.ury - self.lly);
    }
};
