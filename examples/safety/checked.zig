//! Example: Zig runtime safety checks proved panic-free by `ziguard.panic`.
//!
//! Demonstrates checked slice parsing, division-by-zero prevention, guarded
//! optional unwrapping, and proven-unreachable branch elimination with full
//! `ziguard.cover` reachability across every branch.

const ziguard = @import("ziguard");

pub const panic = ziguard.panic;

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
    const raw = ziguard.any([8]u8);
    const offset = ziguard.any(usize);
    const fallback = ziguard.any(u16);
    const total = ziguard.any(u32);
    const count = ziguard.any(u32);
    const level = ziguard.any(u2);

    const tag = parseHeaderTag(&raw, offset);
    if (tag) |t| {
        ziguard.assert(offset <= raw.len - HEADER_BYTES, "valid offset window");
        const expected = (@as(u16, raw[offset]) << 8) |
            @as(u16, raw[offset + 1]);
        ziguard.assert(t == expected, "tag matches big-endian header bytes");
    }

    const resolved = unwrapOrDefault(tag, fallback);
    if (tag) |t| {
        ziguard.assert(resolved == t, "present tag returned verbatim");
    } else {
        ziguard.assert(resolved == fallback, "null tag returns fallback");
    }

    const avg = safeAverage(total, count);
    if (avg) |q| {
        ziguard.assert(count > 0, "divisor is non-zero");
        ziguard.assert(q <= total, "quotient never exceeds dividend");
    } else {
        ziguard.assert(count == 0, "null only when divisor is zero");
    }

    const weight = priorityWeight(level);
    ziguard.assert(weight >= 1 and weight <= 8, "weight stays in 1..8");

    ziguard.cover(tag != null);
    ziguard.cover(tag == null);
    ziguard.cover(avg != null);
    ziguard.cover(avg == null);
    ziguard.cover(weight == 1);
    ziguard.cover(weight == 8);
}
