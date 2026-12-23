//! Formal proofs directly importing production `src/range_alloc.zig`.
//!
//! Proves overflow freedom, alignment minimality, split non-overlap, overlap
//! symmetry, and saturating/clamped bounds with 100% `zkani.cover` coverage.

const std = @import("std");
const zkani = @import("zkani");
const range_alloc = @import("range_alloc");

pub const panic = zkani.panic;

pub export fn proof_align_up_contract() void {
    const addr = zkani.any(u64);
    const alignment = zkani.any(u64);
    const res = range_alloc.alignUp(addr, alignment);

    if (res) |aligned| {
        zkani.assert(
            range_alloc.isPowerOfTwo(alignment),
            "success requires power-of-two alignment",
        );
        zkani.assert(aligned >= addr, "aligned address is monotonic");
        zkani.assert(
            (aligned & (alignment - 1)) == 0,
            "result is aligned to boundary",
        );
        zkani.assert(
            aligned - addr < alignment,
            "result is the minimal aligned address",
        );
    } else if (range_alloc.isPowerOfTwo(alignment)) {
        zkani.assert(
            addr > std.math.maxInt(u64) - (alignment - 1),
            "valid alignment returns null only on u64 overflow",
        );
    }

    zkani.cover(!range_alloc.isPowerOfTwo(alignment) and res == null);
    zkani.cover(res != null and res.? == addr);
    zkani.cover(res != null and res.? > addr);
    zkani.cover(range_alloc.isPowerOfTwo(alignment) and res == null);
}

pub export fn proof_split_and_overlap_invariants() void {
    const r = zkani.any(range_alloc.Range);
    const other = zkani.any(range_alloc.Range);
    const offset = zkani.any(u64);

    // Overlap is symmetric for all possible range pairs (valid or invalid).
    zkani.assert(
        range_alloc.overlaps(r, other) == range_alloc.overlaps(other, r),
        "overlaps is symmetric",
    );

    const split = range_alloc.splitAt(r, offset);
    if (split) |parts| {
        zkani.assert(parts.head.isValid(), "head half is valid");
        zkani.assert(parts.tail.isValid(), "tail half is valid");
        zkani.assert(
            parts.head.len + parts.tail.len == r.len,
            "split conserves total length",
        );
        zkani.assert(
            parts.head.end().? == parts.tail.base,
            "split halves are contiguous",
        );
        zkani.assert(
            parts.tail.end().? == r.end().?,
            "tail ends at original range end",
        );
        zkani.assert(
            !range_alloc.overlaps(parts.head, parts.tail),
            "split halves never overlap",
        );
        zkani.assert(
            range_alloc.overlaps(r, parts.head),
            "parent overlaps head half",
        );
        zkani.assert(
            range_alloc.overlaps(r, parts.tail),
            "parent overlaps tail half",
        );
    }

    zkani.cover(split != null);
    zkani.cover(split == null and r.isValid());
    zkani.cover(!r.isValid());
    zkani.cover(range_alloc.overlaps(r, other));
    zkani.cover(
        r.isValid() and other.isValid() and !range_alloc.overlaps(r, other),
    );
}

pub export fn proof_bounds_helpers_contract() void {
    const base = zkani.any(u64);
    const delta = zkani.any(u64);
    const adv = range_alloc.saturatingAdvance(base, delta);
    const adv_sum, const adv_ov = @addWithOverflow(base, delta);
    const expected_adv = if (adv_ov != 0) std.math.maxInt(u64) else adv_sum;
    zkani.assert(
        adv == expected_adv,
        "saturatingAdvance equals exact saturating u64 addition",
    );

    const requested = zkani.any(u64);
    const limit = zkani.any(u64);
    const clamped = range_alloc.clampedLen(requested, limit);
    const expected_clamped = if (requested < limit) requested else limit;
    zkani.assert(
        clamped == expected_clamped,
        "clampedLen equals exact min(requested, limit)",
    );

    zkani.cover(base < std.math.maxInt(u64) and adv == std.math.maxInt(u64));
    zkani.cover(adv_ov == 0 and delta > 0);
    zkani.cover(clamped > 0 and requested > limit);
    zkani.cover(clamped > 0 and requested <= limit);
}
