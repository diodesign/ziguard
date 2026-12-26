//! Correlates CBMC counterexample trace assignments with Zig variable names.
//!
//! Uses Zig's `-ofmt=c` `/* dbg_var_val:<name> */` and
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
        if (isPaddingLhs(ev.lhs)) continue;
        if (!verbose and isCbmcSsaValue(ev.value_data)) continue;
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
                lhsFieldSuffix(ev.lhs),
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
    suffix: []const u8,
) ![]u8 {
    if (cur_fn.len == 0 or std.mem.eql(u8, cur_fn, root_fn)) {
        return try gpa.print("{s}{s}", .{ zig_name, suffix });
    }
    const short_fn = stripZigMangledSuffix(cur_fn);
    return try gpa.print("{s}.{s}{s}", .{ short_fn, zig_name, suffix });
}

pub fn lhsFieldSuffix(lhs: []const u8) []const u8 {
    const idx = std.mem.indexOfAny(u8, lhs, ".[") orelse return "";
    return lhs[idx..];
}

pub fn isPaddingLhs(lhs: []const u8) bool {
    return std.mem.indexOf(u8, lhs, "$pad") != null;
}

fn isSsaIdentChar(ch: u8) bool {
    return (ch >= 'a' and ch <= 'z') or
        (ch >= 'A' and ch <= 'Z') or
        (ch >= '0' and ch <= '9') or
        ch == '_';
}

/// Detects raw CBMC SSA pointer frame names such as `t5!0@1` or `t2!0@5`.
pub fn isCbmcSsaValue(raw: []const u8) bool {
    for (raw, 0..) |ch, i| {
        if (ch != '!' or i == 0 or !isSsaIdentChar(raw[i - 1])) continue;
        var pos = i + 1;
        const d1_start = pos;
        while (pos < raw.len and raw[pos] >= '0' and raw[pos] <= '9') {
            pos += 1;
        }
        if (pos == d1_start or pos >= raw.len or raw[pos] != '@') continue;
        pos += 1;
        if (pos < raw.len and raw[pos] >= '0' and raw[pos] <= '9') {
            return true;
        }
    }
    return false;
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
    if (trimmed.len > 1 and trimmed[0] == '-') {
        if (std.fmt.parseInt(i64, trimmed, 10)) |snum| {
            return try gpa.print("{d}", .{snum});
        } else |_| {}
    }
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

test "struct fields preserve suffixes and hide padding and SSA temps" {
    var safe = std.heap.SafeAllocator.init(std.heap.page_allocator, .{});
    {
        const gpa = safe.allocator();
        const c_src =
            \\void proof_r(void) {
            \\ t0 = lib_any();
            \\ /* dbg_var_val:region */
            \\ t6 = (struct S const *)&t5;
            \\ /* dbg_var_val:parts */
            \\ t7 = -128l;
            \\ /* dbg_var_val:delta */
            \\}
        ;
        var trace = [_]cbmc.TraceEvent{
            .{
                .step_type = .assignment,
                .file = @constCast("/tmp/r.c"),
                .function = @constCast("proof_r"),
                .line = 2,
                .lhs = @constCast("t0.base"),
                .value_data = @constCast("4096ul"),
                .callee = @constCast(""),
                .reason = @constCast(""),
            },
            .{
                .step_type = .assignment,
                .file = @constCast("/tmp/r.c"),
                .function = @constCast("proof_r"),
                .line = 2,
                .lhs = @constCast("t0.len"),
                .value_data = @constCast("64ul"),
                .callee = @constCast(""),
                .reason = @constCast(""),
            },
            .{
                .step_type = .assignment,
                .file = @constCast("/tmp/r.c"),
                .function = @constCast("proof_r"),
                .line = 2,
                .lhs = @constCast("t0.$pad2"),
                .value_data = @constCast("0"),
                .callee = @constCast(""),
                .reason = @constCast(""),
            },
            .{
                .step_type = .assignment,
                .file = @constCast("/tmp/r.c"),
                .function = @constCast("proof_r"),
                .line = 4,
                .lhs = @constCast("t6"),
                .value_data = @constCast("t5!0@1"),
                .callee = @constCast(""),
                .reason = @constCast(""),
            },
            .{
                .step_type = .assignment,
                .file = @constCast("/tmp/r.c"),
                .function = @constCast("proof_r"),
                .line = 6,
                .lhs = @constCast("t7"),
                .value_data = @constCast("-128l"),
                .callee = @constCast(""),
                .reason = @constCast(""),
            },
        };
        var vars = try extractCounterexampleVars(
            gpa,
            c_src,
            "/tmp/r.c",
            "proof_r",
            &trace,
            false,
        );
        defer {
            for (vars.items) |*v| v.deinit(gpa);
            vars.deinit(gpa);
        }
        try std.testing.expectEqual(@as(usize, 3), vars.items.len);
        try std.testing.expectEqualStrings("region.base", vars.items[0].name);
        try std.testing.expectEqualStrings(
            "4096 (0x1000)",
            vars.items[0].value,
        );
        try std.testing.expectEqualStrings("region.len", vars.items[1].name);
        try std.testing.expectEqualStrings("64 (0x40)", vars.items[1].value);
        try std.testing.expectEqualStrings("delta", vars.items[2].name);
        try std.testing.expectEqualStrings("-128", vars.items[2].value);

        try std.testing.expect(isCbmcSsaValue("t5!0@1"));
        try std.testing.expect(isCbmcSsaValue("t2!0@5 + 4"));
        try std.testing.expect(!isCbmcSsaValue("42"));
        try std.testing.expect(!isCbmcSsaValue("hello!"));
        try std.testing.expect(!isCbmcSsaValue("!0@1"));
    }
    try std.testing.expectEqual(@as(usize, 0), safe.deinit());
}

test {
    std.testing.refAllDecls(@This());
    _ = @import("counterexample/assert_msg.zig");
}
