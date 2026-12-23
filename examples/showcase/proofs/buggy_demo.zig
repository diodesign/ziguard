//! Documented negative demo: catching a subtle half-open range-overlap bug.
//!
//! Imports `range_alloc.Range` directly and contrasts `buggyOverlaps` (which
//! mistakenly uses `<=` instead of `<` on exclusive ends) against the
//! non-overlap invariant of `range_alloc.splitAt`. Running `ziguard verify` on
//! this file fails loudly with a mapped `.zig:line:col` counterexample.

const ziguard = @import("ziguard");
const range_alloc = @import("range_alloc");

pub const panic = ziguard.panic;

/// BUG: treats touching exclusive endpoints (`a.end == b.base`) as overlapping.
fn buggyOverlaps(a: range_alloc.Range, b: range_alloc.Range) bool {
    if (!a.isValid() or !b.isValid()) return false;
    const a_end = a.end().?;
    const b_end = b.end().?;
    return a.base <= b_end and b.base <= a_end;
}

pub export fn proof_buggy_overlap_demo() void {
    const region = ziguard.any(range_alloc.Range);
    const offset = ziguard.any(u64);

    if (range_alloc.splitAt(region, offset)) |parts| {
        ziguard.assert(
            !buggyOverlaps(parts.head, parts.tail),
            "adjacent split ranges must not overlap",
        );
    }
    ziguard.cover(range_alloc.splitAt(region, offset) != null);
}
