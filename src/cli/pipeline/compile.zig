//! Zig `-ofmt=c` and `goto-cc` compilation stage for the ziguard pipeline.
//!
//! Resolves bundled toolchain assets relative to the `ziguard` binary (never
//! letting untrusted CWD files shadow the shim or library), wires inter-module
//! `--dep` graphs, detects hosted panic bloat, and lowers C to `.goto`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const args_mod = @import("../args.zig");
const source_map = @import("../source_map.zig");
const proc = @import("process.zig");
pub const c_scan = @import("c_scan.zig");
pub const target_mod = @import("target.zig");

pub const MAX_SAFE_STEM_LEN = c_scan.MAX_SAFE_STEM_LEN;
pub const parseZigEnvLibDir = c_scan.parseZigEnvLibDir;
pub const sanitizeStemInto = c_scan.sanitizeStemInto;
pub const sanitizeStem = c_scan.sanitizeStem;
pub const detectBloatSymbol = c_scan.detectBloatSymbol;

const MAX_GENERATED_C_BYTES: usize = 64 * 1024 * 1024;
const TOOL_ENV_TIMEOUT_SECS: u32 = 30;
const COMPILE_TIMEOUT_SECS: u32 = 120;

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

pub const CompiledUnit = struct {
    c_path: []u8,
    goto_path: []u8,
    c_text: []u8,
    layout: target_mod.TargetLayout,
    src_index: source_map.SourceIndex,

    pub fn deinit(self: *CompiledUnit, gpa: Allocator) void {
        gpa.free(self.c_path);
        gpa.free(self.goto_path);
        gpa.free(self.c_text);
        self.src_index.deinit(gpa);
    }
};

pub const CompileErrorKind = enum {
    compile_error,
    bloat_error,
    tool_error,
};

pub const CompileErr = struct {
    kind: CompileErrorKind,
    message: []u8,
};

pub const CompileOutcome = union(enum) {
    ok: CompiledUnit,
    err: CompileErr,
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

pub fn compileFileUnit(
    gpa: Allocator,
    io: Io,
    cfg: *const args_mod.ParsedArgs,
    paths: *const ResolvedPaths,
    resolved_target: *const target_mod.ResolvedTarget,
    child_env: *const std.process.Environ.Map,
    tmp_dir: []const u8,
    cache_dir: []const u8,
    zig_file: []const u8,
    file_index: usize,
) !CompileOutcome {
    const safe_stem = try sanitizeStem(gpa, zig_file);
    defer gpa.free(safe_stem);

    const c_name = try gpa.print("f{d}_{s}.c", .{ file_index, safe_stem });
    defer gpa.free(c_name);
    const goto_name = try gpa.print(
        "f{d}_{s}.goto",
        .{ file_index, safe_stem },
    );
    defer gpa.free(goto_name);

    const c_path = try std.fs.path.join(gpa, &.{ tmp_dir, c_name });
    errdefer gpa.free(c_path);
    const goto_path = try std.fs.path.join(gpa, &.{ tmp_dir, goto_name });
    errdefer gpa.free(goto_path);

    if (try runZigBuildC(
        gpa,
        io,
        cfg,
        paths,
        child_env,
        cache_dir,
        resolved_target.zig_triple,
        zig_file,
        c_path,
    )) |cerr| {
        gpa.free(c_path);
        gpa.free(goto_path);
        return .{ .err = cerr };
    }

    const c_text = Io.Dir.cwd().readFileAlloc(
        io,
        c_path,
        gpa,
        .limited(MAX_GENERATED_C_BYTES),
    ) catch |err| {
        const msg = try gpa.print(
            "failed to read emitted C: {s}",
            .{@errorName(err)},
        );
        gpa.free(c_path);
        gpa.free(goto_path);
        return .{ .err = .{ .kind = .compile_error, .message = msg } };
    };
    errdefer gpa.free(c_text);

    if (detectBloatSymbol(c_text)) |sym| {
        const msg = try gpa.print(
            "emitted C contains hosted panic bloat ('{s}'); add " ++
                "'pub const panic = ziguard.panic;' to {s}",
            .{ sym, zig_file },
        );
        gpa.free(c_path);
        gpa.free(goto_path);
        gpa.free(c_text);
        return .{ .err = .{ .kind = .bloat_error, .message = msg } };
    }

    if (try runGotoCc(
        gpa,
        io,
        paths,
        child_env,
        resolved_target.layout,
        c_path,
        goto_path,
    )) |cerr| {
        gpa.free(c_path);
        gpa.free(goto_path);
        gpa.free(c_text);
        return .{ .err = cerr };
    }

    var src_index: source_map.SourceIndex = .{};
    errdefer src_index.deinit(gpa);
    src_index.addFile(gpa, io, null, true, zig_file) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        const msg = try gpa.print(
            "failed to index root source '{s}': {s}",
            .{ zig_file, @errorName(err) },
        );
        src_index.deinit(gpa);
        gpa.free(c_path);
        gpa.free(goto_path);
        gpa.free(c_text);
        return .{ .err = .{ .kind = .compile_error, .message = msg } };
    };
    for (cfg.deps.items) |dep| {
        src_index.addFile(gpa, io, dep.name, false, dep.path) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            const msg = try gpa.print(
                "failed to index --dep '{s}={s}': {s}",
                .{ dep.name, dep.path, @errorName(err) },
            );
            src_index.deinit(gpa);
            gpa.free(c_path);
            gpa.free(goto_path);
            gpa.free(c_text);
            return .{ .err = .{ .kind = .compile_error, .message = msg } };
        };
    }

    return .{ .ok = .{
        .c_path = c_path,
        .goto_path = goto_path,
        .c_text = c_text,
        .layout = resolved_target.layout,
        .src_index = src_index,
    } };
}

fn appendOwnedFormatted(
    gpa: Allocator,
    owned: *std.ArrayList([]u8),
    argv: *std.ArrayList([]const u8),
    comptime fmt: []const u8,
    values: anytype,
) !void {
    try owned.ensureUnusedCapacity(gpa, 1);
    try argv.ensureUnusedCapacity(gpa, 1);
    const formatted = try gpa.print(fmt, values);
    owned.appendAssumeCapacity(formatted);
    argv.appendAssumeCapacity(formatted);
}

fn runZigBuildC(
    gpa: Allocator,
    io: Io,
    cfg: *const args_mod.ParsedArgs,
    paths: *const ResolvedPaths,
    child_env: *const std.process.Environ.Map,
    cache_dir: []const u8,
    zig_triple: []const u8,
    zig_file: []const u8,
    c_path: []const u8,
) !?CompileErr {
    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(gpa);
    var owned: std.ArrayList([]u8) = .empty;
    defer {
        for (owned.items) |s| gpa.free(s);
        owned.deinit(gpa);
    }

    try argv.appendSlice(gpa, &.{
        "zig",
        "build-obj",
        "-ofmt=c",
        "-target",
        zig_triple,
        "--cache-dir",
        cache_dir,
        cfg.optimize.zigFlag(),
    });

    // Root module imports `ziguard` and every `--dep` module.
    try argv.appendSlice(gpa, &.{ "--dep", "ziguard" });
    for (cfg.deps.items) |dep| {
        try argv.appendSlice(gpa, &.{ "--dep", dep.name });
    }
    try appendOwnedFormatted(gpa, &owned, &argv, "-Mroot={s}", .{zig_file});
    try appendOwnedFormatted(
        gpa,
        &owned,
        &argv,
        "-Mziguard={s}",
        .{paths.ziguard_lib},
    );

    // Each `--dep` module can also import `ziguard` and sibling `--dep` modules
    // so diamond and multi-layer module graphs compile cleanly.
    for (cfg.deps.items, 0..) |dep, idx| {
        try argv.appendSlice(gpa, &.{ "--dep", "ziguard" });
        for (cfg.deps.items, 0..) |other, other_idx| {
            if (other_idx == idx) continue;
            try argv.appendSlice(gpa, &.{ "--dep", other.name });
        }
        try appendOwnedFormatted(
            gpa,
            &owned,
            &argv,
            "-M{s}={s}",
            .{ dep.name, dep.path },
        );
    }

    try appendOwnedFormatted(gpa, &owned, &argv, "-femit-bin={s}", .{c_path});

    const run_res = proc.runTool(
        gpa,
        io,
        argv.items,
        COMPILE_TIMEOUT_SECS,
        child_env,
    ) catch |err| {
        const msg = try proc.formatToolSpawnError(
            gpa,
            "zig",
            "install Zig >= 0.17.0",
            err,
        );
        return .{ .kind = .tool_error, .message = msg };
    };
    defer gpa.free(run_res.stdout);
    defer gpa.free(run_res.stderr);

    if (!proc.termExitedZero(run_res.term)) {
        const detail = proc.pickDiagSnippet(run_res.stderr, run_res.stdout);
        return .{
            .kind = .compile_error,
            .message = try gpa.print("zig build-obj failed: {s}", .{detail}),
        };
    }
    return null;
}

fn runGotoCc(
    gpa: Allocator,
    io: Io,
    paths: *const ResolvedPaths,
    child_env: *const std.process.Environ.Map,
    layout: target_mod.TargetLayout,
    c_path: []const u8,
    goto_path: []const u8,
) !?CompileErr {
    const inc_flag = try gpa.print("-I{s}", .{paths.zig_lib});
    defer gpa.free(inc_flag);

    const argv = [_][]const u8{
        "goto-cc",
        "-Wall",
        "-Wextra",
        layout.data_model.widthFlag(),
        layout.endian.flag(),
        layout.data_model.gotoCcMacroPtrBits(),
        layout.data_model.gotoCcMacroLongBits(),
        layout.endian.gotoCcMacroBigEndian(),
        inc_flag,
        "-include",
        paths.shim_path,
        c_path,
        "-o",
        goto_path,
    };

    const run_res = proc.runTool(
        gpa,
        io,
        &argv,
        COMPILE_TIMEOUT_SECS,
        child_env,
    ) catch |err| {
        const msg = try proc.formatToolSpawnError(
            gpa,
            "goto-cc",
            "install CBMC >= 6.8.0",
            err,
        );
        return .{ .kind = .tool_error, .message = msg };
    };
    defer gpa.free(run_res.stdout);
    defer gpa.free(run_res.stderr);

    if (!proc.termExitedZero(run_res.term)) {
        const detail = proc.pickDiagSnippet(run_res.stderr, run_res.stdout);
        return .{
            .kind = .compile_error,
            .message = try gpa.print("goto-cc failed: {s}", .{detail}),
        };
    }
    return null;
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
    const found = parseZigEnvLibDir(res.stdout) orelse {
        return .{ .err = try gpa.dupe(
            u8,
            "failed to locate .lib_dir from 'zig env' (pass --zig-lib <dir>)",
        ) };
    };
    return .{ .ok = try gpa.dupe(u8, found) };
}

/// Resolves bundled assets strictly from the `ziguard` executable's install
/// layout so untrusted files in the current working directory or shared parent
/// directories (such as `/tmp` or `$HOME` when installed under `/tmp/<name>`
/// or `~/.local`) can never shadow `shim/cbmc.h` or `src/lib.zig`.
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
    _ = @import("c_scan.zig");
    _ = @import("target.zig");
}
