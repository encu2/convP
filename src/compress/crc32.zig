const std = @import("std");

/// High-performance Slicing-by-8 CRC-32 (ISO 3309 / PNG).
pub const Crc32 = struct {
    crc: u32 = 0xFFFFFFFF,

    const tables: [8][256]u32 = blk: {
        @setEvalBranchQuota(50000);
        var t: [8][256]u32 = undefined;
        for (0..256) |i| {
            var c: u32 = @intCast(i);
            for (0..8) |_| {
                if ((c & 1) != 0) {
                    c = 0xEDB88320 ^ (c >> 1);
                } else {
                    c = c >> 1;
                }
            }
            t[0][i] = c;
        }
        for (1..8) |k| {
            for (0..256) |i| {
                const prev = t[k - 1][i];
                t[k][i] = (prev >> 8) ^ t[0][prev & 0xFF];
            }
        }
        break :blk t;
    };

    pub fn init() Crc32 {
        return .{ .crc = 0xFFFFFFFF };
    }

    pub fn update(self: *Crc32, data: []const u8) void {
        var c = self.crc;
        var i: usize = 0;

        while (i + 8 <= data.len) : (i += 8) {
            const lo = std.mem.readInt(u32, data[i..][0..4], .little) ^ c;
            const hi = std.mem.readInt(u32, data[i + 4 ..][0..4], .little);
            c = tables[7][lo & 0xFF] ^
                tables[6][(lo >> 8) & 0xFF] ^
                tables[5][(lo >> 16) & 0xFF] ^
                tables[4][(lo >> 24) & 0xFF] ^
                tables[3][hi & 0xFF] ^
                tables[2][(hi >> 8) & 0xFF] ^
                tables[1][(hi >> 16) & 0xFF] ^
                tables[0][(hi >> 24) & 0xFF];
        }

        while (i < data.len) : (i += 1) {
            c = tables[0][(c ^ data[i]) & 0xFF] ^ (c >> 8);
        }

        self.crc = c;
    }

    pub fn final(self: Crc32) u32 {
        return self.crc ^ 0xFFFFFFFF;
    }

    pub fn hash(data: []const u8) u32 {
        var c = Crc32.init();
        c.update(data);
        return c.final();
    }
};

test "crc32 basic" {
    const data = "123456789";
    const res = Crc32.hash(data);
    try std.testing.expectEqual(@as(u32, 0xCBF43926), res);
}

test "crc32 slicing-by-8 matches byte-by-byte across lengths and alignments" {
    var buf: [521]u8 = undefined;
    for (&buf, 0..) |*b, idx| {
        b.* = @truncate(idx *% 131 +% 17);
    }

    // Empty input
    try std.testing.expectEqual(@as(u32, 0x00000000), Crc32.hash(&.{}));

    // Every length 1..200 and unaligned offsets 0..7
    for (0..8) |offset| {
        for (0..200) |len| {
            const slice = buf[offset .. offset + len];

            // Reference byte-by-byte calculation
            var ref_c: u32 = 0xFFFFFFFF;
            for (slice) |byte| {
                ref_c = Crc32.tables[0][(ref_c ^ byte) & 0xFF] ^ (ref_c >> 8);
            }
            const expected = ref_c ^ 0xFFFFFFFF;

            try std.testing.expectEqual(expected, Crc32.hash(slice));

            // Split incremental updates
            if (len >= 3) {
                var split_crc = Crc32.init();
                split_crc.update(slice[0 .. len / 3]);
                split_crc.update(slice[len / 3 ..]);
                try std.testing.expectEqual(expected, split_crc.final());
            }
        }
    }
}
