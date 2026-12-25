//! Correlates CBMC counterexample trace assignments with Zig variable names.
//!
//! Uses Zig 0.17.0 `-ofmt=c` `/* dbg_var_val:<name> */` and
//! `/* dbg_var_ptr:<name> */` comments while verifying the C LHS matches the
//! trace step so call-argument assignments are never misattributed.

const std = @import("std");
const Allocator = std.mem.Allocator;
const cbmc = @import("cbmc.zig");
const source_map = @import("source_map.zig");

pub const MAX_COUNTEREXAMPLE_VARS: usize = 32;
const MAX_ASSERT_MSG_BYTES: usize = 256;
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
    if (!std.mem.startsWith(u8, trimmed, root_lhs)) return false;
    const rest = std.mem.trimStart(u8, trimmed[root_lhs.len..], " \t");
    if (rest.len == 0) return false;
    return rest[0] == '=' or rest[0] == '.' or rest[0] == '[';
}

/// Resolves the custom Zig string literal passed to `ziguard.assert(cond, msg)`
/// from the emitted C file when a `ziguard_assert` check fails.
/// Returns `null` if `msg` is dynamic or cannot be recovered cleanly.
pub fn extractAssertMessage(
    gpa: Allocator,
    c_text: []const u8,
    c_path: []const u8,
    trace: []const cbmc.TraceEvent,
) !?[]u8 {
    var anon_sym: ?[]const u8 = null;
    var saw_assert_msg_ptr = false;

    var i: usize = trace.len;
    while (i > 0) {
        i -= 1;
        const ev = trace[i];
        if (ev.step_type == .assignment and
            std.mem.eql(u8, ev.function, "ziguard_assert") and
            std.mem.eql(u8, ev.lhs, "msg_ptr"))
        {
            // Stop unconditionally on the innermost failing `ziguard_assert`
            // frame so a dynamic/runtime message never falls back to an
            // earlier passing assertion's string literal.
            saw_assert_msg_ptr = true;
            anon_sym = extractAnonIdent(ev.value_data);
            break;
        }
    }

    if (saw_assert_msg_ptr and anon_sym == null) return null;

    var c_lines: std.ArrayList([]const u8) = .empty;
    defer c_lines.deinit(gpa);
    if (!saw_assert_msg_ptr) {
        try source_map.splitLines(gpa, c_text, &c_lines);
        var j: usize = trace.len;
        while (j > 0) {
            j -= 1;
            const ev = trace[j];
            if (ev.line == 0 or ev.line > c_lines.items.len) continue;
            if (!source_map.isUserTraceFrame(ev.file, ev.function, c_path)) {
                continue;
            }
            const line = c_lines.items[ev.line - 1];
            if (std.mem.indexOf(u8, line, "ziguard_assert(") == null) continue;
            anon_sym = extractAnonIdent(line);
            break;
        }
    }

    const sym = anon_sym orelse return null;
    return try lookupAnonCString(gpa, c_text, sym);
}

fn extractAnonIdent(text: []const u8) ?[]const u8 {
    const start = std.mem.indexOf(u8, text, "__anon_") orelse return null;
    var end = start + "__anon_".len;
    while (end < text.len and text[end] >= '0' and text[end] <= '9') {
        end += 1;
    }
    if (end == start + "__anon_".len) return null;
    return text[start..end];
}

fn lookupAnonCString(
    gpa: Allocator,
    c_text: []const u8,
    sym: []const u8,
) !?[]u8 {
    const marker = try gpa.print("const {s} = {{\"", .{sym});
    defer gpa.free(marker);
    const pos = std.mem.indexOf(u8, c_text, marker) orelse return null;
    const raw = c_text[pos + marker.len ..];

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);

    var idx: usize = 0;
    while (idx < raw.len and
        out.items.len < MAX_ASSERT_MSG_BYTES) : (idx += 1)
    {
        const ch = raw[idx];
        if (ch == '"') break;
        if (ch == '\\' and idx + 1 < raw.len) {
            idx += 1;
            const esc = raw[idx];
            if (esc >= '0' and esc <= '7') {
                var val: u16 = esc - '0';
                var oct_digits: usize = 1;
                while (oct_digits < 3 and idx + 1 < raw.len and
                    raw[idx + 1] >= '0' and raw[idx + 1] <= '7')
                {
                    idx += 1;
                    val = val * 8 + (raw[idx] - '0');
                    oct_digits += 1;
                }
                if (val >= 0x20 and val <= 0xff and val != 0x7f) {
                    try out.append(gpa, @intCast(val));
                }
                continue;
            }
            const decoded: u8 = switch (esc) {
                'n' => ' ',
                'r' => continue,
                't' => ' ',
                '"' => '"',
                '\\' => '\\',
                else => esc,
            };
            try out.append(gpa, decoded);
            continue;
        }
        if (ch < 0x20 or ch == 0x7f) continue;
        try out.append(gpa, ch);
    }

    if (out.items.len == 0) {
        out.deinit(gpa);
        return null;
    }
    return try out.toOwnedSlice(gpa);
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

        const assert_c =
            \\static struct arr_13s const __anon_42 = {"sum must wrap"};
            \\static struct arr_10s const __anon_99 = {"caf\303\251!"};
            \\void proof_a(void) {
            \\ ziguard_assert(t0, ((uint8_t const *)&__anon_42), 13ul);
            \\ ziguard_assert(t1, t_dyn, 4ul);
            \\}
        ;
        var assert_trace = [_]cbmc.TraceEvent{
            .{
                .step_type = .assignment,
                .file = @constCast("shim/cbmc.h"),
                .function = @constCast("ziguard_assert"),
                .line = 140,
                .lhs = @constCast("msg_ptr"),
                .value_data = @constCast("__anon_42.array"),
                .callee = @constCast(""),
                .reason = @constCast(""),
            },
        };
        const msg = (try extractAssertMessage(
            gpa,
            assert_c,
            "/tmp/demo.c",
            &assert_trace,
        )).?;
        defer gpa.free(msg);
        try std.testing.expectEqualStrings("sum must wrap", msg);

        var dyn_after_pass = [_]cbmc.TraceEvent{
            assert_trace[0],
            .{
                .step_type = .assignment,
                .file = @constCast("shim/cbmc.h"),
                .function = @constCast("ziguard_assert"),
                .line = 140,
                .lhs = @constCast("msg_ptr"),
                .value_data = @constCast("buf!0@1"),
                .callee = @constCast(""),
                .reason = @constCast(""),
            },
        };
        try std.testing.expect((try extractAssertMessage(
            gpa,
            assert_c,
            "/tmp/demo.c",
            &dyn_after_pass,
        )) == null);

        var utf8_trace = [_]cbmc.TraceEvent{
            .{
                .step_type = .assignment,
                .file = @constCast("shim/cbmc.h"),
                .function = @constCast("ziguard_assert"),
                .line = 140,
                .lhs = @constCast("msg_ptr"),
                .value_data = @constCast("__anon_99.array"),
                .callee = @constCast(""),
                .reason = @constCast(""),
            },
        };
        const utf8_msg = (try extractAssertMessage(
            gpa,
            assert_c,
            "/tmp/demo.c",
            &utf8_trace,
        )).?;
        defer gpa.free(utf8_msg);
        try std.testing.expectEqualStrings("café!", utf8_msg);
    }
    try std.testing.expectEqual(@as(usize, 0), safe.deinit());
}

test {
    std.testing.refAllDecls(@This());
}
