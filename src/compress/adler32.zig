const std = @import("std");

/// Kernel-grade SIMD Adler-32 implementation (RFC 1950) with parallel stream combination.
pub const Adler32 = struct {
    s1: u32 = 1,
    s2: u32 = 0,

    const BASE: u32 = 65521;
    const NMAX: usize = 5552;
    const WEIGHTS: @Vector(16, u32) = .{ 16, 15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1 };

    pub fn init() Adler32 {
        return .{ .s1 = 1, .s2 = 0 };
    }

    pub fn update(self: *Adler32, data: []const u8) void {
        var s1 = self.s1;
        var s2 = self.s2;
        var ptr = data;

        while (ptr.len > 0) {
            const chunk_len = @min(ptr.len, NMAX);
            const chunk = ptr[0..chunk_len];
            ptr = ptr[chunk_len..];

            var i: usize = 0;
            if (chunk.len >= 16) {
                var v_s1: @Vector(16, u32) = @splat(0);
                var v_s2_blocks: @Vector(16, u32) = @splat(0);

                while (i + 16 <= chunk.len) : (i += 16) {
                    const bytes: @Vector(16, u8) = chunk[i..][0..16].*;
                    const wide: @Vector(16, u32) = bytes;
                    v_s2_blocks += v_s1;
                    v_s1 += wide;
                }

                const vec_bytes: u64 = @intCast(i);
                const sum_s1: u64 = @reduce(.Add, v_s1);
                const sum_s2_blocks: u64 = @reduce(.Add, v_s2_blocks);
                const sum_weighted: u64 = @reduce(.Add, v_s1 * WEIGHTS);

                const s1_64 = @as(u64, s1) + sum_s1;
                const s2_64 = @as(u64, s2) + vec_bytes * @as(u64, s1) + 16 * sum_s2_blocks + sum_weighted;
                s1 = @intCast(s1_64 % BASE);
                s2 = @intCast(s2_64 % BASE);
            }

            if (i < chunk.len) {
                while (i < chunk.len) : (i += 1) {
                    s1 += chunk[i];
                    s2 += s1;
                }
                s1 %= BASE;
                s2 %= BASE;
            }
        }

        self.s1 = s1;
        self.s2 = s2;
    }

    pub fn final(self: Adler32) u32 {
        return (self.s2 << 16) | self.s1;
    }

    pub fn hash(data: []const u8) u32 {
        var a = Adler32.init();
        a.update(data);
        return a.final();
    }

    /// Combines two independent Adler-32 checksums `adler1 = hash(D1)` and `adler2 = hash(D2)`
    /// given `len2 = D2.len`, returning `hash(D1 ++ D2)` in O(1) time.
    pub fn combine(adler1: u32, adler2: u32, len2: usize) u32 {
        const base64: u64 = BASE;
        const rem: u64 = @intCast(len2 % BASE);
        const s1_a: u64 = adler1 & 0xFFFF;
        const s2_a: u64 = (adler1 >> 16) & 0xFFFF;
        const s1_b: u64 = adler2 & 0xFFFF;
        const s2_b: u64 = (adler2 >> 16) & 0xFFFF;

        const s1 = (s1_a + s1_b + base64 - 1) % base64;
        const s2 = (s2_a + s2_b + base64 + rem * s1_a - rem) % base64;
        return @intCast((s2 << 16) | s1);
    }
};

test "adler32 basic" {
    const data = "Wikipedia";
    const res = Adler32.hash(data);
    try std.testing.expectEqual(@as(u32, 0x11E60398), res);
}

test "adler32 simd matches scalar across NMAX and max-byte overflow stress" {
    // 16 KB buffer spanning multiple 5552-byte NMAX chunks, including 0xFF runs and s1==0 wrap
    var buf = try std.testing.allocator.alloc(u8, 16384);
    defer std.testing.allocator.free(buf);

    // First test all 0xFF (worst-case accumulator growth)
    @memset(buf, 0xFF);
    {
        var ref_s1: u32 = 1;
        var ref_s2: u32 = 0;
        for (buf) |b| {
            ref_s1 = (ref_s1 + b) % 65521;
            ref_s2 = (ref_s2 + ref_s1) % 65521;
        }
        try std.testing.expectEqual((ref_s2 << 16) | ref_s1, Adler32.hash(buf));
    }

    // Pseudorandom data + combine verification across diverse split points
    for (buf, 0..) |*b, idx| {
        b.* = @truncate(idx *% 197 +% 53);
    }
    var ref_s1: u32 = 1;
    var ref_s2: u32 = 0;
    for (buf) |b| {
        ref_s1 = (ref_s1 + b) % 65521;
        ref_s2 = (ref_s2 + ref_s1) % 65521;
    }
    const full_hash = (ref_s2 << 16) | ref_s1;
    try std.testing.expectEqual(full_hash, Adler32.hash(buf));

    const splits = [_]usize{ 0, 1, 7, 15, 16, 17, 257, 5551, 5552, 5553, 11104, 16383, 16384 };
    for (splits) |sp| {
        const h1 = Adler32.hash(buf[0..sp]);
        const h2 = Adler32.hash(buf[sp..]);
        try std.testing.expectEqual(full_hash, Adler32.combine(h1, h2, buf.len - sp));
    }

    // Explicit test when s1_a == 0 (sum(D1) == 65520 -> s1 == (1 + 65520) % 65521 == 0)
    // 65520 = 255 * 256 + 240
    var zero_s1_buf: [257]u8 = [_]u8{255} ** 257;
    zero_s1_buf[256] = 240;
    const hz1 = Adler32.hash(&zero_s1_buf);
    try std.testing.expectEqual(@as(u32, 0), hz1 & 0xFFFF);
    const tail = "lossless-png-tail";
    var combined_buf: [257 + tail.len]u8 = undefined;
    @memcpy(combined_buf[0..257], &zero_s1_buf);
    @memcpy(combined_buf[257..], tail);
    try std.testing.expectEqual(
        Adler32.hash(&combined_buf),
        Adler32.combine(hz1, Adler32.hash(tail), tail.len),
    );
}
