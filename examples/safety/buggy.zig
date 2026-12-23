//! Example: realistic off-by-one slice indexing bug caught by `ziguard.panic`.
//!
//! `readTailByte` checks `used > buf.len` but forgets that valid indices end at
//! `used - 1`. When `used == buf.len`, `buf[used]` triggers
//! `ziguard.panic.outOfBounds` automatically with a concrete counterexample.

const ziguard = @import("ziguard");

pub const panic = ziguard.panic;

/// Returns the last active byte of `buf[0..used]`.
/// BUG: indexes `buf[used]` instead of `buf[used - 1]`.
pub fn readTailByte(buf: []const u8, used: usize) ?u8 {
    if (used == 0 or used > buf.len) return null;
    return buf[used];
}

pub export fn proof_bounds_buggy() void {
    const buf = ziguard.any([8]u8);
    const used = ziguard.any(usize);

    const tail = readTailByte(&buf, used);
    if (used == 0 or used > buf.len) {
        ziguard.assert(tail == null, "invalid used length returns null");
    } else {
        ziguard.assert(tail != null, "valid used length returns a byte");
    }
    ziguard.cover(tail != null);
    ziguard.cover(tail == null);
}
