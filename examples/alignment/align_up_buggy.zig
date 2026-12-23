//! Example: buggy `alignUp` with an intentional integer overflow bug.
//!
//! When `addr` is near `std.math.maxInt(u64)`, `addr + (alignment - 1)`
//! overflows `u64`, triggering Zig's runtime integer overflow safety check.
//! CBMC catches this bug and emits a concrete counterexample for `addr` and
//! `alignment`.

const zkani = @import("zkani");

pub const panic = zkani.panic;

/// Aligns `addr` upward to the next multiple of power-of-two `alignment`.
/// BUG: `addr + (alignment - 1)` overflows near `maxInt(u64)`.
pub fn alignUp(addr: u64, alignment: u64) u64 {
    return (addr + (alignment - 1)) & ~(alignment - 1);
}

pub export fn proof_align_up_buggy() void {
    const addr = zkani.any(u64);
    const alignment = zkani.any(u64);

    // Precondition: `alignment` is a non-zero power of two.
    zkani.assume(alignment > 0);
    zkani.assume((alignment & (alignment - 1)) == 0);

    const aligned = alignUp(addr, alignment);

    zkani.assert(
        aligned >= addr,
        "aligned address must be >= input address",
    );
    zkani.assert(
        (aligned & (alignment - 1)) == 0,
        "result must be aligned",
    );
    zkani.assert(
        aligned - addr < alignment,
        "result must be the minimal aligned address",
    );
}
