//! Example: contradictory `zkani.assume` caught loudly by `zkani.cover`.
//!
//! Over-constrained assumptions make every assertion pass vacuously because no
//! execution path reaches it. zkani runs CBMC `--cover cover` by default and
//! rejects this harness loudly as `cover_fail` with the exact unreachable line.

const zkani = @import("zkani");

pub const panic = zkani.panic;

pub export fn proof_vacuous_buggy() void {
    const threshold = zkani.any(u32);

    // Contradictory preconditions: no u32 satisfies both inequalities.
    zkani.assume(threshold > 100);
    zkani.assume(threshold < 50);

    // Passes vacuously under safety checks alone, but `zkani.cover` catches it.
    zkani.assert(threshold == 0, "vacuous assertion never actually executes");
    zkani.cover(threshold > 100);
}
