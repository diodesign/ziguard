//! Verification pipeline coordinator for ziguard.
//!
//! Compiles each Zig root file once via `pipeline/compile.zig` inside an
//! isolated ephemeral temp directory and verifies every discovered `proof_*`
//! harness with CBMC safety checks and loud `--cover cover` enforcement.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
pub const args = @import("args.zig");
pub const discover = @import("discover.zig");
pub const cbmc = @import("cbmc.zig");
pub const source_map = @import("source_map.zig");
pub const counterexample = @import("counterexample.zig");
pub const compile = @import("pipeline/compile.zig");
pub const cover = @import("pipeline/cover.zig");
pub const process = @import("pipeline/process.zig");
pub const target = @import("pipeline/target.zig");
pub const verdict = @import("pipeline/verdict.zig");

const args_mod = args;
const cex = counterexample;
const proc = process;

pub const HarnessStatus = verdict.HarnessStatus;

pub const HarnessResult = struct {
    file_path: []u8,
    function_name: []u8,
    status: HarnessStatus,
    reason: []u8,
    location: ?source_map.MappedLocation = null,
    counterexample: std.ArrayList(cex.CounterexampleVar) = .empty,
    properties_checked: usize = 0,
    cover_checked: bool = false,
    cover_covered: usize = 0,
    cover_total: usize = 0,
    unsat_goals: std.ArrayList([]u8) = .empty,

    pub fn deinit(self: *HarnessResult, gpa: Allocator) void {
        gpa.free(self.file_path);
        gpa.free(self.function_name);
        gpa.free(self.reason);
        if (self.location) |*loc| loc.deinit(gpa);
        for (self.counterexample.items) |*v| v.deinit(gpa);
        self.counterexample.deinit(gpa);
        for (self.unsat_goals.items) |g| gpa.free(g);
        self.unsat_goals.deinit(gpa);
    }
};

pub const RunReport = struct {
    results: std.ArrayList(HarnessResult) = .empty,
    passed_count: usize = 0,
    failed_count: usize = 0,

    pub fn deinit(self: *RunReport, gpa: Allocator) void {
        for (self.results.items) |*r| r.deinit(gpa);
        self.results.deinit(gpa);
    }
};

pub fn runVerification(
    gpa: Allocator,
    io: Io,
    cfg: *const args_mod.ParsedArgs,
    harnesses: []const discover.Harness,
    base_env: *const std.process.Environ.Map,
) !RunReport {
    var report: RunReport = .{};
    errdefer report.deinit(gpa);

    if (harnesses.len == 0) return report;

    const target_res = try target.resolveTarget(gpa, io, cfg.target);
    var resolved_target = switch (target_res) {
        .ok => |rt| rt,
        .err => |msg| {
            defer gpa.free(msg);
            try failAllHarnesses(gpa, &report, harnesses, .compile_error, msg);
            return report;
        },
    };
    defer resolved_target.deinit(gpa);

    const tmp_dir = try proc.createTempWorkspace(
        gpa,
        io,
        base_env.get("TMPDIR"),
    );
    defer {
        proc.cleanupTempWorkspace(io, tmp_dir);
        gpa.free(tmp_dir);
    }

    var child_env = try proc.makeChildEnv(gpa, base_env, tmp_dir);
    defer child_env.deinit();

    var paths = switch (try compile.resolveToolPaths(
        gpa,
        io,
        cfg,
        &child_env,
    )) {
        .ok => |p| p,
        .err => |msg| {
            defer gpa.free(msg);
            try failAllHarnesses(gpa, &report, harnesses, .tool_error, msg);
            return report;
        },
    };
    defer paths.deinit(gpa);

    const cache_dir = try std.fs.path.join(gpa, &.{ tmp_dir, "zig-cache" });
    defer gpa.free(cache_dir);

    var file_index: usize = 0;
    var i: usize = 0;
    while (i < harnesses.len) {
        const cur_file = harnesses[i].file_path;
        var group_end = i + 1;
        while (group_end < harnesses.len and
            std.mem.eql(u8, harnesses[group_end].file_path, cur_file))
        {
            group_end += 1;
        }

        const compiled = try compile.compileFileUnit(
            gpa,
            io,
            cfg,
            &paths,
            &resolved_target,
            &child_env,
            tmp_dir,
            cache_dir,
            cur_file,
            file_index,
        );
        file_index += 1;

        switch (compiled) {
            .ok => |unit_val| {
                var unit = unit_val;
                defer unit.deinit(gpa);
                for (harnesses[i..group_end]) |h| {
                    var res = try verifySingleHarness(
                        gpa,
                        io,
                        cfg,
                        &child_env,
                        &unit,
                        h,
                    );
                    errdefer res.deinit(gpa);
                    if (res.status == .passed) {
                        report.passed_count += 1;
                    } else {
                        report.failed_count += 1;
                    }
                    try report.results.append(gpa, res);
                }
            },
            .err => |comp_err| {
                defer gpa.free(comp_err.message);
                const status: HarnessStatus = switch (comp_err.kind) {
                    .compile_error => .compile_error,
                    .bloat_error => .bloat_error,
                    .tool_error => .tool_error,
                };
                try failAllHarnesses(
                    gpa,
                    &report,
                    harnesses[i..group_end],
                    status,
                    comp_err.message,
                );
            },
        }
        i = group_end;
    }

    return report;
}

fn failAllHarnesses(
    gpa: Allocator,
    report: *RunReport,
    harnesses: []const discover.Harness,
    status: HarnessStatus,
    msg: []const u8,
) !void {
    for (harnesses) |h| {
        var res = try makeErrorResult(gpa, h, status, msg);
        errdefer res.deinit(gpa);
        report.failed_count += 1;
        try report.results.append(gpa, res);
    }
}

fn verifySingleHarness(
    gpa: Allocator,
    io: Io,
    cfg: *const args_mod.ParsedArgs,
    child_env: *const std.process.Environ.Map,
    unit: *const compile.CompiledUnit,
    harness: discover.Harness,
) !HarnessResult {
    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(gpa);
    var owned: std.ArrayList([]u8) = .empty;
    defer {
        for (owned.items) |s| gpa.free(s);
        owned.deinit(gpa);
    }

    const verify_flags = [_][]const u8{
        "--function",
        harness.name,
        "--bounds-check",
        "--pointer-check",
        "--signed-overflow-check",
        "--div-by-zero-check",
        "--unwinding-assertions",
    };
    try cover.appendCbmcCommonArgs(
        gpa,
        &owned,
        &argv,
        unit.layout,
        cfg,
        &verify_flags,
        unit.goto_path,
    );

    const run_res = proc.runTool(
        gpa,
        io,
        argv.items,
        cfg.timeout_secs,
        child_env,
    ) catch |err| {
        return switch (err) {
            error.Timeout => try makeErrorResult(
                gpa,
                harness,
                .timeout,
                "CBMC timed out (increase --timeout or add --unwind)",
            ),
            error.StreamTooLong => try makeErrorResult(
                gpa,
                harness,
                .output_limit,
                "CBMC output exceeded capture safety limit",
            ),
            else => {
                const msg = try proc.formatToolSpawnError(
                    gpa,
                    "cbmc",
                    "install CBMC >= 6.8.0",
                    err,
                );
                defer gpa.free(msg);
                return try makeErrorResult(gpa, harness, .tool_error, msg);
            },
        };
    };
    defer gpa.free(run_res.stdout);
    defer gpa.free(run_res.stderr);

    var parsed = cbmc.parseVerifyJson(gpa, run_res.stdout) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        const detail = proc.pickDiagSnippet(run_res.stderr, run_res.stdout);
        const msg = try gpa.print("invalid CBMC JSON output: {s}", .{detail});
        defer gpa.free(msg);
        return try makeErrorResult(gpa, harness, .tool_error, msg);
    };
    defer parsed.deinit(gpa);

    const verify_status = verdict.classifyVerifyStage(.{
        .exit_code = proc.termExitCode(run_res.term),
        .prover_status = parsed.prover_status,
        .failed_count = parsed.failed_count,
        .has_no_body = parsed.has_no_body,
        .has_error_msg = parsed.error_message.len > 0,
    });
    switch (verify_status) {
        .no_body_error => {
            const msg = try gpa.print("no-body failure: {s} ({s})", .{
                parsed.first_no_body_property,
                parsed.first_no_body_description,
            });
            defer gpa.free(msg);
            return try makeErrorResult(gpa, harness, .no_body_error, msg);
        },
        .tool_error => {
            const detail = if (parsed.error_message.len > 0)
                parsed.error_message
            else
                proc.pickDiagSnippet(run_res.stderr, run_res.stdout);
            const msg = if (detail.len > 0)
                try gpa.print("CBMC error: {s}", .{detail})
            else
                try gpa.dupe(u8, "CBMC exited unexpectedly");
            defer gpa.free(msg);
            return try makeErrorResult(gpa, harness, .tool_error, msg);
        },
        .passed => {},
        else => return try buildFailureResult(gpa, cfg, unit, harness, &parsed),
    }

    var res = try makeOkResult(gpa, harness, parsed.total_properties);
    errdefer res.deinit(gpa);

    if (cfg.cover) {
        try cover.runCoverPass(gpa, io, cfg, child_env, unit, harness, &res);
    }
    return res;
}

fn buildFailureResult(
    gpa: Allocator,
    cfg: *const args_mod.ParsedArgs,
    unit: *const compile.CompiledUnit,
    harness: discover.Harness,
    parsed: *const cbmc.VerifyParseResult,
) !HarnessResult {
    const base_reason = if (parsed.first_description.len > 0)
        parsed.first_description
    else
        "CBMC verification failed";

    var loc = try source_map.mapFailureFromTrace(
        gpa,
        unit.c_text,
        unit.c_path,
        &unit.src_index,
        parsed.trace.items,
    );
    errdefer if (loc) |*l| l.deinit(gpa);

    var enriched: ?[]u8 = null;
    defer if (enriched) |e| gpa.free(e);
    if (std.mem.eql(u8, base_reason, "ziguard.assert failed")) {
        if (try cex.extractAssertMessage(
            gpa,
            unit.c_text,
            unit.c_path,
            parsed.trace.items,
        )) |custom_msg| {
            defer gpa.free(custom_msg);
            enriched = try gpa.print(
                "ziguard.assert failed: {s}",
                .{custom_msg},
            );
        }
    } else if (std.mem.startsWith(u8, base_reason, "same object violation")) {
        if (loc) |l| {
            if (std.mem.indexOf(u8, l.source_line, "@memcpy") != null) {
                enriched = try gpa.print(
                    "{s} (Zig 0.17 -ofmt=c emits cross-object pointer >= in " ++
                        "@memcpy alias check; use @memmove or " ++
                        "std.mem.copyForwards for disjoint buffers)",
                    .{base_reason},
                );
            }
        }
    }

    const reason = enriched orelse base_reason;
    var res = try makeErrorResult(gpa, harness, .failed, reason);
    errdefer res.deinit(gpa);
    res.properties_checked = parsed.total_properties;
    res.location = loc;
    loc = null;
    res.counterexample = try cex.extractCounterexampleVars(
        gpa,
        unit.c_text,
        unit.c_path,
        harness.name,
        parsed.trace.items,
        cfg.verbose,
    );
    return res;
}

fn makeOkResult(
    gpa: Allocator,
    harness: discover.Harness,
    props: usize,
) !HarnessResult {
    const f = try gpa.dupe(u8, harness.file_path);
    errdefer gpa.free(f);
    const n = try gpa.dupe(u8, harness.name);
    errdefer gpa.free(n);
    const r = try gpa.dupe(u8, "ok");
    errdefer gpa.free(r);
    return .{
        .file_path = f,
        .function_name = n,
        .status = .passed,
        .reason = r,
        .properties_checked = props,
    };
}

fn makeErrorResult(
    gpa: Allocator,
    harness: discover.Harness,
    status: HarnessStatus,
    msg: []const u8,
) !HarnessResult {
    const f = try gpa.dupe(u8, harness.file_path);
    errdefer gpa.free(f);
    const n = try gpa.dupe(u8, harness.name);
    errdefer gpa.free(n);
    const r = try gpa.dupe(u8, msg);
    errdefer gpa.free(r);
    return .{
        .file_path = f,
        .function_name = n,
        .status = status,
        .reason = r,
    };
}

test "HarnessStatus labels cover every enum tag" {
    try std.testing.expectEqualStrings("pass", HarnessStatus.passed.label());
    try std.testing.expectEqualStrings(
        "cover_fail",
        HarnessStatus.cover_failed.label(),
    );
    try std.testing.expectEqualStrings(
        "timeout",
        HarnessStatus.timeout.label(),
    );
}

test {
    std.testing.refAllDecls(@This());
    _ = @import("pipeline/compile.zig");
    _ = @import("pipeline/cover.zig");
    _ = @import("pipeline/process.zig");
    _ = @import("pipeline/target.zig");
    _ = @import("pipeline/verdict.zig");
}
