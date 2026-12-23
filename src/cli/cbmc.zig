//! Strict CBMC `--json-ui` verification and `--cover cover` parser.
//!
//! Uses `enum` + `std.meta.stringToEnum` for all CBMC status and step tags,
//! surfaces CBMC `ERROR` messages, tracks `no-body` failures separately, and
//! delegates prefix+tail trace extraction to `cbmc/trace.zig`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const trace_mod = @import("cbmc/trace.zig");

pub const trace = trace_mod;
pub const TraceEvent = trace_mod.TraceEvent;
pub const MAX_UNSAT_GOALS: usize = 256;

pub const ProverStatus = enum {
    success,
    failure,
    @"error",
    unknown,
};

pub const PropStatus = enum {
    SUCCESS,
    FAILURE,
    UNKNOWN,
    ERROR,
};

pub const CoverGoalStatus = enum {
    satisfied,
    failed,
    unknown,
};

pub const MessageType = enum {
    ERROR,
    WARNING,
    STATUS,
    OTHER,
};

pub const VerifyParseResult = struct {
    prover_status: ProverStatus = .unknown,
    total_properties: usize = 0,
    failed_count: usize = 0,
    has_first_failure: bool = false,
    has_no_body: bool = false,
    first_property: []u8 = &.{},
    first_description: []u8 = &.{},
    first_no_body_property: []u8 = &.{},
    first_no_body_description: []u8 = &.{},
    error_message: []u8 = &.{},
    trace: std.ArrayList(TraceEvent) = .empty,

    pub fn deinit(self: *VerifyParseResult, gpa: Allocator) void {
        if (self.first_property.len > 0) gpa.free(self.first_property);
        if (self.first_description.len > 0) gpa.free(self.first_description);
        if (self.first_no_body_property.len > 0) {
            gpa.free(self.first_no_body_property);
        }
        if (self.first_no_body_description.len > 0) {
            gpa.free(self.first_no_body_description);
        }
        if (self.error_message.len > 0) gpa.free(self.error_message);
        for (self.trace.items) |*ev| ev.deinit(gpa);
        self.trace.deinit(gpa);
    }
};

pub const UnsatGoal = struct {
    goal_id: []u8,
    description: []u8,
    file: []u8,
    function: []u8,
    line: usize,

    pub fn deinit(self: *UnsatGoal, gpa: Allocator) void {
        gpa.free(self.goal_id);
        gpa.free(self.description);
        gpa.free(self.file);
        gpa.free(self.function);
    }
};

pub const CoverParseResult = struct {
    covered: usize = 0,
    total: usize = 0,
    error_message: []u8 = &.{},
    unsatisfied: std.ArrayList(UnsatGoal) = .empty,

    pub fn deinit(self: *CoverParseResult, gpa: Allocator) void {
        if (self.error_message.len > 0) gpa.free(self.error_message);
        for (self.unsatisfied.items) |*g| g.deinit(gpa);
        self.unsatisfied.deinit(gpa);
    }
};

pub const ParseError = error{
    InvalidCbmcJson,
    MissingCoverSummary,
    OutOfMemory,
};

pub fn parseVerifyJson(
    gpa: Allocator,
    json_bytes: []const u8,
) ParseError!VerifyParseResult {
    var parsed = std.json.parseFromSlice(
        std.json.Value,
        gpa,
        json_bytes,
        .{},
    ) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidCbmcJson,
    };
    defer parsed.deinit();

    if (parsed.value != .array) return error.InvalidCbmcJson;

    var out: VerifyParseResult = .{};
    errdefer out.deinit(gpa);

    for (parsed.value.array.items) |item| {
        if (item != .object) continue;
        try captureErrorMessage(gpa, item.object, &out.error_message);
        if (item.object.get("cProverStatus")) |st_val| {
            if (st_val == .string) {
                out.prover_status = std.meta.stringToEnum(
                    ProverStatus,
                    st_val.string,
                ) orelse .unknown;
            }
        }
        if (item.object.get("result")) |res_val| {
            if (res_val != .array) continue;
            for (res_val.array.items) |prop_val| {
                if (prop_val != .object) continue;
                try processProperty(gpa, prop_val.object, &out);
            }
        }
    }

    return out;
}

fn captureErrorMessage(
    gpa: Allocator,
    obj: std.json.ObjectMap,
    dst: *[]u8,
) ParseError!void {
    if (dst.*.len > 0) return;
    const msg_type_str = trace_mod.getString(obj, "messageType") orelse return;
    const msg_type = std.meta.stringToEnum(MessageType, msg_type_str) orelse
        .OTHER;
    if (msg_type != .ERROR) return;
    const text = trace_mod.getString(obj, "messageText") orelse return;
    const trimmed = std.mem.trim(u8, text, " \t\r\n");
    if (trimmed.len == 0) return;
    dst.* = try gpa.dupe(u8, trimmed);
}

fn processProperty(
    gpa: Allocator,
    obj: std.json.ObjectMap,
    out: *VerifyParseResult,
) ParseError!void {
    out.total_properties += 1;
    const status_str = trace_mod.getString(obj, "status") orelse "";
    const status = std.meta.stringToEnum(PropStatus, status_str) orelse
        .UNKNOWN;
    if (status == .SUCCESS) return;

    out.failed_count += 1;
    const prop_name = trace_mod.getString(obj, "property") orelse "unknown";
    const desc = trace_mod.getString(obj, "description") orelse
        "verification failed";

    const is_no_body = std.mem.indexOf(u8, prop_name, "no-body") != null or
        std.mem.indexOf(u8, desc, "no-body") != null;
    if (is_no_body and !out.has_no_body) {
        const nb_prop = try gpa.dupe(u8, prop_name);
        errdefer gpa.free(nb_prop);
        const nb_desc = try gpa.dupe(u8, desc);
        out.first_no_body_property = nb_prop;
        out.first_no_body_description = nb_desc;
        out.has_no_body = true;
    }

    if (!out.has_first_failure) {
        {
            const dup_prop = try gpa.dupe(u8, prop_name);
            errdefer gpa.free(dup_prop);
            const dup_desc = try gpa.dupe(u8, desc);
            out.first_property = dup_prop;
            out.first_description = dup_desc;
            out.has_first_failure = true;
        }
        if (obj.get("trace")) |trace_val| {
            if (trace_val == .array) {
                try trace_mod.extractTrace(
                    gpa,
                    trace_val.array.items,
                    &out.trace,
                );
            }
        }
    }
}

pub fn parseCoverJson(
    gpa: Allocator,
    json_bytes: []const u8,
) ParseError!CoverParseResult {
    var parsed = std.json.parseFromSlice(
        std.json.Value,
        gpa,
        json_bytes,
        .{},
    ) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidCbmcJson,
    };
    defer parsed.deinit();

    if (parsed.value != .array) return error.InvalidCbmcJson;

    var out: CoverParseResult = .{};
    errdefer out.deinit(gpa);

    var found_summary = false;
    for (parsed.value.array.items) |item| {
        if (item != .object) continue;
        try captureErrorMessage(gpa, item.object, &out.error_message);
        const goals_val = item.object.get("goals") orelse continue;
        const total_val = item.object.get("totalGoals") orelse continue;
        const covered_val = item.object.get("goalsCovered") orelse continue;
        if (goals_val != .array) return error.InvalidCbmcJson;

        out.total = trace_mod.parseUsize(total_val) orelse
            return error.InvalidCbmcJson;
        out.covered = trace_mod.parseUsize(covered_val) orelse
            return error.InvalidCbmcJson;
        found_summary = true;

        for (goals_val.array.items) |g_val| {
            if (g_val != .object) continue;
            const st_str = trace_mod.getString(g_val.object, "status") orelse
                "";
            const st = std.meta.stringToEnum(CoverGoalStatus, st_str) orelse
                .unknown;
            if (st == .satisfied) continue;
            if (out.unsatisfied.items.len >= MAX_UNSAT_GOALS) break;

            const loc = trace_mod.extractSourceLocation(g_val.object);
            const gid = trace_mod.getString(g_val.object, "goal") orelse
                "unknown";
            const gdesc = trace_mod.getString(
                g_val.object,
                "description",
            ) orelse "";

            const dup_gid = try gpa.dupe(u8, gid);
            errdefer gpa.free(dup_gid);
            const dup_desc = try gpa.dupe(u8, gdesc);
            errdefer gpa.free(dup_desc);
            const dup_file = try gpa.dupe(u8, loc.file);
            errdefer gpa.free(dup_file);
            const dup_fn = try gpa.dupe(u8, loc.function);
            errdefer gpa.free(dup_fn);

            try out.unsatisfied.append(gpa, .{
                .goal_id = dup_gid,
                .description = dup_desc,
                .file = dup_file,
                .function = dup_fn,
                .line = loc.line,
            });
        }
        break;
    }

    if (!found_summary and out.error_message.len == 0) {
        return error.MissingCoverSummary;
    }
    return out;
}

test "parseVerifyJson captures traces, no-body, empty property, and ERROR" {
    var safe = std.heap.SafeAllocator.init(std.heap.page_allocator, .{});
    {
        const gpa = safe.allocator();
        const fail_json =
            \\[
            \\  {"messageType": "ERROR", "messageText": "use --object-bits 10"},
            \\  {"result": [
            \\    {"property": "", "description": "first empty prop",
            \\     "status": "FAILURE"},
            \\    {"property": "foo.no-body", "description": "no-body for foo",
            \\     "status": "FAILURE"}
            \\  ]},
            \\  {"cProverStatus": "failure"}
            \\]
        ;

        var res = try parseVerifyJson(gpa, fail_json);
        defer res.deinit(gpa);
        try std.testing.expectEqual(ProverStatus.failure, res.prover_status);
        try std.testing.expectEqual(@as(usize, 2), res.failed_count);
        try std.testing.expect(res.has_no_body);
        try std.testing.expectEqualStrings(
            "foo.no-body",
            res.first_no_body_property,
        );
        try std.testing.expectEqualStrings(
            "use --object-bits 10",
            res.error_message,
        );
        try std.testing.expectError(
            error.InvalidCbmcJson,
            parseVerifyJson(gpa, "{truncated"),
        );
    }
    try std.testing.expectEqual(@as(usize, 0), safe.deinit());
}

test "parseVerifyJson and parseCoverJson have zero OOM leaks" {
    const verify_json =
        \\[
        \\  {"result": [
        \\    {"property": "p", "description": "d", "status": "FAILURE",
        \\     "trace": [
        \\       {"stepType": "assignment", "lhs": "t0",
        \\        "value": {"data": "42"},
        \\        "sourceLocation": {"file": "a.c", "function": "f",
        \\                           "line": "9"}}
        \\     ]}
        \\  ]},
        \\  {"cProverStatus": "failure"}
        \\]
    ;
    const cov_json =
        \\[
        \\  {"goals": [
        \\    {"goal": "g1", "description": "c1", "status": "failed",
        \\     "sourceLocation": {"file": "a.c", "function": "f", "line": "42"}}
        \\  ], "goalsCovered": 0, "totalGoals": 1}
        \\]
    ;

    var fail_idx: usize = 0;
    while (fail_idx < 32) : (fail_idx += 1) {
        var safe = std.heap.SafeAllocator.init(std.heap.page_allocator, .{});
        {
            var failing = std.testing.FailingAllocator.init(
                safe.allocator(),
                .{ .fail_index = fail_idx },
            );
            if (parseVerifyJson(failing.allocator(), verify_json)) |v| {
                var owned = v;
                owned.deinit(failing.allocator());
            } else |_| {}
            var failing2 = std.testing.FailingAllocator.init(
                safe.allocator(),
                .{ .fail_index = fail_idx },
            );
            if (parseCoverJson(failing2.allocator(), cov_json)) |c| {
                var owned_c = c;
                owned_c.deinit(failing2.allocator());
            } else |_| {}
        }
        try std.testing.expectEqual(@as(usize, 0), safe.deinit());
    }
}

test {
    std.testing.refAllDecls(@This());
    _ = @import("cbmc/trace.zig");
}
