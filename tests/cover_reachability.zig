//! Self-test harnesses for `ziguard.cover` reachability enforcement.
//!
//! All six proofs live in the same translation unit so the self-test runner
//! also verifies that `--drop-unused-functions` prevents sibling proof
//! functions from causing false coverage failures while still enforcing
//! `ziguard.cover` inside helper functions called by the active proof.

const ziguard = @import("ziguard");

pub const panic = ziguard.panic;

fn reachableHelper(x: u32) void {
    ziguard.cover(x == 7);
}

fn unreachableHelper(x: u32) void {
    ziguard.cover(x > 100);
}

/// Must-fail reachability: contradictory `assume` makes every path vacuous.
pub export fn proof_vacuous_assume_fail() void {
    const x = ziguard.any(u32);
    ziguard.assume(x < 10);
    ziguard.assume(x > 20);
    ziguard.cover(true);
}

/// Must-fail reachability: `ziguard.cover(false)` is never satisfiable.
pub export fn proof_cover_false_fail() void {
    const x = ziguard.any(u32);
    ziguard.assert(x == x, "reflexivity");
    ziguard.cover(false);
}

/// Must-fail reachability: precondition excludes the `x >= 10` branch.
pub export fn proof_unreachable_branch_fail() void {
    const x = ziguard.any(u32);
    ziguard.assume(x < 10);
    if (x < 10) {
        ziguard.cover(true);
    } else {
        ziguard.cover(true);
    }
}

/// Must-pass reachability: all branches (including helper cover) are
/// reachable, and sibling failing proofs in this file do not taint it.
pub export fn proof_reachable_branches_pass() void {
    const x = ziguard.any(u32);
    ziguard.assume(x < 20);
    reachableHelper(x);
    if (x < 10) {
        ziguard.cover(true);
    } else {
        ziguard.cover(true);
    }
    ziguard.assert(x < 20, "x stays below 20");
}

/// Must-fail reachability: `ziguard.cover` inside a called helper is
/// unreachable under the caller's precondition and must still be caught.
pub export fn proof_helper_cover_unreachable_fail() void {
    const x = ziguard.any(u32);
    ziguard.assume(x < 50);
    unreachableHelper(x);
    ziguard.cover(x == 25);
}

/// Must-fail cover enforcement: contains zero `ziguard.cover(...)` goals, so
/// requesting `--cover cover` enforcement must fail loudly rather than
/// accepting CBMC's `"0 of 0 covered (100.0%)"`.
pub export fn proof_zero_cover_goals_fail() void {
    const x = ziguard.any(u32);
    ziguard.assert(x == x, "reflexivity");
}
