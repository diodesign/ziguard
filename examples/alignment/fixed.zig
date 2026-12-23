//! Example: overflow-safe `alignUp` verified with ziguard + CBMC.
//!
//! Returns `null` if and only if the mathematically aligned address exceeds
//! `std.math.maxInt(u64)`. Includes `ziguard.cover(...)` reachability checks so
//! CBMC `--cover cover` confirms the preconditions are non-vacuous and all
//! three branches (already-aligned, rounded-up, and overflow -> `null`) are
//! reachable.

const std = @import("std");
const ziguard = @import("ziguard");

pub const panic = ziguard.panic;

/// Aligns `addr` upward to the next multiple of power-of-two `alignment`.
/// Returns `null` if the aligned address would overflow `u64`.
pub fn alignUp(addr: u64, alignment: u64) ?u64 {
    const mask = alignment - 1;
    const sum, const overflow = @addWithOverflow(addr, mask);
    if (overflow != 0) return null;
    return sum & ~mask;
}

pub export fn proof_align_up_fixed() void {
    const addr = ziguard.any(u64);
    const alignment = ziguard.any(u64);

    // Precondition: `alignment` is a non-zero power of two.
    ziguard.assume(alignment > 0);
    ziguard.assume((alignment & (alignment - 1)) == 0);

    const result = alignUp(addr, alignment);

    if (result) |aligned| {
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
    } else {
        // Completeness: `null` occurs only when overflow is unavoidable.
        ziguard.assert(
            addr > std.math.maxInt(u64) - (alignment - 1),
            "null must only be returned when aligned result exceeds u64",
        );
    }

    // Reachability checks (verified via `cbmc --cover cover`).
    ziguard.cover(result != null and result.? == addr);
    ziguard.cover(result != null and result.? > addr);
    ziguard.cover(result == null);
}
