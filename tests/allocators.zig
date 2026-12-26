//! Self-test harnesses for allocator verification: stock
//! `std.heap.FixedBufferAllocator` (Tier 1) and `ziguard.CheckedAllocator`
//! (Tier 2 OOM injection, non-LIFO frees, realloc, and contract violations).

const std = @import("std");
const ziguard = @import("ziguard");

pub const panic = ziguard.panic;

/// Must-pass: stock `FixedBufferAllocator` allocation, bounds, alignment, and
/// `ArrayList.initBuffer` + `appendBounded` lifecycle.
pub export fn proof_fba_lifecycle_pass() void {
    var buf: [32]u8 align(8) = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const alloc = fba.allocator();

    const count = ziguard.anyRange(usize, 1, 4);
    const items = alloc.alloc(u32, count) catch unreachable;
    defer alloc.free(items);
    items[0] = 0x11;
    items[items.len - 1] = 0x22;
    ziguard.assert(items[items.len - 1] == 0x22, "FBA write reads back");

    var list_buf: [4]u8 = undefined;
    var list = std.ArrayList(u8).initBuffer(&list_buf);
    list.appendBounded(0x5a) catch unreachable;
    ziguard.assert(list.items.len == 1 and list.items[0] == 0x5a, "list ok");

    ziguard.cover(count == 1);
    ziguard.cover(count == 4);
}

/// Must-fail: out-of-bounds index on a `FixedBufferAllocator` slice panics.
pub export fn proof_fba_oob_fail() void {
    var buf: [32]u8 align(8) = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = fba.allocator().alloc(u32, 4) catch unreachable;
    const idx = ziguard.anyRange(usize, 0, 4);
    items[idx] = 0x5a;
}

/// Must-pass: `FixedBufferAllocator` capacity exhaustion returns `OutOfMemory`.
pub export fn proof_fba_oom_handled_pass() void {
    var buf: [32]u8 align(8) = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const count = ziguard.anyRange(usize, 1, 12);
    if (fba.allocator().alloc(u32, count)) |items| {
        defer fba.allocator().free(items);
        ziguard.assert(count <= 8, "fits in 32-byte buffer");
        ziguard.cover(true);
    } else |_| {
        ziguard.assert(count > 8, "OOM only above 32-byte capacity");
        ziguard.cover(true);
    }
}

fn nonLifoWork(
    alloc: std.mem.Allocator,
    ca: *const ziguard.CheckedAllocator(4),
) error{OutOfMemory}!void {
    const a = try alloc.alloc(u32, 2);
    var a_freed = false;
    errdefer if (!a_freed) alloc.free(a);

    const b = try alloc.alloc(u32, 2);
    errdefer alloc.free(b);
    ziguard.assert(ca.liveCount() == 2 and ca.liveBytes() == 16, "two live");

    // Non-LIFO free releases `a` first; `c` reuses `a`'s ledger slot.
    alloc.free(a);
    a_freed = true;
    ziguard.assert(ca.liveCount() == 1 and ca.liveBytes() == 8, "one live");

    const c = try alloc.alloc(u32, 2);
    alloc.free(b);
    alloc.free(c);
}

/// Must-pass: non-LIFO frees, slot reuse, and nondeterministic OOM recovery.
pub export fn proof_checked_non_lifo_oom_pass() void {
    var buf: [64]u8 align(8) = undefined;
    var ca = ziguard.CheckedAllocator(4).init(&buf, .{ .oom = .nondet });
    defer ca.assertNoLeaks();

    const ok = if (nonLifoWork(ca.allocator(), &ca)) |_| true else |_| false;
    ziguard.cover(ok);
    ziguard.cover(!ok);
}

fn threeAllocs(alloc: std.mem.Allocator) usize {
    const a = alloc.alloc(u32, 1) catch return 0;
    defer alloc.free(a);
    const b = alloc.alloc(u32, 1) catch return 1;
    defer alloc.free(b);
    const c = alloc.alloc(u32, 1) catch return 2;
    defer alloc.free(c);
    return 3;
}

/// Must-pass: symbolic `.fail_after` cutoff over an unaligned `[48]u8` buffer.
pub export fn proof_checked_fail_after_pass() void {
    var unaligned_buf: [48]u8 = undefined;
    const cutoff = ziguard.anyRange(usize, 0, 3);
    var ca = ziguard.CheckedAllocator(3).init(&unaligned_buf, .{
        .oom = .{ .fail_after = cutoff },
    });
    defer ca.assertNoLeaks();

    const succeeded = threeAllocs(ca.allocator());
    ziguard.assert(succeeded == cutoff, "fail_after matches exact cutoff");
    ziguard.cover(cutoff == 0);
    ziguard.cover(cutoff == 1);
    ziguard.cover(cutoff == 2);
    ziguard.cover(cutoff == 3);
}

/// Must-pass: `realloc` exercises both in-place growth and relocation copy,
/// and huge `maxInt(usize)` requests fail with `OutOfMemory` cleanly.
pub export fn proof_checked_realloc_huge_pass() void {
    var buf: [64]u8 align(8) = undefined;
    var ca = ziguard.CheckedAllocator(4).init(&buf, .{
        .oom = .capacity_only,
        .nondet_resize_fail = true,
    });
    defer ca.assertNoLeaks();
    const alloc = ca.allocator();

    const huge = alloc.alloc(u8, std.math.maxInt(usize));
    ziguard.assert(
        if (huge) |_| false else |_| true,
        "maxInt(usize) allocation must return OutOfMemory",
    );

    const initial = alloc.alloc(u32, 2) catch unreachable;
    initial[0] = 0xaaaa;
    initial[1] = 0xbbbb;
    const old_addr = @intFromPtr(initial.ptr);

    const grown = alloc.realloc(initial, 4) catch unreachable;
    defer alloc.free(grown);
    ziguard.assert(
        grown[0] == 0xaaaa and grown[1] == 0xbbbb,
        "realloc must preserve contents",
    );
    ziguard.assert(
        ca.liveCount() == 1 and ca.liveBytes() == 16,
        "grown allocation must track 16 live bytes",
    );
    const new_addr = @intFromPtr(grown.ptr);
    ziguard.cover(new_addr == old_addr);
    ziguard.cover(new_addr != old_addr);
}

/// Must-fail: missing `errdefer` leaks allocation on OOM early return.
pub export fn proof_checked_leak_on_oom_fail() void {
    var buf: [32]u8 align(8) = undefined;
    var ca = ziguard.CheckedAllocator(3).init(&buf, .{ .oom = .nondet });
    defer ca.assertNoLeaks();
    const alloc = ca.allocator();

    const first = alloc.alloc(u32, 2) catch return;
    const second = alloc.alloc(u32, 2) catch return;
    alloc.free(second);
    alloc.free(first);
}

/// Must-fail: freeing an already-freed pointer after slot reuse (ABA) fails.
pub export fn proof_checked_double_free_aba_fail() void {
    var buf: [48]u8 align(8) = undefined;
    var ca = ziguard.CheckedAllocator(2).init(&buf, .{});
    defer ca.assertNoLeaks();
    const alloc = ca.allocator();

    const first = alloc.alloc(u32, 2) catch unreachable;
    alloc.free(first);
    const reused = alloc.alloc(u32, 2) catch unreachable;
    defer alloc.free(reused);
    alloc.free(first);
}

/// Must-fail: freeing a stack pointer not owned by `CheckedAllocator` fails.
pub export fn proof_checked_foreign_free_fail() void {
    var buf: [32]u8 align(8) = undefined;
    var foreign: [8]u8 = @splat(0);
    var ca = ziguard.CheckedAllocator(2).init(&buf, .{});
    defer ca.assertNoLeaks();

    ca.allocator().free(&foreign);
}

/// Must-fail: freeing a sub-slice with mismatched length fails loudly.
pub export fn proof_checked_wrong_len_free_fail() void {
    var buf: [32]u8 align(8) = undefined;
    var ca = ziguard.CheckedAllocator(2).init(&buf, .{});
    defer ca.assertNoLeaks();
    const alloc = ca.allocator();

    const slice = alloc.alloc(u32, 4) catch unreachable;
    alloc.free(slice[0..2]);
}

/// Must-fail: freeing a live block with wrong alignment fails loudly.
pub export fn proof_checked_wrong_align_free_fail() void {
    var buf: [32]u8 align(8) = undefined;
    var ca = ziguard.CheckedAllocator(2).init(&buf, .{});
    defer ca.assertNoLeaks();
    const alloc = ca.allocator();

    const slice = alloc.alloc(u32, 2) catch unreachable;
    alloc.rawFree(std.mem.sliceAsBytes(slice), .@"8", 0);
}

/// Must-fail: exceeding `max_live` with buffer capacity remaining fails loudly.
pub export fn proof_checked_max_live_fail() void {
    var buf: [48]u8 align(8) = undefined;
    var ca = ziguard.CheckedAllocator(2).init(&buf, .{});
    defer ca.assertNoLeaks();
    const alloc = ca.allocator();

    const a = alloc.alloc(u32, 1) catch unreachable;
    defer alloc.free(a);
    const b = alloc.alloc(u32, 1) catch unreachable;
    defer alloc.free(b);
    const c = alloc.alloc(u32, 1) catch unreachable;
    defer alloc.free(c);
}

/// Must-fail: resizing an already-freed slice fails loudly.
pub export fn proof_checked_resize_freed_fail() void {
    var buf: [32]u8 align(8) = undefined;
    var ca = ziguard.CheckedAllocator(2).init(&buf, .{});
    defer ca.assertNoLeaks();
    const alloc = ca.allocator();

    const slice = alloc.alloc(u32, 2) catch unreachable;
    alloc.free(slice);
    _ = alloc.resize(slice, 4);
}

/// Must-fail: `rawAlloc` with zero length fails loudly even under `.nondet`.
pub export fn proof_checked_raw_alloc_zero_fail() void {
    var buf: [32]u8 align(8) = undefined;
    var ca = ziguard.CheckedAllocator(2).init(&buf, .{ .oom = .nondet });
    defer ca.assertNoLeaks();

    _ = ca.allocator().rawAlloc(0, .@"1", 0);
}

/// Must-fail: `rawResize` to zero length fails loudly.
pub export fn proof_checked_raw_resize_zero_fail() void {
    var buf: [32]u8 align(8) = undefined;
    var ca = ziguard.CheckedAllocator(2).init(&buf, .{});
    defer ca.assertNoLeaks();
    const alloc = ca.allocator();

    const slice = alloc.alloc(u8, 4) catch unreachable;
    defer alloc.free(slice);
    _ = alloc.rawResize(slice, .@"1", 0, 0);
}
