//! Bundled toolchain asset and Zig library directory resolution.
//!
//! Resolves `shim/cbmc.h` and `src/lib.zig` strictly relative to the `ziguard`
//! executable's install layout so untrusted files in the current working
//! directory or shared parent directories can never shadow them.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const args_mod = @import("../args.zig");
const c_scan = @import("c_scan.zig");
const proc = @import("process.zig");

const TOOL_ENV_TIMEOUT_SECS: u32 = 30;
// Upper bound matching POSIX PATH_MAX for `executableDirPath` lookup.
const EXE_DIR_BUF_SIZE: usize = std.Io.Dir.max_path_bytes;

pub const ResolvedPaths = struct {
    zig_lib: []u8,
    shim_path: []u8,
    ziguard_lib: []u8,

    pub fn deinit(self: *ResolvedPaths, gpa: Allocator) void {
        gpa.free(self.zig_lib);
        gpa.free(self.shim_path);
        gpa.free(self.ziguard_lib);
    }
};

pub const ResolvePathsOutcome = union(enum) {
    ok: ResolvedPaths,
    err: []u8,
};

pub fn resolveToolPaths(
    gpa: Allocator,
    io: Io,
    cfg: *const args_mod.ParsedArgs,
    child_env: ?*const std.process.Environ.Map,
) !ResolvePathsOutcome {
    const zig_lib = if (cfg.zig_lib) |p|
        try gpa.dupe(u8, p)
    else switch (try discoverZigLibDir(gpa, io, child_env)) {
        .ok => |dir| dir,
        .err => |msg| return .{ .err = msg },
    };
    errdefer gpa.free(zig_lib);

    const shim_path = if (cfg.shim_path) |p|
        try gpa.dupe(u8, p)
    else
        findBundledAsset(gpa, io, "shim/cbmc.h") catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            gpa.free(zig_lib);
            return .{ .err = try gpa.dupe(
                u8,
                "bundled shim 'shim/cbmc.h' not found near ziguard binary " ++
                    "(reinstall or pass --shim <path>)",
            ) };
        };
    errdefer gpa.free(shim_path);

    const ziguard_lib = if (cfg.ziguard_lib) |p|
        try gpa.dupe(u8, p)
    else
        findBundledAsset(gpa, io, "src/lib.zig") catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            gpa.free(shim_path);
            gpa.free(zig_lib);
            return .{ .err = try gpa.dupe(
                u8,
                "bundled library 'src/lib.zig' not found near ziguard " ++
                    "binary (reinstall or pass --ziguard-lib <path>)",
            ) };
        };
    errdefer gpa.free(ziguard_lib);

    return .{ .ok = .{
        .zig_lib = zig_lib,
        .shim_path = shim_path,
        .ziguard_lib = ziguard_lib,
    } };
}

const ZigLibOutcome = union(enum) {
    ok: []u8,
    err: []u8,
};

fn discoverZigLibDir(
    gpa: Allocator,
    io: Io,
    child_env: ?*const std.process.Environ.Map,
) !ZigLibOutcome {
    const res = proc.runTool(
        gpa,
        io,
        &.{ "zig", "env" },
        TOOL_ENV_TIMEOUT_SECS,
        child_env,
    ) catch |err| {
        return .{ .err = try proc.formatToolSpawnError(
            gpa,
            "zig",
            "install Zig >= 0.17.0",
            err,
        ) };
    };
    defer gpa.free(res.stdout);
    defer gpa.free(res.stderr);
    if (!proc.termExitedZero(res.term)) {
        const detail = proc.pickDiagSnippet(res.stderr, res.stdout);
        return .{ .err = try gpa.print("zig env failed: {s}", .{detail}) };
    }
    const found = c_scan.parseZigEnvLibDir(res.stdout) orelse {
        return .{ .err = try gpa.dupe(
            u8,
            "failed to locate .lib_dir from 'zig env' (pass --zig-lib <dir>)",
        ) };
    };
    return .{ .ok = try gpa.dupe(u8, found) };
}

/// Checks installed `../share/ziguard/` before build-tree fallbacks.
fn findBundledAsset(gpa: Allocator, io: Io, rel: []const u8) ![]u8 {
    var exe_buf: [EXE_DIR_BUF_SIZE]u8 = undefined;
    const exe_len = std.process.executableDirPath(io, &exe_buf) catch
        return error.BundledAssetNotFound;
    if (exe_len == 0) return error.BundledAssetNotFound;
    const exe_dir = exe_buf[0..exe_len];

    const candidates = [_][]const []const u8{
        &.{ exe_dir, "..", "share", "ziguard", rel },
        &.{ exe_dir, "..", "..", rel },
        &.{ exe_dir, "..", "..", "..", rel },
    };
    for (candidates) |parts| {
        const joined = try std.fs.path.join(gpa, parts);
        if (fileExists(io, joined)) return joined;
        gpa.free(joined);
    }
    return error.BundledAssetNotFound;
}

fn fileExists(io: Io, path: []const u8) bool {
    _ = Io.Dir.cwd().statFile(io, path, .{}) catch return false;
    return true;
}

test {
    std.testing.refAllDecls(@This());
}
