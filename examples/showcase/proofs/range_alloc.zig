//! Formal proofs directly importing production `src/range_alloc.zig`.
//!
//! Proves overflow freedom, alignment minimality, split non-overlap, overlap
//! symmetry, and saturating/clamped bounds with 100% `ziguard.cover` coverage.

const std = @import("std");
const ziguard = @import("ziguard");
const range_alloc = @import("range_alloc");

pub const panic = ziguard.panic;

pub export fn proof_align_up_contract() void {
    const addr = ziguard.any(u64);
    const alignment = ziguard.any(u64);
    const res = range_alloc.alignUp(addr, alignment);

    if (res) |aligned| {
        ziguard.assert(
            range_alloc.isPowerOfTwo(alignment),
            "success requires power-of-two alignment",
        );
        ziguard.assert(aligned >= addr, "aligned address is monotonic");
        ziguard.assert(
            (aligned & (alignment - 1)) == 0,
            "result is aligned to boundary",
        );
        ziguard.assert(
            aligned - addr < alignment,
            "result is the minimal aligned address",
        );
    } else if (range_alloc.isPowerOfTwo(alignment)) {
        ziguard.assert(
            addr > std.math.maxInt(u64) - (alignment - 1),
            "valid alignment returns null only on u64 overflow",
        );
    }

    ziguard.cover(!range_alloc.isPowerOfTwo(alignment) and res == null);
    ziguard.cover(res != null and res.? == addr);
    ziguard.cover(res != null and res.? > addr);
    ziguard.cover(range_alloc.isPowerOfTwo(alignment) and res == null);
}

pub export fn proof_split_and_overlap_invariants() void {
    const r = ziguard.any(range_alloc.Range);
    const other = ziguard.any(range_alloc.Range);
    const offset = ziguard.any(u64);

    // Overlap is symmetric for all possible range pairs (valid or invalid).
    ziguard.assert(
        range_alloc.overlaps(r, other) == range_alloc.overlaps(other, r),
        "overlaps is symmetric",
    );

    const split = range_alloc.splitAt(r, offset);
    if (split) |parts| {
        ziguard.assert(parts.head.isValid(), "head half is valid");
        ziguard.assert(parts.tail.isValid(), "tail half is valid");
        ziguard.assert(
            parts.head.len + parts.tail.len == r.len,
            "split conserves total length",
        );
        ziguard.assert(
            parts.head.end().? == parts.tail.base,
            "split halves are contiguous",
        );
        ziguard.assert(
            parts.tail.end().? == r.end().?,
            "tail ends at original range end",
        );
        ziguard.assert(
            !range_alloc.overlaps(parts.head, parts.tail),
            "split halves never overlap",
        );
        ziguard.assert(
            range_alloc.overlaps(r, parts.head),
            "parent overlaps head half",
        );
        ziguard.assert(
            range_alloc.overlaps(r, parts.tail),
            "parent overlaps tail half",
        );
    }

    ziguard.cover(split != null);
    ziguard.cover(split == null and r.isValid());
    ziguard.cover(!r.isValid());
    ziguard.cover(range_alloc.overlaps(r, other));
    ziguard.cover(
        r.isValid() and other.isValid() and !range_alloc.overlaps(r, other),
    );
}

pub export fn proof_bounds_helpers_contract() void {
    const base = ziguard.any(u64);
    const delta = ziguard.any(u64);
    const adv = range_alloc.saturatingAdvance(base, delta);
    const adv_sum, const adv_ov = @addWithOverflow(base, delta);
    const expected_adv = if (adv_ov != 0) std.math.maxInt(u64) else adv_sum;
    ziguard.assert(
        adv == expected_adv,
        "saturatingAdvance equals exact saturating u64 addition",
    );

    const requested = ziguard.any(u64);
    const limit = ziguard.any(u64);
    const clamped = range_alloc.clampedLen(requested, limit);
    const expected_clamped = if (requested < limit) requested else limit;
    ziguard.assert(
        clamped == expected_clamped,
        "clampedLen equals exact min(requested, limit)",
    );

    ziguard.cover(base < std.math.maxInt(u64) and adv == std.math.maxInt(u64));
    ziguard.cover(adv_ov == 0 and delta > 0);
    ziguard.cover(clamped > 0 and requested > limit);
    ziguard.cover(clamped > 0 and requested <= limit);
}
