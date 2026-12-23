//! Runnable Zig 0.17.0 CLI demo showcasing `range_alloc`.

const std = @import("std");
const Io = std.Io;
const range_alloc = @import("range_alloc");

// Buffered stdout streaming chunk size for demo output.
const IO_STREAM_BUF_SIZE: usize = 1024;
const DEMO_PAGE_SIZE: u64 = 0x1000;

pub fn main(init: std.process.Init) !void {
    const aligned = range_alloc.alignUp(0x1234, DEMO_PAGE_SIZE).?;
    const region: range_alloc.Range = .{ .base = aligned, .len = 0x4000 };
    const split = range_alloc.splitAt(region, DEMO_PAGE_SIZE).?;

    var buf: [IO_STREAM_BUF_SIZE]u8 = undefined;
    var writer: Io.File.Writer = .init(.stdout(), init.io, &buf);
    try writer.interface.print(
        "aligned=0x{x} head=[0x{x}, 0x{x}) tail=[0x{x}, 0x{x}) overlap={}\n",
        .{
            aligned,
            split.head.base,
            split.head.end().?,
            split.tail.base,
            split.tail.end().?,
            range_alloc.overlaps(split.head, split.tail),
        },
    );
    try writer.interface.flush();
}
