//! Ledger-checked, overflow-safe, fault-injecting allocator for ziguard proofs.
//!
//! All allocations reside within one caller-owned backing buffer (a single
//! CBMC object), keeping `std.mem.Allocator.realloc` relocation copies
//! same-object safe under `--pointer-check`. Freed addresses are never reused
//! (`end_index` is strictly monotonic), making double-free detection ABA-free
//! while allowing ledger slots to be reused up to `max_live` simultaneously
//! live allocations.

const std = @import("std");
const lib = @import("../lib.zig");
const Alignment = std.mem.Alignment;

/// Maximum `max_live` slot count; unrolled via `inline for` (zero loops).
pub const MAX_LIVE_LIMIT: usize = 64;

/// Out-Of-Memory (OOM) fault injection policy for `CheckedAllocator`.
pub const OomMode = union(enum) {
    /// Fail only on buffer exhaustion or `usize` size overflow.
    capacity_only,
    /// Nondeterministically fail allocations and growth via `any(bool)`.
    nondet,
    /// Fail once `alloc_attempts >= limit` (0-indexed; pass symbolic
    /// `ziguard.anyRange(usize, 0, k)` for linear O(k) OOM verification).
    fail_after: usize,
};

/// Configuration options for `CheckedAllocator`.
pub const Options = struct {
    /// Allocation OOM injection policy.
    oom: OomMode = .capacity_only,
    /// When true, `resize`/`remap` growth may nondeterministically decline
    /// in-place growth to exercise `Allocator.realloc` relocation paths.
    nondet_resize_fail: bool = false,
};

const MSG_LEAK = "ziguard.CheckedAllocator: memory leak detected";
const MSG_MAX_LIVE = "ziguard.CheckedAllocator: max_live exceeded";
const MSG_ALLOC_ZERO = "ziguard.CheckedAllocator: alloc with zero length";
const MSG_RESIZE_ZERO =
    "ziguard.CheckedAllocator: resize or remap to zero length";
const MSG_FREE_UNOWNED = "ziguard.CheckedAllocator: free of unowned pointer";
const MSG_FREE_DOUBLE =
    "ziguard.CheckedAllocator: double free or invalid pointer";
const MSG_FREE_LEN = "ziguard.CheckedAllocator: free with wrong length";
const MSG_FREE_ALIGN = "ziguard.CheckedAllocator: free with wrong alignment";
const MSG_RESIZE_UNOWNED =
    "ziguard.CheckedAllocator: resize of unowned pointer";
const MSG_RESIZE_FREED =
    "ziguard.CheckedAllocator: resize of freed or invalid pointer";
const MSG_RESIZE_LEN = "ziguard.CheckedAllocator: resize with wrong length";
const MSG_RESIZE_ALIGN =
    "ziguard.CheckedAllocator: resize with wrong alignment";

const LookupError = enum {
    unowned_pointer,
    double_free_or_invalid,
    wrong_length,
    wrong_alignment,
};
const AllocSpan = struct { offset: usize, new_end: usize };

// Private helper kept out of the public API and outside `refAllDecls`.
fn violation(comptime msg: []const u8) noreturn {
    const Helper = struct {
        noinline fn fail() noreturn {
            @branchHint(.cold);
            @setRuntimeSafety(false);
            lib.assert(false, msg);
            lib.assume(false);
            unreachable;
        }
    };
    Helper.fail();
}

fn failFree(err: LookupError) noreturn {
    switch (err) {
        .unowned_pointer => violation(MSG_FREE_UNOWNED),
        .double_free_or_invalid => violation(MSG_FREE_DOUBLE),
        .wrong_length => violation(MSG_FREE_LEN),
        .wrong_alignment => violation(MSG_FREE_ALIGN),
    }
}

fn failResize(err: LookupError) noreturn {
    switch (err) {
        .unowned_pointer => violation(MSG_RESIZE_UNOWNED),
        .double_free_or_invalid => violation(MSG_RESIZE_FREED),
        .wrong_length => violation(MSG_RESIZE_LEN),
        .wrong_alignment => violation(MSG_RESIZE_ALIGN),
    }
}

fn computePtrOffset(buffer: []const u8, ptr: [*]const u8) ?usize {
    const base = @intFromPtr(buffer.ptr);
    const addr = @intFromPtr(ptr);
    if (addr < base) return null;
    const offset = addr - base;
    return if (offset < buffer.len) offset else null;
}

fn computeAllocSpan(
    buf: []const u8,
    end: usize,
    len: usize,
    a: Alignment,
) ?AllocSpan {
    if (len == 0 or end > buf.len or len > buf.len - end) return null;
    const adj = std.mem.alignPointerOffset(
        buf.ptr + end,
        a.toByteUnits(),
    ) orelse return null;
    const off = std.math.add(usize, end, adj) catch return null;
    const new_end = std.math.add(usize, off, len) catch return null;
    if (new_end > buf.len) return null;
    return .{ .offset = off, .new_end = new_end };
}

/// Returns a `std.mem.Allocator` provider backed by a caller-owned `[]u8`
/// buffer that tracks up to `max_live` simultaneously live allocations.
///
/// Always pair initialization immediately with `defer ca.assertNoLeaks();` so
/// early OOM / error returns never bypass leak detection.
pub fn CheckedAllocator(comptime max_live: usize) type {
    if (max_live == 0 or max_live > MAX_LIVE_LIMIT) {
        @compileError("ziguard.CheckedAllocator: max_live must be in 1..64");
    }

    return struct {
        const Self = @This();
        const Slot = struct {
            live: bool = false,
            offset: usize = 0,
            len: usize = 0,
            alignment: Alignment = .@"1",
        };
        const LookupResult = union(enum) { ok: usize, err: LookupError };
        const AllocCoreResult = union(enum) {
            ptr: [*]u8,
            oom,
            max_live_exceeded,
        };

        buffer: []u8,
        options: Options = .{},
        slots: [max_live]Slot = @splat(.{}),
        end_index: usize = 0,
        live_count: usize = 0,
        live_bytes: usize = 0,
        alloc_attempts: usize = 0,

        /// Initializes a checked allocator over caller-owned `buffer`.
        pub fn init(buffer: []u8, options: Options) Self {
            return .{ .buffer = buffer, .options = options };
        }

        /// Returns a `std.mem.Allocator` interface backed by `self`.
        pub fn allocator(self: *Self) std.mem.Allocator {
            return .{
                .ptr = self,
                .vtable = &.{
                    .alloc = rawAlloc,
                    .resize = rawResize,
                    .remap = rawRemap,
                    .free = rawFree,
                },
            };
        }

        /// Fails verification if any live allocation remains on this path.
        /// Call via `defer ca.assertNoLeaks();` immediately after `init`.
        pub fn assertNoLeaks(self: *const Self) void {
            if (self.live_count != 0 or self.live_bytes != 0) {
                violation(MSG_LEAK);
            }
        }

        /// Returns the number of currently live allocations.
        pub fn liveCount(self: *const Self) usize {
            return self.live_count;
        }

        /// Returns the total byte length of all currently live allocations.
        pub fn liveBytes(self: *const Self) usize {
            return self.live_bytes;
        }

        fn lookupLiveSlot(
            self: *const Self,
            memory: []const u8,
            alignment: Alignment,
        ) LookupResult {
            const off = computePtrOffset(self.buffer, memory.ptr) orelse
                return .{ .err = .unowned_pointer };

            inline for (0..max_live) |i| {
                const s = self.slots[i];
                if (s.live and s.offset == off) {
                    if (s.len != memory.len) return .{ .err = .wrong_length };
                    if (s.alignment != alignment) {
                        return .{ .err = .wrong_alignment };
                    }
                    return .{ .ok = i };
                }
            }
            inline for (0..max_live) |i| {
                const s = self.slots[i];
                if (s.live and off > s.offset and off < s.offset + s.len) {
                    return .{ .err = .unowned_pointer };
                }
            }
            return if (off < self.end_index)
                .{ .err = .double_free_or_invalid }
            else
                .{ .err = .unowned_pointer };
        }

        fn tryAllocCore(self: *Self, len: usize, a: Alignment) AllocCoreResult {
            const span =
                computeAllocSpan(self.buffer, self.end_index, len, a) orelse
                return .oom;
            var free_slot: ?usize = null;
            inline for (0..max_live) |i| {
                if (free_slot == null and !self.slots[i].live) free_slot = i;
            }
            const idx = free_slot orelse return .max_live_exceeded;
            self.slots[idx] = .{
                .live = true,
                .offset = span.offset,
                .len = len,
                .alignment = a,
            };
            self.live_count += 1;
            self.live_bytes += len;
            self.end_index = span.new_end;
            return .{ .ptr = self.buffer.ptr + span.offset };
        }

        fn tryFreeCore(
            self: *Self,
            memory: []const u8,
            a: Alignment,
        ) ?LookupError {
            const idx = switch (self.lookupLiveSlot(memory, a)) {
                .ok => |i| i,
                .err => |e| return e,
            };
            self.slots[idx].live = false;
            self.live_count -= 1;
            self.live_bytes -= memory.len;
            return null;
        }

        fn applyValidatedResize(self: *Self, idx: usize, new_len: usize) bool {
            std.debug.assert(new_len > 0);
            const slot = &self.slots[idx];
            if (new_len <= slot.len) {
                self.live_bytes = self.live_bytes - slot.len + new_len;
                slot.len = new_len;
                return true;
            }
            if (slot.offset + slot.len == self.end_index) {
                const new_end = std.math.add(usize, slot.offset, new_len) catch
                    return false;
                if (new_end <= self.buffer.len) {
                    self.live_bytes = self.live_bytes - slot.len + new_len;
                    slot.len = new_len;
                    self.end_index = new_end;
                    return true;
                }
            }
            return false;
        }

        fn rawAlloc(
            ctx: *anyopaque,
            len: usize,
            a: Alignment,
            _: usize,
        ) ?[*]u8 {
            if (len == 0) violation(MSG_ALLOC_ZERO);
            const self: *Self = @ptrCast(@alignCast(ctx));
            const attempt = self.alloc_attempts;
            self.alloc_attempts +|= 1;
            switch (self.options.oom) {
                .capacity_only => {},
                .nondet => if (lib.any(bool)) return null,
                .fail_after => |limit| if (attempt >= limit) return null,
            }
            return switch (self.tryAllocCore(len, a)) {
                .ptr => |p| p,
                .oom => null,
                .max_live_exceeded => violation(MSG_MAX_LIVE),
            };
        }

        fn rawResize(
            ctx: *anyopaque,
            mem: []u8,
            a: Alignment,
            new_len: usize,
            _: usize,
        ) bool {
            const self: *Self = @ptrCast(@alignCast(ctx));
            const idx = switch (self.lookupLiveSlot(mem, a)) {
                .ok => |i| i,
                .err => |e| failResize(e),
            };
            if (new_len == 0) violation(MSG_RESIZE_ZERO);
            if (new_len > mem.len) {
                if (self.options.nondet_resize_fail and lib.any(bool)) {
                    return false;
                }
                switch (self.options.oom) {
                    .capacity_only => {},
                    .nondet => if (lib.any(bool)) return false,
                    .fail_after => |limit| {
                        if (self.alloc_attempts >= limit) return false;
                    },
                }
            }
            return self.applyValidatedResize(idx, new_len);
        }

        fn rawRemap(
            ctx: *anyopaque,
            mem: []u8,
            a: Alignment,
            new_len: usize,
            ra: usize,
        ) ?[*]u8 {
            return if (rawResize(ctx, mem, a, new_len, ra)) mem.ptr else null;
        }

        fn rawFree(ctx: *anyopaque, mem: []u8, a: Alignment, _: usize) void {
            const self: *Self = @ptrCast(@alignCast(ctx));
            if (self.tryFreeCore(mem, a)) |e| failFree(e);
        }
    };
}

test "computePtrOffset and computeAllocSpan cover bounds and overflow" {
    const eq = std.testing.expectEqual;
    var buf: [24]u8 align(8) = @splat(0);
    var foreign: [8]u8 = @splat(0);

    try eq(@as(?usize, 0), computePtrOffset(&buf, &buf));
    try eq(@as(?usize, 7), computePtrOffset(&buf, buf[7..].ptr));
    try eq(@as(?usize, 23), computePtrOffset(&buf, buf[23..].ptr));
    try eq(@as(?usize, null), computePtrOffset(&buf, buf[24..].ptr));
    try eq(@as(?usize, null), computePtrOffset(&buf, &foreign));

    const s1 = computeAllocSpan(&buf, 0, 1, .@"1").?;
    try eq(AllocSpan{ .offset = 0, .new_end = 1 }, s1);
    const s2 = computeAllocSpan(&buf, s1.new_end, 4, .@"4").?;
    try eq(AllocSpan{ .offset = 4, .new_end = 8 }, s2);
    const s3 = computeAllocSpan(&buf, s2.new_end, 16, .@"8").?;
    try eq(AllocSpan{ .offset = 8, .new_end = 24 }, s3);

    const no_span: ?AllocSpan = null;
    const max_sz = std.math.maxInt(usize);
    try eq(no_span, computeAllocSpan(&buf, 24, 1, .@"1"));
    try eq(no_span, computeAllocSpan(&buf, 0, 0, .@"1"));
    try eq(no_span, computeAllocSpan(&buf, 0, max_sz, .@"1"));
    try eq(no_span, computeAllocSpan(&buf, 8, 17, .@"1"));
    try eq(
        AllocSpan{ .offset = 7, .new_end = 15 },
        computeAllocSpan(buf[1..], 0, 8, .@"8").?,
    );
}

test "CheckedAllocator core tracks non-LIFO, OOM order, errors, and resize" {
    const eq = std.testing.expectEqual;
    const E = ?LookupError;
    var buf: [48]u8 align(8) = @splat(0);
    var foreign: [8]u8 = @splat(0);
    const CA = CheckedAllocator(3);
    var ca = CA.init(&buf, .{});

    const p0 = ca.tryAllocCore(8, .@"4").ptr[0..8];
    const p1 = ca.tryAllocCore(8, .@"4").ptr[0..8];
    const p2 = ca.tryAllocCore(8, .@"4").ptr[0..8];
    try eq(@as(usize, 3), ca.liveCount());
    try eq(@as(usize, 24), ca.liveBytes());

    // Capacity OOM takes precedence over max_live when all slots are full.
    const max_sz = std.math.maxInt(usize);
    try eq(CA.AllocCoreResult.oom, ca.tryAllocCore(32, .@"1"));
    try eq(CA.AllocCoreResult.oom, ca.tryAllocCore(max_sz, .@"1"));
    try eq(CA.AllocCoreResult.max_live_exceeded, ca.tryAllocCore(4, .@"1"));

    // Contract error checks leave live state intact.
    try eq(@as(E, .unowned_pointer), ca.tryFreeCore(&foreign, .@"4"));
    try eq(@as(E, .unowned_pointer), ca.tryFreeCore(buf[32..40], .@"4"));
    try eq(@as(E, .unowned_pointer), ca.tryFreeCore(p0[2..6], .@"4"));
    try eq(@as(E, .wrong_length), ca.tryFreeCore(p0[0..4], .@"4"));
    try eq(@as(E, .wrong_alignment), ca.tryFreeCore(p0, .@"8"));
    try eq(@as(usize, 3), ca.liveCount());

    // Non-LIFO free + slot reuse + ABA double-free detection.
    try eq(@as(E, null), ca.tryFreeCore(p1, .@"4"));
    try eq(@as(usize, 2), ca.liveCount());
    const p3 = ca.tryAllocCore(8, .@"4").ptr[0..8];
    try eq(@as(E, .double_free_or_invalid), ca.tryFreeCore(p1, .@"4"));

    // Non-tail grow fails; tail grow succeeds; overflow fails; shrink ABA-free.
    const idx0 = ca.lookupLiveSlot(p0, .@"4").ok;
    const idx3 = ca.lookupLiveSlot(p3, .@"4").ok;
    try std.testing.expect(!ca.applyValidatedResize(idx0, 12));
    try std.testing.expect(ca.applyValidatedResize(idx3, 12));
    try eq(@as(usize, 28), ca.liveBytes());
    try std.testing.expect(!ca.applyValidatedResize(idx3, max_sz));

    const end_before = ca.end_index;
    try std.testing.expect(ca.applyValidatedResize(idx3, 4));
    try eq(end_before, ca.end_index);
    try eq(@as(usize, 20), ca.liveBytes());
    try eq(@as(E, .wrong_length), ca.tryFreeCore(p3[0..0], .@"4"));
    try eq(@as(E, null), ca.tryFreeCore(p3[0..4], .@"4"));
    try eq(@as(E, null), ca.tryFreeCore(p2, .@"4"));
    try eq(@as(E, null), ca.tryFreeCore(p0, .@"4"));
    try eq(@as(usize, 0), ca.liveCount());
    try eq(@as(usize, 0), ca.liveBytes());
}

test {
    std.testing.refAllDecls(@This());
}
