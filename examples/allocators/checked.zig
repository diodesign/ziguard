//! Example: allocator-use verification with both stock `FixedBufferAllocator`
//! (Tier 1 baseline) and `ziguard.CheckedAllocator` (Tier 2 OOM, non-LIFO
//! leak, and reallocation verification).

const std = @import("std");
const ziguard = @import("ziguard");

pub const panic = ziguard.panic;

const FBA_BUF_BYTES: usize = 32;
const CHECKED_BUF_BYTES: usize = 64;
const MAX_LIVE_SLOTS: usize = 4;

const SessionError = error{
    OomFirst,
    OomSecond,
    OomRealloc,
};

fn runCheckedSession(
    alloc: std.mem.Allocator,
    ca: *const ziguard.CheckedAllocator(MAX_LIVE_SLOTS),
    seed: u32,
) SessionError!void {
    const first = alloc.alloc(u32, 2) catch return error.OomFirst;
    var first_freed = false;
    errdefer if (!first_freed) alloc.free(first);
    first[0] = seed;
    first[1] = seed ^ 0x5a5a;

    var second = alloc.alloc(u32, 2) catch return error.OomSecond;
    errdefer alloc.free(second);
    second[0] = first[0];
    second[1] = first[1];

    ziguard.assert(
        ca.liveCount() == 2 and ca.liveBytes() == 16,
        "two 8-byte allocations must be live",
    );

    // Non-LIFO free: release `first` before `second` so `second` stays live.
    alloc.free(first);
    first_freed = true;
    ziguard.assert(
        ca.liveCount() == 1 and ca.liveBytes() == 8,
        "non-LIFO free must leave only second live",
    );

    // Grow `second` from 2 to 4 elements; may resize in place or relocate.
    second = alloc.realloc(second, 4) catch return error.OomRealloc;
    ziguard.assert(
        second[0] == seed and second[1] == (seed ^ 0x5a5a),
        "realloc must preserve existing elements",
    );
    ziguard.assert(
        ca.liveCount() == 1 and ca.liveBytes() == 16,
        "grown allocation must account for 16 live bytes",
    );
    second[2] = 1;
    second[3] = 2;

    alloc.free(second);
    ziguard.assert(
        ca.liveCount() == 0 and ca.liveBytes() == 0,
        "all allocations must be released on success",
    );
}

/// Tier 1: stock `FixedBufferAllocator` and `ArrayList.initBuffer` with
/// `appendBounded` prove bounds, alignment, and capacity OOM handling.
pub export fn proof_fixed_buffer_allocator() void {
    var fba_buf: [FBA_BUF_BYTES]u8 align(8) = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&fba_buf);
    const alloc = fba.allocator();

    const count = ziguard.anyRange(usize, 1, 10);
    if (alloc.alloc(u32, count)) |items| {
        defer alloc.free(items);
        ziguard.assert(
            count <= FBA_BUF_BYTES / @sizeOf(u32),
            "FBA allocation cannot exceed backing capacity",
        );
        items[0] = 0x1234;
        items[items.len - 1] = 0x5678;
        ziguard.assert(
            items[items.len - 1] == 0x5678,
            "last written element must read back",
        );
        ziguard.cover(count == 1);
        ziguard.cover(count == 8);
    } else |_| {
        ziguard.assert(
            count > FBA_BUF_BYTES / @sizeOf(u32),
            "FBA OOM only occurs beyond 32-byte capacity",
        );
        ziguard.cover(true);
    }

    var list_buf: [4]u8 = undefined;
    var list = std.ArrayList(u8).initBuffer(&list_buf);
    const tag = ziguard.any(u8);
    list.appendBounded(tag) catch unreachable;
    ziguard.assert(
        list.items.len == 1 and list.items[0] == tag,
        "ArrayList.initBuffer appendBounded must store element",
    );
    ziguard.cover(list.items[0] == 0);
}

/// Tier 2: `CheckedAllocator` proves non-LIFO frees, realloc relocation, and
/// zero leaks across every nondeterministic OOM failure path.
pub export fn proof_checked_allocator_oom_and_leaks() void {
    var backing: [CHECKED_BUF_BYTES]u8 align(8) = undefined;
    var ca = ziguard.CheckedAllocator(MAX_LIVE_SLOTS).init(&backing, .{
        .oom = .nondet,
    });
    defer ca.assertNoLeaks();

    const seed = ziguard.any(u32);
    const res = runCheckedSession(ca.allocator(), &ca, seed);

    ziguard.cover(if (res) |_| false else |e| e == error.OomFirst);
    ziguard.cover(if (res) |_| false else |e| e == error.OomSecond);
    ziguard.cover(if (res) |_| false else |e| e == error.OomRealloc);
    ziguard.cover(if (res) |_| true else |_| false);
}
