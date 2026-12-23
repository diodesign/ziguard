//! Overflow-safe half-open address range primitives.
//!
//! Production Zig library imported directly by both `src/main.zig` and
//! `proofs/verify_range_alloc.zig` so verification checks the exact shipped
//! implementation with zero copy-paste drift.

const std = @import("std");

/// Half-open address range `[base, base + len)`.
pub const Range = struct {
    base: u64,
    len: u64,

    /// Returns the exclusive end address `base + len`, or `null` on overflow.
    pub fn end(self: Range) ?u64 {
        const sum, const ov = @addWithOverflow(self.base, self.len);
        if (ov != 0) return null;
        return sum;
    }

    /// Returns true iff the range is non-empty and does not wrap `u64`.
    pub fn isValid(self: Range) bool {
        return self.len > 0 and self.end() != null;
    }
};

pub const SplitResult = struct {
    head: Range,
    tail: Range,
};

/// Returns true iff `value` is a non-zero power of two.
pub fn isPowerOfTwo(value: u64) bool {
    return value > 0 and (value & (value - 1)) == 0;
}

/// Aligns `addr` upward to power-of-two `alignment`, returning `null` when
/// `alignment` is invalid or the aligned result overflows `u64`.
pub fn alignUp(addr: u64, alignment: u64) ?u64 {
    if (!isPowerOfTwo(alignment)) return null;
    const mask = alignment - 1;
    const sum, const ov = @addWithOverflow(addr, mask);
    if (ov != 0) return null;
    return sum & ~mask;
}

/// Returns true iff valid half-open ranges `a` and `b` share at least one byte.
pub fn overlaps(a: Range, b: Range) bool {
    if (!a.isValid() or !b.isValid()) return false;
    const a_end = a.end().?;
    const b_end = b.end().?;
    return a.base < b_end and b.base < a_end;
}

/// Splits valid range `r` into `[base, base + offset)` and
/// `[base + offset, base + len)`, returning `null` if `offset` is out of bounds
/// or `r` is invalid.
pub fn splitAt(r: Range, offset: u64) ?SplitResult {
    if (!r.isValid()) return null;
    if (offset == 0 or offset >= r.len) return null;
    return .{
        .head = .{ .base = r.base, .len = offset },
        .tail = .{ .base = r.base + offset, .len = r.len - offset },
    };
}

/// Advances `addr` by `delta`, saturating at `std.math.maxInt(u64)`.
pub fn saturatingAdvance(addr: u64, delta: u64) u64 {
    return addr +| delta;
}

/// Clamps `requested` so it never exceeds `limit`.
pub fn clampedLen(requested: u64, limit: u64) u64 {
    return @min(requested, limit);
}

test "alignUp validates power-of-two alignment and overflow" {
    try std.testing.expectEqual(@as(?u64, null), alignUp(0x1000, 0));
    try std.testing.expectEqual(@as(?u64, null), alignUp(0x1000, 3));
    try std.testing.expectEqual(@as(?u64, 0x1000), alignUp(0x1000, 0x1000));
    try std.testing.expectEqual(@as(?u64, 0x2000), alignUp(0x1001, 0x1000));
    try std.testing.expectEqual(
        @as(?u64, null),
        alignUp(std.math.maxInt(u64), 0x1000),
    );
}

test "splitAt produces contiguous non-overlapping halves" {
    const region: Range = .{ .base = 0x1000, .len = 0x4000 };
    const parts = splitAt(region, 0x1000).?;
    try std.testing.expectEqual(@as(u64, 0x1000), parts.head.base);
    try std.testing.expectEqual(@as(u64, 0x1000), parts.head.len);
    try std.testing.expectEqual(@as(u64, 0x2000), parts.tail.base);
    try std.testing.expectEqual(@as(u64, 0x3000), parts.tail.len);
    try std.testing.expect(!overlaps(parts.head, parts.tail));
    try std.testing.expect(overlaps(region, parts.head));
    try std.testing.expect(overlaps(region, parts.tail));
    try std.testing.expectEqual(@as(?SplitResult, null), splitAt(region, 0));
    try std.testing.expectEqual(
        @as(?SplitResult, null),
        splitAt(region, region.len),
    );
}

test "saturatingAdvance and clampedLen preserve upper bounds" {
    try std.testing.expectEqual(
        std.math.maxInt(u64),
        saturatingAdvance(std.math.maxInt(u64) - 5, 10),
    );
    try std.testing.expectEqual(@as(u64, 64), clampedLen(128, 64));
    try std.testing.expectEqual(@as(u64, 32), clampedLen(32, 64));
}

test {
    std.testing.refAllDecls(@This());
}
