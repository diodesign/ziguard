//! Self-test harnesses for Zig runtime safety panics:
//! null optional unwrap, `unreachable`, division by zero, `@panic`, and
//! `std.debug.assert`.

const std = @import("std");
const ziguard = @import("ziguard");

pub const panic = ziguard.panic;

/// Must-fail: unwrapping an unconstrained optional triggers `unwrapNull`.
pub export fn proof_unwrap_null_fail() void {
    const opt = ziguard.any(?u32);
    const val = opt.?;
    _ = val;
}

/// Must-pass: checking for null before unwrapping never panics.
pub export fn proof_unwrap_null_guarded_pass() void {
    const opt = ziguard.any(?u32);
    if (opt != null) {
        const val = opt.?;
        ziguard.assert(val == opt.?, "unwrapped value is consistent");
    }
    ziguard.cover(opt == null);
    ziguard.cover(opt != null);
}

/// Must-fail: reachable `unreachable` branch triggers `reachedUnreachable`.
pub export fn proof_unreachable_fail() void {
    const x = ziguard.any(u8);
    if (x == 42) unreachable;
}

/// Must-pass: precondition makes the `unreachable` branch genuinely dead.
pub export fn proof_unreachable_guarded_pass() void {
    const x = ziguard.any(u8);
    ziguard.assume(x < 42);
    if (x == 42) unreachable;
    ziguard.assert(x < 42, "x remains below 42");
    ziguard.cover(x == 0);
    ziguard.cover(x == 41);
}

/// Must-fail: dividing by an unconstrained divisor triggers `divideByZero`.
pub export fn proof_div_by_zero_fail() void {
    const num = ziguard.any(u32);
    const den = ziguard.any(u32);
    const q = num / den;
    _ = q;
}

/// Must-pass: guarding against zero divisor prevents division-by-zero panic.
pub export fn proof_div_by_zero_guarded_pass() void {
    const num = ziguard.any(u32);
    const den = ziguard.any(u32);
    ziguard.assume(den > 0);
    const q = num / den;
    ziguard.assert(q <= num, "unsigned quotient cannot exceed numerator");
    ziguard.cover(q == 0);
    ziguard.cover(q > 0);
}

/// Must-fail: reachable `@panic` triggers `ziguard.panic.call`.
pub export fn proof_at_panic_fail() void {
    const x = ziguard.any(u8);
    if (x > 200) @panic("explicit panic threshold exceeded");
}

/// Must-pass: precondition prevents reaching `@panic`.
pub export fn proof_at_panic_guarded_pass() void {
    const x = ziguard.any(u8);
    ziguard.assume(x <= 200);
    if (x > 200) @panic("explicit panic threshold exceeded");
    ziguard.assert(x <= 200, "x stays within safe threshold");
    ziguard.cover(x == 0);
    ziguard.cover(x == 200);
}

/// Must-fail: `std.debug.assert` lowers to `if (!ok) unreachable` and
/// triggers `reachedUnreachable` when violated.
pub export fn proof_std_debug_assert_fail() void {
    const x = ziguard.any(u16);
    std.debug.assert(x < 1000);
}

/// Must-pass: `std.debug.assert` holds under the assumed precondition.
pub export fn proof_std_debug_assert_pass() void {
    const x = ziguard.any(u16);
    ziguard.assume(x < 1000);
    std.debug.assert(x < 1000);
    ziguard.cover(x == 0);
    ziguard.cover(x == 999);
}

/// Must-fail: narrowing `@intCast` without a range check triggers
/// `integerOutOfBounds`.
pub export fn proof_intcast_fail() void {
    const x = ziguard.any(u32);
    const narrowed: u8 = @intCast(x);
    _ = narrowed;
}

/// Must-pass: range-checked `@intCast` preserves the exact value without
/// panicking.
pub export fn proof_intcast_guarded_pass() void {
    const x = ziguard.any(u32);
    ziguard.assume(x <= 255);
    const narrowed: u8 = @intCast(x);
    ziguard.assert(
        @as(u32, narrowed) == x,
        "guarded @intCast preserves original value",
    );
    ziguard.cover(narrowed == 0);
    ziguard.cover(narrowed == 255);
}
