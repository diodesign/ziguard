//! Zig `-ofmt=c` and `goto-cc` compilation stage for the zkani pipeline.
//!
//! Resolves bundled toolchain assets relative to the `zkani` executable (never
//! letting untrusted CWD files shadow the shim or library), wires inter-module
//! `--dep` graphs, detects hosted panic bloat, and lowers C to `.goto`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const args_mod = @import("../args.zig");
const source_map = @import("../source_map.zig");
const proc = @import("process.zig");

const MAX_GENERATED_C_BYTES: usize = 64 * 1024 * 1024;
const TOOL_ENV_TIMEOUT_SECS: u32 = 30;
const COMPILE_TIMEOUT_SECS: u32 = 120;
const MAX_SAFE_STEM_LEN: usize = 64;

// Upper bound matching POSIX PATH_MAX for `executableDirPath` lookup.
const EXE_DIR_BUF_SIZE: usize = std.Io.Dir.max_path_bytes;

// Zig C-backend generated declarations emitted only when hosted `defaultPanic`
// / `Io.Threaded` / DWARF unwinding is pulled in instead of `zkani.panic`.
const FORBIDDEN_BLOAT_MARKERS = [_][]const u8{
    "debug_defaultPanic__",
    "/* debug.defaultPanic",
    "struct Io_Threaded_",
    "struct Dwarf_",
    "debug_Dwarf_",
};

pub const ResolvedPaths = struct {
    zig_lib: []u8,
    shim_path: []u8,
    zkani_lib: []u8,

    pub fn deinit(self: *ResolvedPaths, gpa: Allocator) void {
        gpa.free(self.zig_lib);
        gpa.free(self.shim_path);
        gpa.free(self.zkani_lib);
    }
};

pub const CompiledUnit = struct {
    c_path: []u8,
    goto_path: []u8,
    c_text: []u8,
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
};

pub const CompileOutcome = union(enum) {
    ok: CompiledUnit,
    err: struct { kind: CompileErrorKind, message: []u8 },
};

pub fn resolveToolPaths(
    gpa: Allocator,
    io: Io,
    cfg: *const args_mod.ParsedArgs,
) !ResolvedPaths {
    const zig_lib = if (cfg.zig_lib) |p|
        try gpa.dupe(u8, p)
    else
        try discoverZigLibDir(gpa, io);
    errdefer gpa.free(zig_lib);

    const shim_path = if (cfg.shim_path) |p|
        try gpa.dupe(u8, p)
    else
        try findBundledAsset(gpa, io, "shim/zkani_cbmc_shim.h");
    errdefer gpa.free(shim_path);

    const zkani_lib = if (cfg.zkani_lib) |p|
        try gpa.dupe(u8, p)
    else
        try findBundledAsset(gpa, io, "src/lib.zig");
    errdefer gpa.free(zkani_lib);

    return .{
        .zig_lib = zig_lib,
        .shim_path = shim_path,
        .zkani_lib = zkani_lib,
    };
}

pub fn compileFileUnit(
    gpa: Allocator,
    io: Io,
    cfg: *const args_mod.ParsedArgs,
    paths: *const ResolvedPaths,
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
        cache_dir,
        zig_file,
        c_path,
    )) |msg| {
        gpa.free(c_path);
        gpa.free(goto_path);
        return .{ .err = .{ .kind = .compile_error, .message = msg } };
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
                "'pub const panic = zkani.panic;' to {s}",
            .{ sym, zig_file },
        );
        gpa.free(c_path);
        gpa.free(goto_path);
        gpa.free(c_text);
        return .{ .err = .{ .kind = .bloat_error, .message = msg } };
    }

    if (try runGotoCc(gpa, io, paths, c_path, goto_path)) |msg| {
        gpa.free(c_path);
        gpa.free(goto_path);
        gpa.free(c_text);
        return .{ .err = .{ .kind = .compile_error, .message = msg } };
    }

    var src_index: source_map.SourceIndex = .{};
    errdefer src_index.deinit(gpa);
    try src_index.addFile(gpa, io, null, true, zig_file);
    for (cfg.deps.items) |dep| {
        try src_index.addFile(gpa, io, dep.name, false, dep.path);
    }

    return .{ .ok = .{
        .c_path = c_path,
        .goto_path = goto_path,
        .c_text = c_text,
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
    cache_dir: []const u8,
    zig_file: []const u8,
    c_path: []const u8,
) !?[]u8 {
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
        "--cache-dir",
        cache_dir,
        cfg.optimize.zigFlag(),
    });
    if (cfg.target) |t| {
        try argv.appendSlice(gpa, &.{ "-target", t });
    }

    // Root module imports `zkani` and every `--dep` module.
    try argv.appendSlice(gpa, &.{ "--dep", "zkani" });
    for (cfg.deps.items) |dep| {
        try argv.appendSlice(gpa, &.{ "--dep", dep.name });
    }
    try appendOwnedFormatted(gpa, &owned, &argv, "-Mroot={s}", .{zig_file});
    try appendOwnedFormatted(
        gpa,
        &owned,
        &argv,
        "-Mzkani={s}",
        .{paths.zkani_lib},
    );

    // Each `--dep` module can also import `zkani` and sibling `--dep` modules
    // so diamond and multi-layer module graphs compile cleanly.
    for (cfg.deps.items, 0..) |dep, idx| {
        try argv.appendSlice(gpa, &.{ "--dep", "zkani" });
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
    ) catch |err| {
        return try gpa.print(
            "failed to run zig build-obj: {s}",
            .{@errorName(err)},
        );
    };
    defer gpa.free(run_res.stdout);
    defer gpa.free(run_res.stderr);

    if (!proc.termExitedZero(run_res.term)) {
        const detail = proc.pickDiagSnippet(run_res.stderr, run_res.stdout);
        return try gpa.print("zig build-obj failed: {s}", .{detail});
    }
    return null;
}

fn runGotoCc(
    gpa: Allocator,
    io: Io,
    paths: *const ResolvedPaths,
    c_path: []const u8,
    goto_path: []const u8,
) !?[]u8 {
    const inc_flag = try gpa.print("-I{s}", .{paths.zig_lib});
    defer gpa.free(inc_flag);

    const argv = [_][]const u8{
        "goto-cc",
        "-Wall",
        "-Wextra",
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
    ) catch |err| {
        return try gpa.print(
            "failed to run goto-cc: {s}",
            .{@errorName(err)},
        );
    };
    defer gpa.free(run_res.stdout);
    defer gpa.free(run_res.stderr);

    if (!proc.termExitedZero(run_res.term)) {
        const detail = proc.pickDiagSnippet(run_res.stderr, run_res.stdout);
        return try gpa.print("goto-cc failed: {s}", .{detail});
    }
    return null;
}

fn discoverZigLibDir(gpa: Allocator, io: Io) ![]u8 {
    const res = try proc.runTool(
        gpa,
        io,
        &.{ "zig", "env" },
        TOOL_ENV_TIMEOUT_SECS,
    );
    defer gpa.free(res.stdout);
    defer gpa.free(res.stderr);
    if (!proc.termExitedZero(res.term)) return error.ZigEnvFailed;
    const found = parseZigEnvLibDir(res.stdout) orelse
        return error.ZigLibDirNotFound;
    return try gpa.dupe(u8, found);
}

pub fn parseZigEnvLibDir(env_text: []const u8) ?[]const u8 {
    const needle = ".lib_dir";
    const start = std.mem.indexOf(u8, env_text, needle) orelse return null;
    const eq = std.mem.indexOfScalarPos(u8, env_text, start, '=') orelse
        return null;
    const q1 = std.mem.indexOfScalarPos(u8, env_text, eq, '"') orelse
        return null;
    const q2 = std.mem.indexOfScalarPos(u8, env_text, q1 + 1, '"') orelse
        return null;
    if (q2 <= q1 + 1) return null;
    return env_text[q1 + 1 .. q2];
}

/// Resolves bundled assets strictly from the `zkani` executable's install
/// layout so untrusted files in the current working directory can never shadow
/// `shim/zkani_cbmc_shim.h` or `src/lib.zig`.
fn findBundledAsset(gpa: Allocator, io: Io, rel: []const u8) ![]u8 {
    var exe_buf: [EXE_DIR_BUF_SIZE]u8 = undefined;
    const exe_len = std.process.executableDirPath(io, &exe_buf) catch
        return error.BundledAssetNotFound;
    if (exe_len == 0) return error.BundledAssetNotFound;
    const exe_dir = exe_buf[0..exe_len];

    const candidates = [_][]const []const u8{
        &.{ exe_dir, "..", "..", rel },
        &.{ exe_dir, "..", "..", "..", rel },
        &.{ exe_dir, "..", "share", "zkani", rel },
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

pub fn sanitizeStem(gpa: Allocator, path: []const u8) ![]u8 {
    const base = std.fs.path.basename(path);
    const trimmed = if (std.mem.endsWith(u8, base, ".zig"))
        base[0 .. base.len - 4]
    else
        base;
    const max_len: usize = @min(trimmed.len, MAX_SAFE_STEM_LEN);
    var out = try gpa.alloc(u8, @max(max_len, 1));
    if (max_len == 0) {
        out[0] = 'h';
        return out;
    }
    for (trimmed[0..max_len], 0..) |ch, idx| {
        const ok = (ch >= 'a' and ch <= 'z') or
            (ch >= 'A' and ch <= 'Z') or
            (ch >= '0' and ch <= '9') or
            ch == '_' or ch == '-';
        out[idx] = if (ok) ch else '_';
    }
    return out;
}

pub fn detectBloatSymbol(c_text: []const u8) ?[]const u8 {
    for (FORBIDDEN_BLOAT_MARKERS) |sym| {
        if (std.mem.indexOf(u8, c_text, sym) != null) return sym;
    }
    return null;
}

test "parseZigEnvLibDir, sanitizeStem, and detectBloatSymbol" {
    var safe = std.heap.SafeAllocator.init(std.heap.page_allocator, .{});
    {
        const gpa = safe.allocator();
        const env_sample =
            \\.{
            \\ .zig_exe = "/usr/bin/zig",
            \\ .lib_dir = "/opt/zig/lib",
            \\}
        ;
        try std.testing.expectEqualStrings(
            "/opt/zig/lib",
            parseZigEnvLibDir(env_sample).?,
        );

        const stem = try sanitizeStem(gpa, "../../weird name;rm -rf.zig");
        defer gpa.free(stem);
        try std.testing.expectEqualStrings("weird_name_rm_-rf", stem);

        try std.testing.expectEqualStrings(
            "debug_defaultPanic__",
            detectBloatSymbol("void debug_defaultPanic__1(void) {}").?,
        );
        try std.testing.expectEqualStrings(
            "struct Io_Threaded_",
            detectBloatSymbol("struct Io_Threaded_2624 { int x; };").?,
        );
        try std.testing.expect(
            detectBloatSymbol("void proof_Dwarf_section() {}") == null,
        );
    }
    try std.testing.expectEqual(@as(usize, 0), safe.deinit());
}

test {
    std.testing.refAllDecls(@This());
}
