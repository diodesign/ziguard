//! Correlates CBMC counterexample trace assignments with Zig variable names.
//!
//! Uses Zig 0.17.0 `-ofmt=c` `/* dbg_var_val:<name> */` and
//! `/* dbg_var_ptr:<name> */` comments while verifying the C LHS matches the
//! trace step so call-argument assignments are never misattributed.

const std = @import("std");
const Allocator = std.mem.Allocator;
const cbmc = @import("cbmc.zig");
const source_map = @import("source_map.zig");
pub const assert_msg = @import("counterexample/assert_msg.zig");

pub const extractAssertMessage = assert_msg.extractAssertMessage;

pub const MAX_COUNTEREXAMPLE_VARS: usize = 32;
const HEX_DISPLAY_MIN: u64 = 16;

pub const CounterexampleVar = struct {
    name: []u8,
    value: []u8,

    pub fn deinit(self: *CounterexampleVar, gpa: Allocator) void {
        gpa.free(self.name);
        gpa.free(self.value);
    }
};

/// Extracts concrete Zig counterexample variable assignments from a CBMC
/// trace by correlating C temporary assignments with `/* dbg_var_val: */`.
pub fn extractCounterexampleVars(
    gpa: Allocator,
    c_text: []const u8,
    c_path: []const u8,
    root_fn: []const u8,
    trace: []const cbmc.TraceEvent,
    verbose: bool,
) !std.ArrayList(CounterexampleVar) {
    var c_lines: std.ArrayList([]const u8) = .empty;
    defer c_lines.deinit(gpa);
    try source_map.splitLines(gpa, c_text, &c_lines);

    var out: std.ArrayList(CounterexampleVar) = .empty;
    errdefer {
        for (out.items) |*v| v.deinit(gpa);
        out.deinit(gpa);
    }

    for (trace) |ev| {
        if (ev.step_type != .assignment) continue;
        if (ev.lhs.len == 0 or ev.value_data.len == 0) continue;
        if (!source_map.isUserTraceFrame(ev.file, ev.function, c_path)) {
            continue;
        }

        const dbg_name = findDbgVarName(c_lines.items, ev.line, ev.lhs);
        if (dbg_name) |zig_name| {
            const label = try formatVarLabel(
                gpa,
                root_fn,
                ev.function,
                zig_name,
            );
            defer gpa.free(label);
            const clean_val = try formatCounterexampleValue(gpa, ev.value_data);
            try upsertCounterexampleVar(gpa, &out, label, clean_val);
        } else if (verbose) {
            const clean_val = try formatCounterexampleValue(gpa, ev.value_data);
            try upsertCounterexampleVar(gpa, &out, ev.lhs, clean_val);
        }
    }
    return out;
}

fn formatVarLabel(
    gpa: Allocator,
    root_fn: []const u8,
    cur_fn: []const u8,
    zig_name: []const u8,
) ![]u8 {
    if (cur_fn.len == 0 or std.mem.eql(u8, cur_fn, root_fn)) {
        return try gpa.dupe(u8, zig_name);
    }
    const short_fn = stripZigMangledSuffix(cur_fn);
    return try gpa.print("{s}.{s}", .{ short_fn, zig_name });
}

pub fn stripZigMangledSuffix(c_fn: []const u8) []const u8 {
    if (std.mem.lastIndexOf(u8, c_fn, "__")) |idx| {
        if (idx > 0) return c_fn[0..idx];
    }
    return c_fn;
}

fn upsertCounterexampleVar(
    gpa: Allocator,
    out: *std.ArrayList(CounterexampleVar),
    name: []const u8,
    owned_val: []u8,
) !void {
    errdefer gpa.free(owned_val);
    for (out.items) |*existing| {
        if (std.mem.eql(u8, existing.name, name)) {
            gpa.free(existing.value);
            existing.value = owned_val;
            return;
        }
    }
    if (out.items.len >= MAX_COUNTEREXAMPLE_VARS) {
        gpa.free(owned_val);
        return;
    }
    const dup_name = try gpa.dupe(u8, name);
    errdefer gpa.free(dup_name);
    try out.append(gpa, .{ .name = dup_name, .value = owned_val });
}

fn formatCounterexampleValue(gpa: Allocator, raw: []const u8) ![]u8 {
    var trimmed = std.mem.trim(u8, raw, " \t");
    while (trimmed.len > 1 and
        (trimmed[trimmed.len - 1] == 'u' or trimmed[trimmed.len - 1] == 'l'))
    {
        trimmed = trimmed[0 .. trimmed.len - 1];
    }
    if (std.fmt.parseInt(u64, trimmed, 10)) |num| {
        if (num >= HEX_DISPLAY_MIN) {
            return try gpa.print("{d} (0x{x})", .{ num, num });
        }
        return try gpa.print("{d}", .{num});
    } else |_| {}
    return try gpa.dupe(u8, raw);
}

fn findDbgVarName(
    c_lines: []const []const u8,
    c_line: usize,
    lhs: []const u8,
) ?[]const u8 {
    if (c_line == 0 or c_line >= c_lines.len) return null;
    if (!lineAssignsLhs(c_lines[c_line - 1], lhs)) return null;
    const next_line = std.mem.trim(u8, c_lines[c_line], " \t");
    const val_prefix = "/* dbg_var_val:";
    if (std.mem.startsWith(u8, next_line, val_prefix) and
        std.mem.endsWith(u8, next_line, "*/"))
    {
        return std.mem.trim(
            u8,
            next_line[val_prefix.len .. next_line.len - 2],
            " \t",
        );
    }
    const ptr_prefix = "/* dbg_var_ptr:";
    if (std.mem.startsWith(u8, next_line, ptr_prefix) and
        std.mem.endsWith(u8, next_line, "*/"))
    {
        return std.mem.trim(
            u8,
            next_line[ptr_prefix.len .. next_line.len - 2],
            " \t",
        );
    }
    return null;
}

pub fn lineAssignsLhs(raw_line: []const u8, lhs: []const u8) bool {
    if (lhs.len == 0) return false;
    const trimmed = std.mem.trim(u8, raw_line, " \t");
    const root_lhs = if (std.mem.indexOfAny(u8, lhs, ".[")) |idx|
        lhs[0..idx]
    else
        lhs;
    if (root_lhs.len == 0) return false;
    if (!std.mem.startsWith(u8, trimmed, root_lhs)) return false;
    const rest = std.mem.trimStart(u8, trimmed[root_lhs.len..], " \t");
    if (rest.len == 0) return false;
    return rest[0] == '=' or rest[0] == '.' or rest[0] == '[';
}

test "extractCounterexampleVars correlates dbg_var_val and avoids clobber" {
    var safe = std.heap.SafeAllocator.init(std.heap.page_allocator, .{});
    {
        const gpa = safe.allocator();
        const c_src =
            \\void proof_x(void) {
            \\ /* demo.proof_x */
            \\ t0 = lib_any();
            \\ /* dbg_var_val:addr */
            \\ t1 = lib_any();
            \\ /* dbg_var_val:alignment */
            \\ t3 = alignUp(t0, t1);
            \\ /* dbg_var_val:aligned */
            \\}
            \\static uint64_t helper__1(void) {
            \\ t0 = 99;
            \\ /* dbg_var_val:addr */
            \\}
        ;

        var trace = [_]cbmc.TraceEvent{
            .{
                .step_type = .assignment,
                .file = @constCast("/tmp/demo.c"),
                .function = @constCast("proof_x"),
                .line = 3,
                .lhs = @constCast("t0"),
                .value_data = @constCast("18446744073709547524ul"),
                .callee = @constCast(""),
                .reason = @constCast(""),
            },
            .{
                .step_type = .assignment,
                .file = @constCast("/tmp/demo.c"),
                .function = @constCast("proof_x"),
                .line = 5,
                .lhs = @constCast("t1"),
                .value_data = @constCast("4096ul"),
                .callee = @constCast(""),
                .reason = @constCast(""),
            },
            .{
                .step_type = .assignment,
                .file = @constCast("/tmp/demo.c"),
                .function = @constCast("proof_x"),
                .line = 7,
                .lhs = @constCast("a1"),
                .value_data = @constCast("4096ul"),
                .callee = @constCast(""),
                .reason = @constCast(""),
            },
            .{
                .step_type = .assignment,
                .file = @constCast("/tmp/demo.c"),
                .function = @constCast("helper__1"),
                .line = 11,
                .lhs = @constCast("t0"),
                .value_data = @constCast("99ul"),
                .callee = @constCast(""),
                .reason = @constCast(""),
            },
        };

        var vars = try extractCounterexampleVars(
            gpa,
            c_src,
            "/tmp/demo.c",
            "proof_x",
            &trace,
            false,
        );
        defer {
            for (vars.items) |*v| v.deinit(gpa);
            vars.deinit(gpa);
        }

        try std.testing.expectEqual(@as(usize, 3), vars.items.len);
        try std.testing.expectEqualStrings("addr", vars.items[0].name);
        try std.testing.expectEqualStrings(
            "18446744073709547524 (0xfffffffffffff004)",
            vars.items[0].value,
        );
        try std.testing.expectEqualStrings("alignment", vars.items[1].name);
        try std.testing.expectEqualStrings(
            "4096 (0x1000)",
            vars.items[1].value,
        );
        try std.testing.expectEqualStrings("helper.addr", vars.items[2].name);
        try std.testing.expectEqualStrings("99 (0x63)", vars.items[2].value);
        try std.testing.expect(!lineAssignsLhs("= 1;", ".foo"));
        try std.testing.expect(!lineAssignsLhs("[0] = 1;", "[0]"));
    }
    try std.testing.expectEqual(@as(usize, 0), safe.deinit());
}

test {
    std.testing.refAllDecls(@This());
    _ = @import("counterexample/assert_msg.zig");
}
