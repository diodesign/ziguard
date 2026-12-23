//! Self-test harnesses for Zig integer overflow safety checks.

const std = @import("std");
const zkani = @import("zkani");

pub const panic = zkani.panic;

/// Must-fail: unconstrained unsigned addition overflows `u32`.
pub export fn proof_unsigned_overflow_fail() void {
    const a = zkani.any(u32);
    const b = zkani.any(u32);
    const sum = a + b;
    zkani.assert(sum >= a, "sum must not wrap");
}

/// Must-fail: unconstrained signed addition overflows `i32`.
pub export fn proof_signed_overflow_fail() void {
    const a = zkani.any(i32);
    const b = zkani.any(i32);
    const sum = a + b;
    _ = sum;
}

/// Must-pass: checked arithmetic prevents unsigned and signed overflow.
pub export fn proof_overflow_safe_pass() void {
    const u_a = zkani.any(u32);
    const u_b = zkani.any(u32);
    const u_sum, const u_ov = @addWithOverflow(u_a, u_b);
    if (u_ov == 0) {
        zkani.assert(
            u_sum >= u_a and u_sum >= u_b,
            "non-overflowing unsigned sum is >= operands",
        );
    } else {
        zkani.assert(
            u_a > std.math.maxInt(u32) - u_b,
            "overflow flag implies mathematical overflow",
        );
    }

    const s_a = zkani.any(i32);
    const s_b = zkani.any(i32);
    zkani.assume(s_a >= -1000 and s_a <= 1000);
    zkani.assume(s_b >= -1000 and s_b <= 1000);
    const s_sum = s_a + s_b;
    zkani.assert(
        s_sum >= -2000 and s_sum <= 2000,
        "bounded signed sum stays in range",
    );

    zkani.cover(u_ov == 0);
    zkani.cover(u_ov != 0);
    zkani.cover(s_sum < 0);
    zkani.cover(s_sum > 0);
}
