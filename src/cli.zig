//! Minimal Batch 1 CLI stub for zkani.
//! Full proof discovery, compilation, and CBMC orchestration arrive in Batch 3.

const std = @import("std");
const Io = std.Io;

pub const version = "0.1.0-batch1";

pub fn main(init: std.process.Init) !void {
    var stdout_buffer: [1024]u8 = undefined;
    var stdout_writer: Io.File.Writer = .init(.stdout(), init.io, &stdout_buffer);
    const out = &stdout_writer.interface;

    try out.print(
        \\zkani {s} — formal verification for Zig via CBMC
        \\
        \\Status: Batch 1 feasibility spike (verification primitives & CBMC shim ready).
        \\The full `zkani` CLI driver (harness discovery, compilation, CBMC orchestration,
        \\and counterexample reporting) will be implemented in Batch 3.
        \\
    , .{version});
    try out.flush();
}

test "cli version string is non-empty" {
    try std.testing.expect(version.len > 0);
}
