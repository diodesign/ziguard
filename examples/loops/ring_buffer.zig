//! Example: bounded fixed-capacity ring buffer proving `--unwind` discipline.
//!
//! Demonstrates FIFO push/pop wraparound invariants and a bounded drain loop.
//! With `--unwind 3`, CBMC fails loudly on `unwinding assertion loop` because
//! the drain loop can execute up to `RING_CAPACITY` (8) iterations. With
//! `--unwind 10`, verification passes with 100% `zkani.cover` reachability.

const zkani = @import("zkani");

pub const panic = zkani.panic;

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
        .buf = zkani.any([RING_CAPACITY]u8),
        .head = zkani.any(usize),
        .count = zkani.any(usize),
    };
    zkani.assume(rb.head < RING_CAPACITY);
    zkani.assume(rb.count <= RING_CAPACITY);

    const extra = zkani.any(u8);
    const before_count = rb.count;
    const pushed = rb.push(extra);

    if (before_count == RING_CAPACITY) {
        zkani.assert(!pushed, "full ring buffer rejects push");
        zkani.assert(rb.count == RING_CAPACITY, "full count unchanged");
    } else {
        zkani.assert(pushed, "non-full ring buffer accepts push");
        zkani.assert(rb.count == before_count + 1, "push increments count");
    }

    const expected_drain = rb.count;
    const stats = rb.drainSum();
    zkani.assert(stats.drained == expected_drain, "drain pops every element");
    zkani.assert(rb.count == 0, "ring buffer is empty after drain");
    zkani.assert(rb.head < RING_CAPACITY, "head remains modulo capacity");
    zkani.assert(
        stats.sum <= @as(u32, @intCast(expected_drain)) * 255,
        "sum stays within exact byte upper bound",
    );

    zkani.cover(before_count == 0 and pushed);
    zkani.cover(before_count > 0 and before_count < RING_CAPACITY and pushed);
    zkani.cover(!pushed);
    zkani.cover(rb.head == 0 and stats.drained > 0);
}
