//! Regression tests for `std.atomic.Value`, `std.atomic.spinLoopHint`, and
//! `std.crypto.secureZero` under CBMC sequential verification semantics.

const std = @import("std");
const ziguard = @import("ziguard");

pub const panic = ziguard.panic;

pub export fn proof_atomics_and_secure_zero_pass() void {
    const init_val = ziguard.anyRange(u32, 0, 1000);
    var counter = std.atomic.Value(u32).init(init_val);

    const prev_add = counter.fetchAdd(1, .seq_cst);
    ziguard.assert(prev_add == init_val, "fetchAdd returns previous value");
    ziguard.assert(
        counter.load(.acquire) == init_val + 1,
        "load reflects incremented atomic value",
    );

    const cas_res = counter.cmpxchgStrong(
        init_val + 1,
        init_val + 5,
        .acq_rel,
        .monotonic,
    );
    ziguard.assert(cas_res == null, "matching cmpxchgStrong succeeds");
    ziguard.assert(
        counter.load(.monotonic) == init_val + 5,
        "cmpxchgStrong writes replacement value",
    );

    const prev_swap = counter.swap(42, .acq_rel);
    ziguard.assert(prev_swap == init_val + 5, "swap returns prior value");
    const prev_sub = counter.fetchSub(2, .release);
    ziguard.assert(prev_sub == 42, "fetchSub returns prior value");
    ziguard.assert(counter.load(.seq_cst) == 40, "atomic ends at 40");

    std.atomic.spinLoopHint();

    var secret: [4]u8 = ziguard.any([4]u8);
    const had_nonzero = secret[0] != 0 or secret[3] != 0;
    std.crypto.secureZero(u8, &secret);
    for (secret) |b| {
        ziguard.assert(b == 0, "secureZero clears every secret byte");
    }

    ziguard.cover(init_val == 0 and had_nonzero);
    ziguard.cover(init_val > 0 and !had_nonzero);
}

pub export fn proof_atomic_cmpxchg_bug_fail() void {
    const init_val = ziguard.any(u32);
    var counter = std.atomic.Value(u32).init(init_val);
    const cas_res = counter.cmpxchgStrong(0, 7, .acq_rel, .monotonic);
    ziguard.assert(
        cas_res == null,
        "bug: assumes cmpxchgStrong always succeeds",
    );
    ziguard.cover(true);
}

pub export fn proof_secure_zero_partial_bug_fail() void {
    var secret: [4]u8 = ziguard.any([4]u8);
    // Deliberate off-by-one: omits the final byte.
    std.crypto.secureZero(u8, secret[0..3]);
    ziguard.assert(secret[3] == 0, "bug: trailing secret byte was not zeroed");
    ziguard.cover(true);
}
