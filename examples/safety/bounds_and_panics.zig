//! Example: Zig runtime safety checks proved panic-free by `zkani.panic`.
//!
//! Demonstrates checked slice parsing, division-by-zero prevention, guarded
//! optional unwrapping, and proven-unreachable branch elimination with full
//! `zkani.cover` reachability across every branch.

const zkani = @import("zkani");

pub const panic = zkani.panic;

const HEADER_BYTES: usize = 2;

/// Reads a big-endian 16-bit tag from `buf` at `offset`, returning `null`
/// when `offset` or `offset + HEADER_BYTES` exceeds `buf.len`.
pub fn parseHeaderTag(buf: []const u8, offset: usize) ?u16 {
    if (offset > buf.len or buf.len - offset < HEADER_BYTES) return null;
    const window = buf[offset .. offset + HEADER_BYTES];
    return (@as(u16, window[0]) << 8) | @as(u16, window[1]);
}

/// Computes integer floor average `total / count`, returning `null` on zero.
pub fn safeAverage(total: u32, count: u32) ?u32 {
    if (count == 0) return null;
    return total / count;
}

/// Returns the unwrapped tag when present, or `fallback` when `null`.
pub fn unwrapOrDefault(tag: ?u16, fallback: u16) u16 {
    if (tag != null) {
        return tag.?;
    }
    return fallback;
}

/// Maps a 2-bit priority (`0..3`) to a weight; proves `else => unreachable`
/// can never execute for any valid `u2` input.
pub fn priorityWeight(level: u2) u8 {
    return switch (@as(u8, level)) {
        0 => 1,
        1 => 2,
        2 => 4,
        3 => 8,
        else => unreachable,
    };
}

pub export fn proof_bounds_and_panics() void {
    const raw = zkani.any([8]u8);
    const offset = zkani.any(usize);
    const fallback = zkani.any(u16);
    const total = zkani.any(u32);
    const count = zkani.any(u32);
    const level = zkani.any(u2);

    const tag = parseHeaderTag(&raw, offset);
    if (tag) |t| {
        zkani.assert(offset <= raw.len - HEADER_BYTES, "valid offset window");
        const expected = (@as(u16, raw[offset]) << 8) |
            @as(u16, raw[offset + 1]);
        zkani.assert(t == expected, "tag matches big-endian header bytes");
    }

    const resolved = unwrapOrDefault(tag, fallback);
    if (tag) |t| {
        zkani.assert(resolved == t, "present tag returned verbatim");
    } else {
        zkani.assert(resolved == fallback, "null tag returns fallback");
    }

    const avg = safeAverage(total, count);
    if (avg) |q| {
        zkani.assert(count > 0, "divisor is non-zero");
        zkani.assert(q <= total, "quotient never exceeds dividend");
    } else {
        zkani.assert(count == 0, "null only when divisor is zero");
    }

    const weight = priorityWeight(level);
    zkani.assert(weight >= 1 and weight <= 8, "weight stays in 1..8");

    zkani.cover(tag != null);
    zkani.cover(tag == null);
    zkani.cover(avg != null);
    zkani.cover(avg == null);
    zkani.cover(weight == 1);
    zkani.cover(weight == 8);
}
