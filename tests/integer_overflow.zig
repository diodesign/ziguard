//! Self-test harnesses for Zig integer overflow safety checks.

const std = @import("std");
const ziguard = @import("ziguard");

pub const panic = ziguard.panic;

/// Must-fail: unconstrained unsigned addition overflows `u32`.
pub export fn proof_unsigned_overflow_fail() void {
    const a = ziguard.any(u32);
    const b = ziguard.any(u32);
    const sum = a + b;
    ziguard.assert(sum >= a, "sum must not wrap");
}

/// Must-fail: unconstrained signed addition overflows `i32`.
pub export fn proof_signed_overflow_fail() void {
    const a = ziguard.any(i32);
    const b = ziguard.any(i32);
    const sum = a + b;
    _ = sum;
}

/// Must-pass: checked arithmetic prevents unsigned and signed overflow.
pub export fn proof_overflow_safe_pass() void {
    const u_a = ziguard.any(u32);
    const u_b = ziguard.any(u32);
    const u_sum, const u_ov = @addWithOverflow(u_a, u_b);
    if (u_ov == 0) {
        ziguard.assert(
            u_sum >= u_a and u_sum >= u_b,
            "non-overflowing unsigned sum is >= operands",
        );
    } else {
        ziguard.assert(
            u_a > std.math.maxInt(u32) - u_b,
            "overflow flag implies mathematical overflow",
        );
    }

    const s_a = ziguard.any(i32);
    const s_b = ziguard.any(i32);
    ziguard.assume(s_a >= -1000 and s_a <= 1000);
    ziguard.assume(s_b >= -1000 and s_b <= 1000);
    const s_sum = s_a + s_b;
    ziguard.assert(
        s_sum >= -2000 and s_sum <= 2000,
        "bounded signed sum stays in range",
    );

    ziguard.cover(u_ov == 0);
    ziguard.cover(u_ov != 0);
    ziguard.cover(s_sum < 0);
    ziguard.cover(s_sum > 0);
}
