//! Top-level CLI entry point for ziguard.
//!
//! Dispatches `verify`, `list`, `version`, and `help` commands via `args.zig`,
//! discovers `pub export fn proof_*()` harnesses via `std.zig.Ast`, runs the
//! Zig -> goto-cc -> CBMC pipeline, and renders human or `--json` reports.

const std = @import("std");
const Io = std.Io;
const args_mod = @import("cli/args.zig");
const discover = @import("cli/discover.zig");
const pipeline = @import("cli/pipeline.zig");
const report_mod = @import("cli/report.zig");

pub const version = report_mod.REPORT_VERSION;

// Buffered stdout streaming chunk size for CLI output.
const IO_STREAM_BUF_SIZE: usize = 4096;

const EXIT_OK: u8 = 0;
const EXIT_FAIL: u8 = 1;
const EXIT_USAGE: u8 = 2;

pub fn main(init: std.process.Init) u8 {
    return runMain(init) catch |err| {
        std.debug.print("ziguard error: {s}\n", .{@errorName(err)});
        return EXIT_FAIL;
    };
}

fn runMain(init: std.process.Init) !u8 {
    const gpa = init.gpa;
    const io = init.io;

    const raw_args = try init.minimal.args.toSlice(init.arena.allocator());
    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(gpa);
    for (raw_args) |a| {
        try argv.append(gpa, a);
    }

    var parsed = args_mod.parse(gpa, argv.items) catch |err| {
        try emitCliError(
            gpa,
            io,
            hasJsonFlag(argv.items),
            isVerifyCommand(argv.items),
            args_mod.errorMessage(err),
        );
        return EXIT_USAGE;
    };
    defer parsed.deinit(gpa);

    return switch (parsed.action) {
        .help => {
            try writeStdout(io, usageText());
            return EXIT_OK;
        },
        .version => {
            const msg = try gpa.print("ziguard {s}\n", .{version});
            defer gpa.free(msg);
            try writeStdout(io, msg);
            return EXIT_OK;
        },
        .list => try runList(gpa, io, &parsed),
        .verify => try runVerify(gpa, io, &parsed, init.environ_map),
    };
}

fn hasJsonFlag(argv: []const []const u8) bool {
    if (argv.len <= 1) return false;
    for (argv[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--")) break;
        if (std.mem.eql(u8, arg, "--json")) return true;
    }
    return false;
}

fn isVerifyCommand(argv: []const []const u8) bool {
    return argv.len > 1 and std.mem.eql(u8, argv[1], "verify");
}

fn emitCliError(
    gpa: std.mem.Allocator,
    io: Io,
    json_mode: bool,
    is_verify: bool,
    msg: []const u8,
) !void {
    if (json_mode) {
        const payload = try report_mod.renderErrorJson(gpa, is_verify, msg);
        defer gpa.free(payload);
        try writeStdout(io, payload);
        return;
    }
    std.debug.print("ziguard: {s}\n", .{msg});
}

fn formatDiscoverError(
    gpa: std.mem.Allocator,
    err: anyerror,
    failed_path: ?[]const u8,
) ![]u8 {
    if (failed_path) |path| {
        return switch (err) {
            error.SyntaxError => try gpa.print(
                "Zig syntax error in '{s}'",
                .{path},
            ),
            error.FileNotFound => try gpa.print(
                "input path not found: '{s}'",
                .{path},
            ),
            error.InvalidZigPath => try gpa.print(
                "not a .zig file or directory: '{s}'",
                .{path},
            ),
            error.SourceTooLarge => try gpa.print(
                "source file exceeds size limit: '{s}'",
                .{path},
            ),
            else => try gpa.print(
                "discovery failed for '{s}': {s}",
                .{ path, @errorName(err) },
            ),
        };
    }
    return try gpa.print("discovery failed: {s}", .{@errorName(err)});
}

fn runList(
    gpa: std.mem.Allocator,
    io: Io,
    cfg: *const args_mod.ParsedArgs,
) !u8 {
    var diag: discover.DiscoverDiag = .{};
    defer diag.deinit(gpa);
    var harnesses = discover.discoverHarnesses(
        gpa,
        io,
        cfg.inputs.items,
        cfg.filter,
        &diag,
    ) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        const msg = try formatDiscoverError(gpa, err, diag.failed_path);
        defer gpa.free(msg);
        try emitCliError(gpa, io, cfg.json, false, msg);
        return EXIT_FAIL;
    };
    defer {
        for (harnesses.items) |*h| h.deinit(gpa);
        harnesses.deinit(gpa);
    }

    if (cfg.json) {
        const json_out = try renderHarnessListJson(gpa, harnesses.items);
        defer gpa.free(json_out);
        try writeStdout(io, json_out);
        return EXIT_OK;
    }

    var out: Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    for (harnesses.items) |h| {
        try out.writer.print("{s}:{d}: {s}\n", .{
            h.file_path,
            h.decl_line,
            h.name,
        });
    }
    try out.writer.print("Total: {d} proof harness(es)\n", .{
        harnesses.items.len,
    });
    const text = try out.toOwnedSlice();
    defer gpa.free(text);
    try writeStdout(io, text);
    return EXIT_OK;
}

fn runVerify(
    gpa: std.mem.Allocator,
    io: Io,
    cfg: *const args_mod.ParsedArgs,
    base_env: *const std.process.Environ.Map,
) !u8 {
    var diag: discover.DiscoverDiag = .{};
    defer diag.deinit(gpa);
    var harnesses = discover.discoverHarnesses(
        gpa,
        io,
        cfg.inputs.items,
        cfg.filter,
        &diag,
    ) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        const msg = try formatDiscoverError(gpa, err, diag.failed_path);
        defer gpa.free(msg);
        try emitCliError(gpa, io, cfg.json, true, msg);
        return EXIT_FAIL;
    };
    defer {
        for (harnesses.items) |*h| h.deinit(gpa);
        harnesses.deinit(gpa);
    }

    if (harnesses.items.len == 0) {
        try emitCliError(
            gpa,
            io,
            cfg.json,
            true,
            "no `pub export fn proof_*()` harnesses found",
        );
        return EXIT_FAIL;
    }

    const run_res = pipeline.runVerification(
        gpa,
        io,
        cfg,
        harnesses.items,
        base_env,
    );
    var report = run_res catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        const msg = if (err == error.TempDirCreationFailed)
            try gpa.dupe(
                u8,
                "failed to create temp workspace under TMPDIR " ++
                    "(ensure the directory exists and is writable)",
            )
        else
            try gpa.print("verification error: {s}", .{@errorName(err)});
        defer gpa.free(msg);
        try emitCliError(gpa, io, cfg.json, true, msg);
        return EXIT_FAIL;
    };
    defer report.deinit(gpa);

    const rendered = if (cfg.json)
        try report_mod.renderJson(gpa, &report)
    else
        try report_mod.renderHuman(gpa, &report);
    defer gpa.free(rendered);

    try writeStdout(io, rendered);
    return if (report.failed_count == 0 and report.passed_count > 0)
        EXIT_OK
    else
        EXIT_FAIL;
}

const JsonListEntry = struct {
    file: []const u8,
    function: []const u8,
    line: usize,
};

fn renderHarnessListJson(
    gpa: std.mem.Allocator,
    harnesses: []const discover.Harness,
) ![]u8 {
    var owned_utf8: std.ArrayList([]u8) = .empty;
    defer {
        for (owned_utf8.items) |s| gpa.free(s);
        owned_utf8.deinit(gpa);
    }
    var entries = try gpa.alloc(JsonListEntry, harnesses.len);
    defer gpa.free(entries);
    for (harnesses, 0..) |h, idx| {
        entries[idx] = .{
            .file = try pipeline.process.sanitizeUtf8(
                gpa,
                &owned_utf8,
                h.file_path,
            ),
            .function = try pipeline.process.sanitizeUtf8(
                gpa,
                &owned_utf8,
                h.name,
            ),
            .line = h.decl_line,
        };
    }

    var out: Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    try std.json.Stringify.value(
        entries,
        .{ .whitespace = .indent_2 },
        &out.writer,
    );
    try out.writer.writeByte('\n');
    return try out.toOwnedSlice();
}

fn writeStdout(io: Io, bytes: []const u8) !void {
    var buf: [IO_STREAM_BUF_SIZE]u8 = undefined;
    var writer: Io.File.Writer = .init(.stdout(), io, &buf);
    try writer.interface.writeAll(bytes);
    try writer.interface.flush();
}

fn usageText() []const u8 {
    return (
        \\ziguard - Bounded Model Checker for Zig via CBMC
        \\
        \\Usage:
        \\  ziguard verify [options] [--] <file-or-dir>...
        \\  ziguard list [--filter <substr>] [--json] [--] <file-or-dir>...
        \\  ziguard version
        \\  ziguard help
        \\
        \\Options:
        \\  --unwind <N>           Set CBMC loop unwind bound
        \\  --target <triple>      Target triple (e.g. riscv64-freestanding)
        \\  --optimize <mode>      Debug | ReleaseSafe (safety-checked modes)
        \\  --timeout <sec>        Per-CBMC-run timeout in seconds (default: 60)
        \\  --cover                Enforce ziguard.cover reachability (default)
        \\  --no-cover             Skip CBMC --cover reachability pass
        \\  --allow-no-cover       Allow 0 ziguard.cover goals without failing
        \\  --object-bits <N>      Pass --object-bits <N> to CBMC
        \\  --filter <substr>      Only include proof_* names matching <substr>
        \\  --dep <name>=<path>    Repeatable Zig module import for proof files
        \\  --zig-lib <dir>        Override Zig stdlib directory for zig.h
        \\  --shim <path>          Override shim/cbmc.h path
        \\  --ziguard-lib <path>   Override src/lib.zig module path
        \\  --json                 Emit machine-readable JSON output
        \\  --verbose              Include raw C trace variables in failures
        \\  -h, --help             Show this help message
        \\
    );
}

test "cli version and usage text are non-empty" {
    try std.testing.expect(version.len > 0);
    try std.testing.expect(usageText().len > 0);
}

test "renderHarnessListJson emits valid JSON with zero leaks" {
    var safe = std.heap.SafeAllocator.init(std.heap.page_allocator, .{});
    {
        const gpa = safe.allocator();
        var items = [_]discover.Harness{blk: {
            const fp = try gpa.dupe(u8, "a.zig");
            errdefer gpa.free(fp);
            const fn_name = try gpa.dupe(u8, "proof_demo");
            break :blk .{
                .file_path = fp,
                .name = fn_name,
                .decl_line = 12,
            };
        }};
        defer items[0].deinit(gpa);

        const out = try renderHarnessListJson(gpa, &items);
        defer gpa.free(out);
        var parsed = try std.json.parseFromSlice(
            std.json.Value,
            gpa,
            out,
            .{},
        );
        defer parsed.deinit();
        try std.testing.expect(parsed.value == .array);
        try std.testing.expectEqual(
            @as(usize, 1),
            parsed.value.array.items.len,
        );
    }
    try std.testing.expectEqual(@as(usize, 0), safe.deinit());
}

test {
    std.testing.refAllDecls(@This());
    _ = @import("cli/args.zig");
    _ = @import("cli/discover.zig");
    _ = @import("cli/cbmc.zig");
    _ = @import("cli/source_map.zig");
    _ = @import("cli/counterexample.zig");
    _ = @import("cli/pipeline.zig");
    _ = @import("cli/report.zig");
}
