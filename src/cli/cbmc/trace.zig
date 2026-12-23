//! CBMC JSON counterexample trace event extraction with prefix+tail retention.
//!
//! Keeps up to `TRACE_PREFIX_BUDGET` early events (root symbolic inputs) plus
//! up to `TRACE_TAIL_BUDGET` trailing events (the actual failing statement and
//! failing variables) so long loops never truncate the failure tail.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const MAX_TRACE_EVENTS: usize = 8192;
pub const TRACE_PREFIX_BUDGET: usize = 1024;
pub const TRACE_TAIL_BUDGET: usize = MAX_TRACE_EVENTS - TRACE_PREFIX_BUDGET;

pub const StepType = enum {
    assignment,
    @"function-call",
    @"function-return",
    failure,
    @"location-only",
    output,
    other,
};

pub const TraceEvent = struct {
    step_type: StepType,
    file: []u8,
    function: []u8,
    line: usize,
    lhs: []u8,
    value_data: []u8,
    callee: []u8,
    reason: []u8,

    pub fn deinit(self: *TraceEvent, gpa: Allocator) void {
        gpa.free(self.file);
        gpa.free(self.function);
        gpa.free(self.lhs);
        gpa.free(self.value_data);
        gpa.free(self.callee);
        gpa.free(self.reason);
    }
};

pub const RawSourceLoc = struct {
    file: []const u8 = "",
    function: []const u8 = "",
    line: usize = 0,
};

pub fn extractSourceLocation(obj: std.json.ObjectMap) RawSourceLoc {
    const loc_val = obj.get("sourceLocation") orelse return .{};
    if (loc_val != .object) return .{};
    return .{
        .file = getString(loc_val.object, "file") orelse "",
        .function = getString(loc_val.object, "function") orelse "",
        .line = parseLineNumber(loc_val.object.get("line")),
    };
}

pub fn extractTrace(
    gpa: Allocator,
    steps: []const std.json.Value,
    out: *std.ArrayList(TraceEvent),
) Allocator.Error!void {
    return extractTraceBounded(
        gpa,
        steps,
        out,
        TRACE_PREFIX_BUDGET,
        TRACE_TAIL_BUDGET,
    );
}

fn extractTraceBounded(
    gpa: Allocator,
    steps: []const std.json.Value,
    out: *std.ArrayList(TraceEvent),
    prefix_budget: usize,
    tail_budget: usize,
) Allocator.Error!void {
    var prefix_end: usize = 0;
    for (steps, 0..) |step, idx| {
        prefix_end = idx + 1;
        if (try parseTraceEvent(gpa, step)) |ev| {
            var owned = ev;
            errdefer owned.deinit(gpa);
            try out.append(gpa, owned);
            if (out.items.len >= prefix_budget) break;
        }
    }
    if (prefix_end >= steps.len) return;

    var tail: std.ArrayList(TraceEvent) = .empty;
    defer {
        for (tail.items) |*ev| ev.deinit(gpa);
        tail.deinit(gpa);
    }

    var rev_idx: usize = steps.len;
    while (rev_idx > prefix_end) {
        rev_idx -= 1;
        if (try parseTraceEvent(gpa, steps[rev_idx])) |ev| {
            var owned = ev;
            errdefer owned.deinit(gpa);
            try tail.append(gpa, owned);
            if (tail.items.len >= tail_budget) break;
        }
    }

    std.mem.reverse(TraceEvent, tail.items);
    try out.ensureUnusedCapacity(gpa, tail.items.len);
    for (tail.items) |ev| {
        out.appendAssumeCapacity(ev);
    }
    tail.items.len = 0;
}

fn parseTraceEvent(
    gpa: Allocator,
    step: std.json.Value,
) Allocator.Error!?TraceEvent {
    if (step != .object) return null;
    const step_str = getString(step.object, "stepType") orelse return null;
    const st = std.meta.stringToEnum(StepType, step_str) orelse .other;
    if (st == .other or st == .output or st == .@"location-only") return null;

    const lhs = getString(step.object, "lhs") orelse "";
    if (st == .assignment and isNoiseLhs(lhs)) return null;

    const loc = extractSourceLocation(step.object);

    var val_data: []const u8 = "";
    if (step.object.get("value")) |v| {
        if (v == .object) {
            val_data = getString(v.object, "data") orelse "";
        }
    }

    var callee: []const u8 = "";
    if (step.object.get("function")) |fn_val| {
        if (fn_val == .object) {
            callee = getString(fn_val.object, "displayName") orelse
                getString(fn_val.object, "identifier") orelse "";
        }
    }

    const reason = getString(step.object, "reason") orelse "";

    const dup_file = try gpa.dupe(u8, loc.file);
    errdefer gpa.free(dup_file);
    const dup_fn = try gpa.dupe(u8, loc.function);
    errdefer gpa.free(dup_fn);
    const dup_lhs = try gpa.dupe(u8, lhs);
    errdefer gpa.free(dup_lhs);
    const dup_val = try gpa.dupe(u8, val_data);
    errdefer gpa.free(dup_val);
    const dup_callee = try gpa.dupe(u8, callee);
    errdefer gpa.free(dup_callee);
    const dup_reason = try gpa.dupe(u8, reason);
    errdefer gpa.free(dup_reason);

    return .{
        .step_type = st,
        .file = dup_file,
        .function = dup_fn,
        .line = loc.line,
        .lhs = dup_lhs,
        .value_data = dup_val,
        .callee = dup_callee,
        .reason = dup_reason,
    };
}

pub fn isNoiseLhs(lhs: []const u8) bool {
    return std.mem.startsWith(u8, lhs, "__anon_") or
        std.mem.startsWith(u8, lhs, "__CPROVER_") or
        std.mem.startsWith(u8, lhs, "goto_symex$") or
        std.mem.startsWith(u8, lhs, "return_value_") or
        std.mem.startsWith(u8, lhs, "tmp_");
}

pub fn getString(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const val = obj.get(key) orelse return null;
    return if (val == .string) val.string else null;
}

pub fn parseUsize(val: std.json.Value) ?usize {
    return switch (val) {
        .integer => |n| if (n >= 0) @intCast(n) else null,
        .string => |s| std.fmt.parseInt(usize, s, 10) catch null,
        else => null,
    };
}

fn parseLineNumber(maybe_val: ?std.json.Value) usize {
    const val = maybe_val orelse return 0;
    return parseUsize(val) orelse 0;
}

test "extractTraceBounded retains both early prefix and failing tail" {
    var safe = std.heap.SafeAllocator.init(std.heap.page_allocator, .{});
    {
        const gpa = safe.allocator();
        const json_steps =
            \\[
            \\  {"stepType": "assignment", "lhs": "first_in",
            \\   "value": {"data": "1"},
            \\   "sourceLocation": {"file": "a.c", "function": "f",
            \\                      "line": "1"}},
            \\  {"stepType": "assignment", "lhs": "mid_1",
            \\   "value": {"data": "2"},
            \\   "sourceLocation": {"file": "a.c", "function": "f",
            \\                      "line": "2"}},
            \\  {"stepType": "assignment", "lhs": "mid_2",
            \\   "value": {"data": "3"},
            \\   "sourceLocation": {"file": "a.c", "function": "f",
            \\                      "line": "3"}},
            \\  {"stepType": "assignment", "lhs": "tail_var",
            \\   "value": {"data": "255"},
            \\   "sourceLocation": {"file": "a.c", "function": "f",
            \\                      "line": "19"}},
            \\  {"stepType": "failure", "reason": "overflow",
            \\   "sourceLocation": {"file": "a.c", "function": "f",
            \\                      "line": "19"}}
            \\]
        ;
        var parsed = try std.json.parseFromSlice(
            std.json.Value,
            gpa,
            json_steps,
            .{},
        );
        defer parsed.deinit();

        var out: std.ArrayList(TraceEvent) = .empty;
        defer {
            for (out.items) |*ev| ev.deinit(gpa);
            out.deinit(gpa);
        }

        try extractTraceBounded(gpa, parsed.value.array.items, &out, 1, 2);
        try std.testing.expectEqual(@as(usize, 3), out.items.len);
        try std.testing.expectEqualStrings("first_in", out.items[0].lhs);
        try std.testing.expectEqualStrings("tail_var", out.items[1].lhs);
        try std.testing.expectEqual(StepType.failure, out.items[2].step_type);
        try std.testing.expectEqual(@as(usize, 19), out.items[2].line);
    }
    try std.testing.expectEqual(@as(usize, 0), safe.deinit());
}

test {
    std.testing.refAllDecls(@This());
}
