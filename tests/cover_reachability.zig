//! Self-test harnesses for `zkani.cover` reachability enforcement.
//!
//! All five proofs live in the same translation unit so the self-test runner
//! also verifies that `--drop-unused-functions` prevents sibling proof functions
//! from causing false coverage failures while still enforcing `zkani.cover`
//! inside helper functions called by the active proof.

const zkani = @import("zkani");

pub const panic = zkani.panic;

fn reachableHelper(x: u32) void {
    zkani.cover(x == 7);
}

fn unreachableHelper(x: u32) void {
    zkani.cover(x > 100);
}

/// Must-fail reachability: contradictory `assume` makes every path vacuous.
pub export fn proof_vacuous_assume_fail() void {
    const x = zkani.any(u32);
    zkani.assume(x < 10);
    zkani.assume(x > 20);
    zkani.cover(true);
}

/// Must-fail reachability: `zkani.cover(false)` is unconditionally unsatisfiable.
pub export fn proof_cover_false_fail() void {
    const x = zkani.any(u32);
    zkani.assert(x == x, "reflexivity");
    zkani.cover(false);
}

/// Must-fail reachability: precondition excludes the `x >= 10` branch.
pub export fn proof_unreachable_branch_fail() void {
    const x = zkani.any(u32);
    zkani.assume(x < 10);
    if (x < 10) {
        zkani.cover(true);
    } else {
        zkani.cover(true);
    }
}

/// Must-pass reachability: all branches (including helper cover) are reachable,
/// and sibling failing proofs in this file must not taint this harness.
pub export fn proof_reachable_branches_pass() void {
    const x = zkani.any(u32);
    zkani.assume(x < 20);
    reachableHelper(x);
    if (x < 10) {
        zkani.cover(true);
    } else {
        zkani.cover(true);
    }
    zkani.assert(x < 20, "x stays below 20");
}

/// Must-fail reachability: `zkani.cover` inside a called helper is unreachable
/// under the caller's precondition and MUST still be caught.
pub export fn proof_helper_cover_unreachable_fail() void {
    const x = zkani.any(u32);
    zkani.assume(x < 50);
    unreachableHelper(x);
    zkani.cover(x == 25);
}

/// Must-fail cover enforcement: contains zero `zkani.cover(...)` goals, so
/// requesting `--cover cover` enforcement must fail loudly rather than
/// accepting CBMC's `"0 of 0 covered (100.0%)"`.
pub export fn proof_zero_cover_goals_fail() void {
    const x = zkani.any(u32);
    zkani.assert(x == x, "reflexivity");
}
