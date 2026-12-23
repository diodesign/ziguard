//! Example: realistic off-by-one slice indexing bug caught by `zkani.panic`.
//!
//! `readTailByte` checks `used > buf.len` but forgets that valid indices end at
//! `used - 1`. When `used == buf.len`, `buf[used]` triggers
//! `zkani.panic.outOfBounds` automatically with a concrete counterexample.

const zkani = @import("zkani");

pub const panic = zkani.panic;

/// Returns the last active byte of `buf[0..used]`.
/// BUG: indexes `buf[used]` instead of `buf[used - 1]`.
pub fn readTailByte(buf: []const u8, used: usize) ?u8 {
    if (used == 0 or used > buf.len) return null;
    return buf[used];
}

pub export fn proof_bounds_buggy() void {
    const buf = zkani.any([8]u8);
    const used = zkani.any(usize);

    const tail = readTailByte(&buf, used);
    if (used == 0 or used > buf.len) {
        zkani.assert(tail == null, "invalid used length returns null");
    } else {
        zkani.assert(tail != null, "valid used length returns a byte");
    }
    zkani.cover(tail != null);
    zkani.cover(tail == null);
}
