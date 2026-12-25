//! Human-readable and machine-readable (`--json`) reporting for ziguard.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const pipeline = @import("pipeline.zig");
const proc = pipeline.process;

pub const REPORT_VERSION = "26.1.0";

pub fn renderHuman(
    gpa: Allocator,
    report: *const pipeline.RunReport,
) ![]u8 {
    var out: Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    const w = &out.writer;

    for (report.results.items) |res| {
        const tag = if (res.status == .passed) "PASS" else "FAIL";
        try w.print(
            "[{s}] {s}::{s}",
            .{ tag, res.file_path, res.function_name },
        );

        if (res.status == .passed) {
            try w.print(" ({d} properties", .{res.properties_checked});
            if (res.cover_checked) {
                try w.print(", {d}/{d} cover", .{
                    res.cover_covered,
                    res.cover_total,
                });
            }
            try w.writeAll(")\n");
            continue;
        }

        try w.print(" -> {s}\n", .{res.reason});

        if (res.location) |loc| {
            try w.print("  location: {s}:{d}:{d}\n", .{
                loc.file,
                loc.line,
                loc.column,
            });
            if (loc.source_line.len > 0) {
                try w.print("  source:   {s}\n", .{loc.source_line});
            }
        }

        if (res.counterexample.items.len > 0) {
            try w.writeAll("  counterexample:\n");
            for (res.counterexample.items) |v| {
                try w.print("    {s} = {s}\n", .{ v.name, v.value });
            }
        }

        if (res.unsat_goals.items.len > 0) {
            try w.writeAll("  unsatisfied cover goals:\n");
            for (res.unsat_goals.items) |g| {
                try w.print("    - {s}\n", .{g});
            }
        }
    }

    const total = report.results.items.len;
    try w.print(
        "\nSummary: {d}/{d} proofs passed, {d} failed\n",
        .{ report.passed_count, total, report.failed_count },
    );
    return try out.toOwnedSlice();
}

const JsonLocation = struct {
    file: []const u8,
    line: usize,
    column: usize,
    source_line: []const u8,
};

const JsonVar = struct {
    name: []const u8,
    value: []const u8,
};

const JsonCover = struct {
    checked: bool,
    covered: usize,
    total: usize,
    unsatisfied: []const []const u8,
};

const JsonHarness = struct {
    file: []const u8,
    function: []const u8,
    status: []const u8,
    reason: []const u8,
    location: ?JsonLocation,
    counterexample: []const JsonVar,
    properties_checked: usize,
    cover: JsonCover,
};

const JsonReport = struct {
    version: []const u8,
    passed: usize,
    failed: usize,
    total: usize,
    results: []const JsonHarness,
};

const JsonVerifyError = struct {
    version: []const u8,
    passed: usize = 0,
    failed: usize = 0,
    total: usize = 0,
    @"error": []const u8,
    results: []const JsonHarness = &.{},
};

const JsonCliError = struct {
    version: []const u8,
    @"error": []const u8,
};

pub fn renderErrorJson(
    gpa: Allocator,
    is_verify: bool,
    raw_msg: []const u8,
) ![]u8 {
    var owned: std.ArrayList([]u8) = .empty;
    defer {
        for (owned.items) |s| gpa.free(s);
        owned.deinit(gpa);
    }
    const clean = try proc.sanitizeUtf8(gpa, &owned, raw_msg);

    var out: Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    if (is_verify) {
        const payload: JsonVerifyError = .{
            .version = REPORT_VERSION,
            .@"error" = clean,
        };
        try std.json.Stringify.value(
            payload,
            .{ .whitespace = .indent_2 },
            &out.writer,
        );
    } else {
        const payload: JsonCliError = .{
            .version = REPORT_VERSION,
            .@"error" = clean,
        };
        try std.json.Stringify.value(
            payload,
            .{ .whitespace = .indent_2 },
            &out.writer,
        );
    }
    try out.writer.writeByte('\n');
    return try out.toOwnedSlice();
}

pub fn renderJson(
    gpa: Allocator,
    report: *const pipeline.RunReport,
) ![]u8 {
    const count = report.results.items.len;
    var rows = try gpa.alloc(JsonHarness, count);
    defer gpa.free(rows);

    var owned_utf8: std.ArrayList([]u8) = .empty;
    defer {
        for (owned_utf8.items) |s| gpa.free(s);
        owned_utf8.deinit(gpa);
    }

    var var_slices = try gpa.alloc([]JsonVar, count);
    defer {
        for (var_slices) |s| {
            if (s.len > 0) gpa.free(s);
        }
        gpa.free(var_slices);
    }
    @memset(var_slices, &.{});

    var unsat_slices = try gpa.alloc([]const []const u8, count);
    defer {
        for (unsat_slices) |s| {
            if (s.len > 0) gpa.free(s);
        }
        gpa.free(unsat_slices);
    }
    @memset(unsat_slices, &.{});

    for (report.results.items, 0..) |res, idx| {
        if (res.counterexample.items.len > 0) {
            const vs = try gpa.alloc(JsonVar, res.counterexample.items.len);
            var_slices[idx] = vs;
            for (res.counterexample.items, 0..) |v, j| {
                vs[j] = .{
                    .name = try proc.sanitizeUtf8(gpa, &owned_utf8, v.name),
                    .value = try proc.sanitizeUtf8(gpa, &owned_utf8, v.value),
                };
            }
        }
        if (res.unsat_goals.items.len > 0) {
            const us = try gpa.alloc([]const u8, res.unsat_goals.items.len);
            unsat_slices[idx] = us;
            for (res.unsat_goals.items, 0..) |g, j| {
                us[j] = try proc.sanitizeUtf8(gpa, &owned_utf8, g);
            }
        }

        const loc: ?JsonLocation = if (res.location) |l| .{
            .file = try proc.sanitizeUtf8(gpa, &owned_utf8, l.file),
            .line = l.line,
            .column = l.column,
            .source_line = try proc.sanitizeUtf8(
                gpa,
                &owned_utf8,
                l.source_line,
            ),
        } else null;

        rows[idx] = .{
            .file = try proc.sanitizeUtf8(gpa, &owned_utf8, res.file_path),
            .function = try proc.sanitizeUtf8(
                gpa,
                &owned_utf8,
                res.function_name,
            ),
            .status = res.status.label(),
            .reason = try proc.sanitizeUtf8(gpa, &owned_utf8, res.reason),
            .location = loc,
            .counterexample = var_slices[idx],
            .properties_checked = res.properties_checked,
            .cover = .{
                .checked = res.cover_checked,
                .covered = res.cover_covered,
                .total = res.cover_total,
                .unsatisfied = unsat_slices[idx],
            },
        };
    }

    const payload: JsonReport = .{
        .version = REPORT_VERSION,
        .passed = report.passed_count,
        .failed = report.failed_count,
        .total = count,
        .results = rows,
    };

    var out: Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    try std.json.Stringify.value(
        payload,
        .{ .whitespace = .indent_2 },
        &out.writer,
    );
    try out.writer.writeByte('\n');
    return try out.toOwnedSlice();
}

test "renderHuman and renderJson produce valid output with zero leaks" {
    var safe = std.heap.SafeAllocator.init(std.heap.page_allocator, .{});
    {
        const gpa = safe.allocator();
        var rep: pipeline.RunReport = .{ .passed_count = 0, .failed_count = 1 };
        defer rep.deinit(gpa);

        {
            var r: pipeline.HarnessResult = blk: {
                const fp = try gpa.dupe(
                    u8,
                    "examples/alignment/buggy.zig",
                );
                errdefer gpa.free(fp);
                const fn_name = try gpa.dupe(u8, "proof_align_up_buggy");
                errdefer gpa.free(fn_name);
                const reason = try gpa.dupe(u8, "Zig panic: integer overflow");
                errdefer gpa.free(reason);
                const loc_file = try gpa.dupe(
                    u8,
                    "examples/alignment/buggy.zig",
                );
                errdefer gpa.free(loc_file);
                const loc_src = try gpa.dupe(
                    u8,
                    "return (addr + (alignment - 1));",
                );
                break :blk .{
                    .file_path = fp,
                    .function_name = fn_name,
                    .status = .failed,
                    .reason = reason,
                    .location = .{
                        .file = loc_file,
                        .line = 15,
                        .column = 18,
                        .source_line = loc_src,
                    },
                    .properties_checked = 12,
                };
            };
            errdefer r.deinit(gpa);

            {
                const vn = try gpa.dupe(u8, "addr");
                errdefer gpa.free(vn);
                const vv = try gpa.dupe(
                    u8,
                    "18446744073709547524 (0xfffffffffffff004)",
                );
                errdefer gpa.free(vv);
                try r.counterexample.append(gpa, .{ .name = vn, .value = vv });
            }
            try rep.results.append(gpa, r);
        }

        const human = try renderHuman(gpa, &rep);
        defer gpa.free(human);
        const exp_loc = "examples/alignment/buggy.zig:15:18";
        try std.testing.expect(std.mem.indexOf(u8, human, exp_loc) != null);
        try std.testing.expect(std.mem.indexOf(u8, human, "addr = ") != null);

        const json_str = try renderJson(gpa, &rep);
        defer gpa.free(json_str);
        var parsed = try std.json.parseFromSlice(
            std.json.Value,
            gpa,
            json_str,
            .{},
        );
        defer parsed.deinit();
        try std.testing.expect(parsed.value == .object);
        try std.testing.expectEqual(
            @as(i64, 1),
            parsed.value.object.get("failed").?.integer,
        );

        // Non-UTF-8 bytes in reason/error must serialize as JSON strings,
        // never integer arrays.
        gpa.free(rep.results.items[0].reason);
        rep.results.items[0].reason = try gpa.dupe(u8, "bad\xff\xc3bytes");
        const bad_json = try renderJson(gpa, &rep);
        defer gpa.free(bad_json);
        var bad_parsed = try std.json.parseFromSlice(
            std.json.Value,
            gpa,
            bad_json,
            .{},
        );
        defer bad_parsed.deinit();
        const row0 = bad_parsed.value.object.get("results").?.array.items[0];
        try std.testing.expectEqualStrings(
            "bad??bytes",
            row0.object.get("reason").?.string,
        );

        const err_json = try renderErrorJson(gpa, true, "oops\xff");
        defer gpa.free(err_json);
        var err_parsed = try std.json.parseFromSlice(
            std.json.Value,
            gpa,
            err_json,
            .{},
        );
        defer err_parsed.deinit();
        try std.testing.expectEqualStrings(
            "oops?",
            err_parsed.value.object.get("error").?.string,
        );
    }
    try std.testing.expectEqual(@as(usize, 0), safe.deinit());
}

test {
    std.testing.refAllDecls(@This());
}
