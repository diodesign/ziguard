//! Example: buggy `alignUp` with an intentional integer overflow bug.
//!
//! When `addr` is near `std.math.maxInt(u64)`, `addr + (alignment - 1)`
//! overflows `u64`, triggering Zig's runtime integer overflow safety check.
//! CBMC catches this bug and emits a concrete counterexample for `addr` and
//! `alignment`.

const ziguard = @import("ziguard");

pub const panic = ziguard.panic;

/// Aligns `addr` upward to the next multiple of power-of-two `alignment`.
/// BUG: `addr + (alignment - 1)` overflows near `maxInt(u64)`.
pub fn alignUp(addr: u64, alignment: u64) u64 {
    return (addr + (alignment - 1)) & ~(alignment - 1);
}

pub export fn proof_align_up_buggy() void {
    const addr = ziguard.any(u64);
    const alignment = ziguard.any(u64);

    // Precondition: `alignment` is a non-zero power of two.
    ziguard.assume(alignment > 0);
    ziguard.assume((alignment & (alignment - 1)) == 0);

    const aligned = alignUp(addr, alignment);

    ziguard.assert(
        aligned >= addr,
        "aligned address must be >= input address",
    );
    ziguard.assert(
        (aligned & (alignment - 1)) == 0,
        "result must be aligned",
    );
    ziguard.assert(
        aligned - addr < alignment,
        "result must be the minimal aligned address",
    );
}
