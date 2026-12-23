//! Self-test harness for CBMC loop `--unwind` + `--unwinding-assertions`.
//!
//! Verified twice by the self-test runner:
//! 1. With `--unwind 4` -> must-fail on CBMC's unwinding assertion.
//! 2. With `--unwind 10` -> must-pass with `--unwinding-assertions` + cover.

const zkani = @import("zkani");

pub const panic = zkani.panic;

fn boundedSum(buf: []const u8, count: usize) u16 {
    var total: u16 = 0;
    var i: usize = 0;
    while (i < count) : (i += 1) {
        total += buf[i];
    }
    return total;
}

pub export fn proof_bounded_loop() void {
    const buf = zkani.any([8]u8);
    const count = zkani.any(usize);
    zkani.assume(count <= buf.len);

    const total = boundedSum(buf[0..], count);
    zkani.assert(
        total <= @as(u16, @intCast(count)) * 255,
        "sum cannot exceed count * 255",
    );

    zkani.cover(count == 0);
    zkani.cover(count == 8);
    zkani.cover(total > 0);
}
