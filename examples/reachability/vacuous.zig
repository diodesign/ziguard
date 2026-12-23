//! Example: contradictory `ziguard.assume` caught loudly by `ziguard.cover`.
//!
//! Over-constrained assumptions make every assertion pass vacuously because no
//! execution path reaches it. ziguard runs CBMC `--cover cover` by default and
//! rejects this harness loudly as `cover_fail` with the exact unreachable line.

const ziguard = @import("ziguard");

pub const panic = ziguard.panic;

pub export fn proof_vacuous_buggy() void {
    const threshold = ziguard.any(u32);

    // Contradictory preconditions: no u32 satisfies both inequalities.
    ziguard.assume(threshold > 100);
    ziguard.assume(threshold < 50);

    // Passes vacuously under safety checks alone; `ziguard.cover` catches it.
    ziguard.assert(threshold == 0, "vacuous assertion never actually executes");
    ziguard.cover(threshold > 100);
}
