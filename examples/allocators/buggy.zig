//! Example: memory leak on an OOM error path caught by `CheckedAllocator`.
//!
//! `allocatePairLeaky` allocates `first`, omits `errdefer alloc.free(first);`,
//! and returns early when the second allocation fails with `OutOfMemory`.
//! `defer ca.assertNoLeaks();` catches the leaked allocation loudly.

const std = @import("std");
const ziguard = @import("ziguard");

pub const panic = ziguard.panic;

const BUF_BYTES: usize = 32;

fn allocatePairLeaky(alloc: std.mem.Allocator) error{OutOfMemory}!void {
    const first = try alloc.alloc(u32, 2);
    // BUG: missing `errdefer alloc.free(first);` leaks `first` if `second`
    // hits OOM.
    const second = try alloc.alloc(u32, 2);
    alloc.free(second);
    alloc.free(first);
}

pub export fn proof_allocator_leak_on_oom() void {
    var backing: [BUF_BYTES]u8 align(8) = undefined;
    var ca = ziguard.CheckedAllocator(4).init(&backing, .{
        .oom = .nondet,
    });
    defer ca.assertNoLeaks();

    const ok = if (allocatePairLeaky(ca.allocator())) |_| true else |_| false;
    ziguard.cover(ok);
    ziguard.cover(!ok);
}
