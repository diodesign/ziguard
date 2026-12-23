//! Example: overflow-safe `alignUp` verified with zkani + CBMC.
//!
//! Returns `null` if and only if the mathematically aligned address exceeds
//! `std.math.maxInt(u64)`. Includes `zkani.cover(...)` reachability checks so
//! CBMC `--cover cover` confirms the preconditions are non-vacuous and all
//! three branches (already-aligned, rounded-up, and overflow -> `null`) are
//! reachable.

const std = @import("std");
const zkani = @import("zkani");

pub const panic = zkani.panic;

/// Aligns `addr` upward to the next multiple of power-of-two `alignment`.
/// Returns `null` if the aligned address would overflow `u64`.
pub fn alignUp(addr: u64, alignment: u64) ?u64 {
    const mask = alignment - 1;
    const sum, const overflow = @addWithOverflow(addr, mask);
    if (overflow != 0) return null;
    return sum & ~mask;
}

pub export fn proof_align_up_fixed() void {
    const addr = zkani.any(u64);
    const alignment = zkani.any(u64);

    // Precondition: `alignment` is a non-zero power of two.
    zkani.assume(alignment > 0);
    zkani.assume((alignment & (alignment - 1)) == 0);

    const result = alignUp(addr, alignment);

    if (result) |aligned| {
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
    } else {
        // Completeness: `null` occurs only when overflow is unavoidable.
        zkani.assert(
            addr > std.math.maxInt(u64) - (alignment - 1),
            "null must only be returned when aligned result exceeds u64",
        );
    }

    // Reachability checks (verified via `cbmc --cover cover`).
    zkani.cover(result != null and result.? == addr);
    zkani.cover(result != null and result.? > addr);
    zkani.cover(result == null);
}
