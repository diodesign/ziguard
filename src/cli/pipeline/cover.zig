//! CBMC `--drop-unused-functions --cover cover` reachability stage.
//!
//! Enforces loud cover checks and maps unsatisfied coverage goals back to
//! `.zig:line:col` coordinates without mutating result buffers before fallible
//! allocations succeed.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const args_mod = @import("../args.zig");
const discover = @import("../discover.zig");
const cbmc = @import("../cbmc.zig");
const source_map = @import("../source_map.zig");
const pipeline = @import("../pipeline.zig");
const compile = @import("compile.zig");
const proc = @import("process.zig");
const verdict = @import("verdict.zig");

pub fn appendFlagU32(
    gpa: Allocator,
    owned: *std.ArrayList([]u8),
    argv: *std.ArrayList([]const u8),
    flag: []const u8,
    val: u32,
) !void {
    try owned.ensureUnusedCapacity(gpa, 1);
    try argv.ensureUnusedCapacity(gpa, 2);
    const val_str = try gpa.print("{d}", .{val});
    owned.appendAssumeCapacity(val_str);
    argv.appendAssumeCapacity(flag);
    argv.appendAssumeCapacity(val_str);
}

pub fn appendCbmcCommonArgs(
    gpa: Allocator,
    owned: *std.ArrayList([]u8),
    argv: *std.ArrayList([]const u8),
    layout: compile.target_mod.TargetLayout,
    cfg: *const args_mod.ParsedArgs,
    pass_flags: []const []const u8,
    goto_path: []const u8,
) !void {
    try argv.appendSlice(gpa, &.{
        "cbmc",
        "--json-ui",
        layout.data_model.widthFlag(),
        layout.data_model.cbmcModelFlag(),
        layout.endian.flag(),
    });
    try argv.appendSlice(gpa, pass_flags);
    if (cfg.unwind) |u| {
        try appendFlagU32(gpa, owned, argv, "--unwind", u);
    }
    if (cfg.object_bits) |bits| {
        try appendFlagU32(gpa, owned, argv, "--object-bits", bits);
    }
    try argv.append(gpa, goto_path);
}

fn setStatusReason(
    gpa: Allocator,
    res: *pipeline.HarnessResult,
    status: pipeline.HarnessStatus,
    new_reason: []u8,
) void {
    gpa.free(res.reason);
    res.reason = new_reason;
    res.status = status;
}

pub fn runCoverPass(
    gpa: Allocator,
    io: Io,
    cfg: *const args_mod.ParsedArgs,
    child_env: *const std.process.Environ.Map,
    unit: *const compile.CompiledUnit,
    harness: discover.Harness,
    res: *pipeline.HarnessResult,
) !void {
    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(gpa);
    var owned: std.ArrayList([]u8) = .empty;
    defer {
        for (owned.items) |s| gpa.free(s);
        owned.deinit(gpa);
    }

    const cover_flags = [_][]const u8{
        "--drop-unused-functions",
        "--cover",
        "cover",
        "--function",
        harness.name,
    };
    try appendCbmcCommonArgs(
        gpa,
        &owned,
        &argv,
        unit.layout,
        cfg,
        &cover_flags,
        unit.goto_path,
    );

    const run_res = proc.runTool(
        gpa,
        io,
        argv.items,
        cfg.timeout_secs,
        child_env,
    ) catch |err| {
        const status: pipeline.HarnessStatus = switch (err) {
            error.Timeout => .timeout,
            error.StreamTooLong => .output_limit,
            else => .tool_error,
        };
        const msg = switch (err) {
            error.FileNotFound => try proc.formatToolSpawnError(
                gpa,
                "cbmc",
                "install CBMC >= 6.8.0",
                err,
            ),
            else => try gpa.print(
                "CBMC --cover failed: {s}",
                .{@errorName(err)},
            ),
        };
        setStatusReason(gpa, res, status, msg);
        return;
    };
    defer gpa.free(run_res.stdout);
    defer gpa.free(run_res.stderr);

    var cov = cbmc.parseCoverJson(gpa, run_res.stdout) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        const detail = proc.pickDiagSnippet(run_res.stderr, run_res.stdout);
        const msg = if (detail.len > 0)
            try gpa.print("CBMC --cover emitted invalid JSON: {s}", .{detail})
        else
            try gpa.dupe(u8, "CBMC --cover emitted invalid JSON");
        setStatusReason(gpa, res, .tool_error, msg);
        return;
    };
    defer cov.deinit(gpa);

    const cover_status = verdict.classifyCoverStage(.{
        .cover_enabled = cfg.cover,
        .allow_no_cover = cfg.allow_no_cover,
        .cover_exit_zero = proc.termExitedZero(run_res.term),
        .cover_has_error = cov.error_message.len > 0,
        .total_goals = cov.total,
        .covered_goals = cov.covered,
        .unsat_count = cov.unsatisfied.items.len,
    });
    if (cover_status == .tool_error) {
        const msg = if (cov.error_message.len > 0)
            try gpa.print("CBMC --cover error: {s}", .{cov.error_message})
        else
            try gpa.dupe(u8, "CBMC --cover exited non-zero");
        setStatusReason(gpa, res, .tool_error, msg);
        return;
    }

    res.cover_checked = true;
    res.cover_covered = cov.covered;
    res.cover_total = cov.total;

    if (cover_status == .cover_failed) {
        if (cov.total == 0 and !cfg.allow_no_cover) {
            const msg = try gpa.dupe(
                u8,
                "0 ziguard.cover goals found (add ziguard.cover(...) or " ++
                    "pass --allow-no-cover / --no-cover)",
            );
            setStatusReason(gpa, res, .cover_failed, msg);
            return;
        }

        const msg = try gpa.print(
            "unreachable cover goals: {d}/{d} satisfied",
            .{ cov.covered, cov.total },
        );
        setStatusReason(gpa, res, .cover_failed, msg);

        var c_lines: std.ArrayList([]const u8) = .empty;
        defer c_lines.deinit(gpa);
        try source_map.splitLines(gpa, unit.c_text, &c_lines);

        for (cov.unsatisfied.items) |g| {
            const label = try formatUnsatGoal(
                gpa,
                c_lines.items,
                &unit.src_index,
                g,
            );
            errdefer gpa.free(label);
            try res.unsat_goals.append(gpa, label);
        }
    }
}

fn formatUnsatGoal(
    gpa: Allocator,
    c_lines: []const []const u8,
    src_index: *const source_map.SourceIndex,
    goal: cbmc.UnsatGoal,
) ![]u8 {
    if (goal.line > 0) {
        if (try source_map.mapCLine(gpa, c_lines, goal.line, src_index)) |loc| {
            var owned = loc;
            defer owned.deinit(gpa);
            return try gpa.print("{s} ({s}:{d}:{d})", .{
                goal.goal_id,
                owned.file,
                owned.line,
                owned.column,
            });
        }
    }
    return try gpa.dupe(u8, goal.goal_id);
}

test "appendFlagU32 has zero OOM leaks across allocation failure indices" {
    var fail_idx: usize = 0;
    while (fail_idx < 8) : (fail_idx += 1) {
        var safe = std.heap.SafeAllocator.init(std.heap.page_allocator, .{});
        {
            var failing = std.testing.FailingAllocator.init(
                safe.allocator(),
                .{ .fail_index = fail_idx },
            );
            const gpa = failing.allocator();
            var owned: std.ArrayList([]u8) = .empty;
            defer {
                for (owned.items) |s| gpa.free(s);
                owned.deinit(gpa);
            }
            var argv: std.ArrayList([]const u8) = .empty;
            defer argv.deinit(gpa);
            appendFlagU32(gpa, &owned, &argv, "--unwind", 16) catch |err| {
                try std.testing.expectEqual(error.OutOfMemory, err);
            };
        }
        try std.testing.expectEqual(@as(usize, 0), safe.deinit());
    }
}

test {
    std.testing.refAllDecls(@This());
}
