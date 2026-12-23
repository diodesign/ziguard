//! Self-test harnesses for Zig slice indexing and sub-slice bounds checks.

const zkani = @import("zkani");

pub const panic = zkani.panic;

/// Must-fail: indexing a slice with `idx == slice.len` triggers `outOfBounds`.
pub export fn proof_slice_oob_fail() void {
    const backing = zkani.any([8]u32);
    const slice: []const u32 = backing[0..];
    const idx = zkani.any(usize);
    zkani.assume(idx <= slice.len);
    const elem = slice[idx];
    _ = elem;
}

/// Must-fail: slicing with `start > end` triggers `startGreaterThanEnd`.
pub export fn proof_slice_start_gt_end_fail() void {
    const backing = zkani.any([8]u32);
    const slice: []const u32 = backing[0..];
    const start = zkani.any(usize);
    const end = zkani.any(usize);
    zkani.assume(start <= slice.len);
    zkani.assume(end <= slice.len);
    const sub = slice[start..end];
    _ = sub;
}

/// Must-pass: bounds-checked indexing and sub-slicing never panic.
pub export fn proof_slice_checked_pass() void {
    const backing = zkani.any([8]u32);
    const slice: []const u32 = backing[0..];
    const start = zkani.any(usize);
    const end = zkani.any(usize);
    const idx = zkani.any(usize);

    zkani.assume(start <= end);
    zkani.assume(end <= slice.len);
    const sub = slice[start..end];
    zkani.assert(
        sub.len == end - start,
        "sub-slice length equals end - start",
    );

    if (idx < sub.len) {
        zkani.assert(
            sub[idx] == backing[start + idx],
            "sub-slice element matches backing array",
        );
    }

    zkani.cover(sub.len == 0);
    zkani.cover(sub.len > 0 and idx < sub.len);
    zkani.cover(idx >= sub.len);
}
