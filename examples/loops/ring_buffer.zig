//! Example: bounded fixed-capacity ring buffer proving `--unwind` discipline.
//!
//! Demonstrates FIFO push/pop wraparound invariants and a bounded drain loop.
//! With `--unwind 3`, CBMC fails loudly on `unwinding assertion loop` because
//! the drain loop can execute up to `RING_CAPACITY` (8) iterations. With
//! `--unwind 10`, verification passes with 100% `ziguard.cover` reachability.

const ziguard = @import("ziguard");

pub const panic = ziguard.panic;

pub const RING_CAPACITY: usize = 8;

pub const RingBuffer = struct {
    buf: [RING_CAPACITY]u8 = @splat(0),
    head: usize = 0,
    count: usize = 0,

    pub fn push(self: *RingBuffer, value: u8) bool {
        if (self.count == RING_CAPACITY) return false;
        const tail = (self.head + self.count) % RING_CAPACITY;
        self.buf[tail] = value;
        self.count += 1;
        return true;
    }

    pub fn pop(self: *RingBuffer) ?u8 {
        if (self.count == 0) return null;
        const val = self.buf[self.head];
        self.head = (self.head + 1) % RING_CAPACITY;
        self.count -= 1;
        return val;
    }

    pub fn drainSum(self: *RingBuffer) struct { sum: u32, drained: usize } {
        var sum: u32 = 0;
        var drained: usize = 0;
        while (self.pop()) |byte| {
            sum += byte;
            drained += 1;
        }
        return .{ .sum = sum, .drained = drained };
    }
};

pub export fn proof_ring_buffer() void {
    var rb: RingBuffer = .{
        .buf = ziguard.any([RING_CAPACITY]u8),
        .head = ziguard.any(usize),
        .count = ziguard.any(usize),
    };
    ziguard.assume(rb.head < RING_CAPACITY);
    ziguard.assume(rb.count <= RING_CAPACITY);

    const extra = ziguard.any(u8);
    const before_count = rb.count;
    const pushed = rb.push(extra);

    if (before_count == RING_CAPACITY) {
        ziguard.assert(!pushed, "full ring buffer rejects push");
        ziguard.assert(rb.count == RING_CAPACITY, "full count unchanged");
    } else {
        ziguard.assert(pushed, "non-full ring buffer accepts push");
        ziguard.assert(rb.count == before_count + 1, "push increments count");
    }

    const expected_drain = rb.count;
    const stats = rb.drainSum();
    ziguard.assert(stats.drained == expected_drain, "drain pops every element");
    ziguard.assert(rb.count == 0, "ring buffer is empty after drain");
    ziguard.assert(rb.head < RING_CAPACITY, "head remains modulo capacity");
    ziguard.assert(
        stats.sum <= @as(u32, @intCast(expected_drain)) * 255,
        "sum stays within exact byte upper bound",
    );

    ziguard.cover(before_count == 0 and pushed);
    ziguard.cover(before_count > 0 and before_count < RING_CAPACITY and pushed);
    ziguard.cover(!pushed);
    ziguard.cover(rb.head == 0 and stats.drained > 0);
}
