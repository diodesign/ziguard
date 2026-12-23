//! Target layout resolution and Zig/goto-cc/CBMC ABI matching.
//!
//! Resolves the active Zig compilation target (explicit `--target` or native
//! host), classifies its C data model (LP64 / LLP64 / ILP32) and byte order,
//! verifies compatibility with the host `goto-cc` C preprocessor, and provides
//! explicit layout flags for `zig build-obj -ofmt=c`, `goto-cc`, and `cbmc` so
//! pointer width, `usize`, padding, and `zig.h` endianness never diverge.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const DataModel = enum {
    lp64,
    llp64,
    ilp32,

    pub fn ptrBits(self: DataModel) u16 {
        return switch (self) {
            .lp64, .llp64 => 64,
            .ilp32 => 32,
        };
    }

    pub fn longBits(self: DataModel) u16 {
        return switch (self) {
            .lp64 => 64,
            .llp64, .ilp32 => 32,
        };
    }

    pub fn widthFlag(self: DataModel) []const u8 {
        return switch (self) {
            .lp64, .llp64 => "--64",
            .ilp32 => "--32",
        };
    }

    pub fn cbmcModelFlag(self: DataModel) []const u8 {
        return switch (self) {
            .lp64 => "--LP64",
            .llp64 => "--LLP64",
            .ilp32 => "--ILP32",
        };
    }

    pub fn label(self: DataModel) []const u8 {
        return switch (self) {
            .lp64 => "LP64",
            .llp64 => "LLP64",
            .ilp32 => "ILP32",
        };
    }

    pub fn gotoCcMacroPtrBits(self: DataModel) []const u8 {
        return switch (self) {
            .lp64, .llp64 => "-DZIGUARD_EXPECT_PTR_BITS=64",
            .ilp32 => "-DZIGUARD_EXPECT_PTR_BITS=32",
        };
    }

    pub fn gotoCcMacroLongBits(self: DataModel) []const u8 {
        return switch (self) {
            .lp64 => "-DZIGUARD_EXPECT_LONG_BITS=64",
            .llp64, .ilp32 => "-DZIGUARD_EXPECT_LONG_BITS=32",
        };
    }
};

pub const Endian = enum {
    little,
    big,

    pub fn flag(self: Endian) []const u8 {
        return switch (self) {
            .little => "--little-endian",
            .big => "--big-endian",
        };
    }

    pub fn gotoCcMacroBigEndian(self: Endian) []const u8 {
        return switch (self) {
            .little => "-DZIGUARD_EXPECT_BIG_ENDIAN=0",
            .big => "-DZIGUARD_EXPECT_BIG_ENDIAN=1",
        };
    }

    pub fn label(self: Endian) []const u8 {
        return switch (self) {
            .little => "little-endian",
            .big => "big-endian",
        };
    }
};

pub const TargetLayout = struct {
    data_model: DataModel,
    endian: Endian,
};

pub const LayoutMismatch = enum {
    ok,
    ptr_width_mismatch,
    data_model_mismatch,
    endian_mismatch,
};

pub const ResolvedTarget = struct {
    zig_triple: []u8,
    layout: TargetLayout,

    pub fn deinit(self: *ResolvedTarget, gpa: Allocator) void {
        gpa.free(self.zig_triple);
    }
};

pub const ResolveOutcome = union(enum) {
    ok: ResolvedTarget,
    err: []u8,
};

/// Pure C data-model and endianness classifier shared with self-verification
/// proofs (`proofs/verdict.zig`).
pub fn classifyLayout(
    ptr_bits: u16,
    long_bits: u16,
    int_bits: u16,
    is_big_endian: bool,
) ?TargetLayout {
    if (int_bits != 32) return null;
    const model: DataModel = if (ptr_bits == 64 and long_bits == 64)
        .lp64
    else if (ptr_bits == 64 and long_bits == 32)
        .llp64
    else if (ptr_bits == 32 and long_bits == 32)
        .ilp32
    else
        return null;
    return .{
        .data_model = model,
        .endian = if (is_big_endian) .big else .little,
    };
}

/// Checks whether a requested Zig target layout matches the host C
/// preprocessor / `goto-cc` layout. Because `goto-cc` preprocesses `zig.h`
/// and `<stdint.h>` with the host C compiler, pointer width, C `long` width,
/// and byte order must match exactly to prevent silent layout or endianness
/// divergence.
pub fn checkHostCompat(
    requested: TargetLayout,
    host: TargetLayout,
) LayoutMismatch {
    if (requested.data_model.ptrBits() != host.data_model.ptrBits()) {
        return .ptr_width_mismatch;
    }
    if (requested.data_model != host.data_model) {
        return .data_model_mismatch;
    }
    if (requested.endian != host.endian) {
        return .endian_mismatch;
    }
    return .ok;
}

pub fn layoutFromStdTarget(t: *const std.Target) ?TargetLayout {
    const long_bits = t.cTypeBitSize(.long) orelse return null;
    const int_bits = t.cTypeBitSize(.int) orelse return null;
    return classifyLayout(
        t.ptrBitWidth(),
        long_bits,
        int_bits,
        t.cpu.arch.endian() == .big,
    );
}

pub fn resolveTarget(
    gpa: Allocator,
    io: Io,
    requested_triple: ?[]const u8,
) !ResolveOutcome {
    const host_layout = layoutFromStdTarget(&builtin.target) orelse {
        const msg = try gpa.dupe(
            u8,
            "unsupported host target layout for CBMC verification",
        );
        return .{ .err = msg };
    };

    const raw_triple = requested_triple orelse {
        const explicit_host = try gpa.print("{s}-{s}-{s}", .{
            @tagName(builtin.target.cpu.arch),
            @tagName(builtin.target.os.tag),
            @tagName(builtin.target.abi),
        });
        return .{ .ok = .{
            .zig_triple = explicit_host,
            .layout = host_layout,
        } };
    };

    const query = std.Target.Query.parse(.{
        .arch_os_abi = raw_triple,
    }) catch |err| {
        const msg = try gpa.print(
            "invalid --target '{s}': {s}",
            .{ raw_triple, @errorName(err) },
        );
        return .{ .err = msg };
    };

    const resolved = std.zig.system.resolveTargetQuery(io, query) catch |err| {
        const msg = try gpa.print(
            "failed to resolve --target '{s}': {s}",
            .{ raw_triple, @errorName(err) },
        );
        return .{ .err = msg };
    };

    const req_layout = layoutFromStdTarget(&resolved) orelse {
        const msg = try gpa.print(
            "unsupported --target '{s}' layout for CBMC " ++
                "(only 64-bit LP64/LLP64 and 32-bit ILP32 are supported)",
            .{raw_triple},
        );
        return .{ .err = msg };
    };

    if (checkHostCompat(req_layout, host_layout) != .ok) {
        const msg = try gpa.print(
            "target '{s}' layout ({d}-bit {s} {s}) does not match host " ++
                "goto-cc C preprocessor layout ({d}-bit {s} {s}); cross-ABI " ++
                "or cross-endianness verification cannot run soundly",
            .{
                raw_triple,
                req_layout.data_model.ptrBits(),
                req_layout.data_model.label(),
                req_layout.endian.label(),
                host_layout.data_model.ptrBits(),
                host_layout.data_model.label(),
                host_layout.endian.label(),
            },
        );
        return .{ .err = msg };
    }

    const dup_triple = try gpa.dupe(u8, raw_triple);
    return .{ .ok = .{
        .zig_triple = dup_triple,
        .layout = req_layout,
    } };
}

test "classifyLayout and checkHostCompat detect width, model, and endianness" {
    const lp64_le = classifyLayout(64, 64, 32, false).?;
    const lp64_be = classifyLayout(64, 64, 32, true).?;
    const llp64_le = classifyLayout(64, 32, 32, false).?;
    const ilp32_le = classifyLayout(32, 32, 32, false).?;

    try std.testing.expectEqual(DataModel.lp64, lp64_le.data_model);
    try std.testing.expectEqualStrings("--64", lp64_le.data_model.widthFlag());
    try std.testing.expectEqualStrings(
        "--LP64",
        lp64_le.data_model.cbmcModelFlag(),
    );
    try std.testing.expectEqualStrings(
        "--little-endian",
        lp64_le.endian.flag(),
    );
    try std.testing.expectEqual(
        LayoutMismatch.ok,
        checkHostCompat(lp64_le, lp64_le),
    );
    try std.testing.expectEqual(
        LayoutMismatch.endian_mismatch,
        checkHostCompat(lp64_be, lp64_le),
    );
    try std.testing.expectEqual(
        LayoutMismatch.data_model_mismatch,
        checkHostCompat(llp64_le, lp64_le),
    );
    try std.testing.expectEqual(
        LayoutMismatch.ptr_width_mismatch,
        checkHostCompat(ilp32_le, lp64_le),
    );
    try std.testing.expect(classifyLayout(16, 32, 16, false) == null);
    try std.testing.expect(classifyLayout(64, 64, 64, false) == null);
}

test "resolveTarget accepts host layout and rejects incompatible targets" {
    var safe = std.heap.SafeAllocator.init(std.heap.page_allocator, .{});
    {
        const gpa = safe.allocator();
        const io = std.testing.io;

        var host_res = try resolveTarget(gpa, io, null);
        switch (host_res) {
            .ok => |*ok| {
                defer ok.deinit(gpa);
                try std.testing.expect(ok.zig_triple.len > 0);
            },
            .err => |msg| {
                gpa.free(msg);
                return error.TestUnexpectedResult;
            },
        }

        const bad_res = try resolveTarget(gpa, io, "not-a-real-target");
        switch (bad_res) {
            .ok => |ok| {
                var owned = ok;
                owned.deinit(gpa);
                return error.TestUnexpectedResult;
            },
            .err => |msg| {
                defer gpa.free(msg);
                try std.testing.expect(
                    std.mem.indexOf(u8, msg, "invalid --target") != null,
                );
            },
        }

        // Cross-endianness target must always fail on a little-endian host
        // (and vice versa on a big-endian host).
        const cross_endian = if (builtin.target.cpu.arch.endian() == .little)
            "powerpc64-freestanding"
        else
            "riscv64-freestanding";
        const ce_res = try resolveTarget(gpa, io, cross_endian);
        switch (ce_res) {
            .ok => |ok| {
                var owned = ok;
                owned.deinit(gpa);
                return error.TestUnexpectedResult;
            },
            .err => |msg| {
                defer gpa.free(msg);
                try std.testing.expect(
                    std.mem.indexOf(u8, msg, "does not match host") != null,
                );
            },
        }
    }
    try std.testing.expectEqual(@as(usize, 0), safe.deinit());
}

test {
    std.testing.refAllDecls(@This());
}
