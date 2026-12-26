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
pub const assets = @import("assets.zig");
pub const c_scan = @import("c_scan.zig");
pub const target_mod = @import("target.zig");

pub const ResolvedPaths = assets.ResolvedPaths;
pub const ResolvePathsOutcome = assets.ResolvePathsOutcome;
pub const resolveToolPaths = assets.resolveToolPaths;

pub const MAX_SAFE_STEM_LEN = c_scan.MAX_SAFE_STEM_LEN;
pub const parseZigEnvLibDir = c_scan.parseZigEnvLibDir;
pub const sanitizeStemInto = c_scan.sanitizeStemInto;
pub const sanitizeStem = c_scan.sanitizeStem;
pub const detectBloatSymbol = c_scan.detectBloatSymbol;
pub const detectInlineAsm = c_scan.detectInlineAsm;

const MAX_GENERATED_C_BYTES: usize = 64 * 1024 * 1024;
const COMPILE_TIMEOUT_SECS: u32 = 120;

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
        return compileUnitFail(
            gpa,
            c_path,
            goto_path,
            c_text,
            .bloat_error,
            msg,
        );
    }
    if (detectInlineAsm(c_text)) |kw| {
        const msg = try gpa.print(
            "emitted C contains inline assembly ('{s}'); CBMC skips inline " ++
                "asm side effects and havocs outputs — stub hardware ops " ++
                "behind a comptime flag before verifying {s}",
            .{ kw, zig_file },
        );
        return compileUnitFail(
            gpa,
            c_path,
            goto_path,
            c_text,
            .compile_error,
            msg,
        );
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
        return compileUnitFail(
            gpa,
            c_path,
            goto_path,
            c_text,
            cerr.kind,
            cerr.message,
        );
    }

    var src_index: source_map.SourceIndex = .{};
    errdefer src_index.deinit(gpa);
    if (try indexUnitSources(
        gpa,
        io,
        &src_index,
        zig_file,
        cfg.deps.items,
    )) |m| {
        src_index.deinit(gpa);
        return compileUnitFail(
            gpa,
            c_path,
            goto_path,
            c_text,
            .compile_error,
            m,
        );
    }

    return .{ .ok = .{
        .c_path = c_path,
        .goto_path = goto_path,
        .c_text = c_text,
        .layout = resolved_target.layout,
        .src_index = src_index,
    } };
}

fn indexUnitSources(
    gpa: Allocator,
    io: Io,
    src_index: *source_map.SourceIndex,
    zig_file: []const u8,
    deps: []const args_mod.DepSpec,
) !?[]u8 {
    src_index.addFile(gpa, io, null, true, zig_file) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        return try gpa.print(
            "failed to index root source '{s}': {s}",
            .{ zig_file, @errorName(err) },
        );
    };
    for (deps) |dep| {
        src_index.addFile(gpa, io, dep.name, false, dep.path) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            return try gpa.print(
                "failed to index --dep '{s}={s}': {s}",
                .{ dep.name, dep.path, @errorName(err) },
            );
        };
    }
    return null;
}

fn compileUnitFail(
    gpa: Allocator,
    c_path: []u8,
    goto_path: []u8,
    c_text: []u8,
    kind: CompileErrorKind,
    message: []u8,
) CompileOutcome {
    gpa.free(c_path);
    gpa.free(goto_path);
    gpa.free(c_text);
    return .{ .err = .{ .kind = kind, .message = message } };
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
        "-fno-valgrind",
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

test {
    std.testing.refAllDecls(@This());
    _ = @import("assets.zig");
    _ = @import("c_scan.zig");
    _ = @import("target.zig");
}
