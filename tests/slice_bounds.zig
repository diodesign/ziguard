//! Self-test harnesses for Zig slice indexing and sub-slice bounds checks.

const ziguard = @import("ziguard");

pub const panic = ziguard.panic;

/// Must-fail: indexing a slice with `idx == slice.len` triggers `outOfBounds`.
pub export fn proof_slice_oob_fail() void {
    const backing = ziguard.any([8]u32);
    const slice: []const u32 = backing[0..];
    const idx = ziguard.any(usize);
    ziguard.assume(idx <= slice.len);
    const elem = slice[idx];
    _ = elem;
}

/// Must-fail: slicing with `start > end` triggers `startGreaterThanEnd`.
pub export fn proof_slice_start_gt_end_fail() void {
    const backing = ziguard.any([8]u32);
    const slice: []const u32 = backing[0..];
    const start = ziguard.any(usize);
    const end = ziguard.any(usize);
    ziguard.assume(start <= slice.len);
    ziguard.assume(end <= slice.len);
    const sub = slice[start..end];
    _ = sub;
}

/// Must-pass: bounds-checked indexing and sub-slicing never panic.
pub export fn proof_slice_checked_pass() void {
    const backing = ziguard.any([8]u32);
    const slice: []const u32 = backing[0..];
    const start = ziguard.any(usize);
    const end = ziguard.any(usize);
    const idx = ziguard.any(usize);

    ziguard.assume(start <= end);
    ziguard.assume(end <= slice.len);
    const sub = slice[start..end];
    ziguard.assert(
        sub.len == end - start,
        "sub-slice length equals end - start",
    );

    if (idx < sub.len) {
        ziguard.assert(
            sub[idx] == backing[start + idx],
            "sub-slice element matches backing array",
        );
    }

    ziguard.cover(sub.len == 0);
    ziguard.cover(sub.len > 0 and idx < sub.len);
    ziguard.cover(idx >= sub.len);
}
