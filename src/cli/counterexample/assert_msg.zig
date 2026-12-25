//! Custom `ziguard.assert(cond, msg)` literal extraction from emitted C.
//!
//! Resolves string literals passed to `ziguard_assert` from Zig 0.17.0
//! `-ofmt=c` anonymous `__anon_N` tables while rejecting dynamic slices,
//! offset sub-slices (`&__anon_N + k` / `[k]`), and non-UTF-8 byte payloads.

const std = @import("std");
const Allocator = std.mem.Allocator;
const cbmc = @import("../cbmc.zig");
const source_map = @import("../source_map.zig");
const proc = @import("../pipeline/process.zig");

const MAX_ASSERT_MSG_BYTES: usize = 256;

/// Resolves the custom Zig string literal passed to `ziguard.assert(cond, msg)`
/// from the emitted C file when a `ziguard_assert` check fails.
/// Returns `null` if `msg` is dynamic, offset-sliced, or non-UTF-8.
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

    var tail = text[end..];
    if (std.mem.startsWith(u8, tail, ".array")) {
        tail = tail[".array".len..];
    }
    if (tail.len > 0 and tail[0] == '[') {
        if (isZeroIndexTail(tail)) |after_bracket| {
            tail = after_bracket;
        } else {
            return null;
        }
    }
    while (tail.len > 0 and
        (tail[0] == ' ' or tail[0] == '\t' or tail[0] == ')'))
    {
        tail = tail[1..];
    }
    if (tail.len > 0 and (tail[0] == '+' or tail[0] == '-' or tail[0] == '[')) {
        return null;
    }
    return text[start..end];
}

fn isZeroIndexTail(tail: []const u8) ?[]const u8 {
    if (tail.len < 3 or tail[0] != '[' or tail[1] != '0') return null;
    var pos: usize = 2;
    while (pos < tail.len and
        (tail[pos] == 'u' or tail[pos] == 'l' or
            tail[pos] == 'U' or tail[pos] == 'L'))
    {
        pos += 1;
    }
    if (pos >= tail.len or tail[pos] != ']') return null;
    return tail[pos + 1 ..];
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

    // Decode up to 3 extra bytes past the cap so `truncateUtf8` can step back
    // cleanly if a multi-byte UTF-8 sequence straddles `MAX_ASSERT_MSG_BYTES`.
    const decode_limit = MAX_ASSERT_MSG_BYTES + 3;
    var idx: usize = 0;
    while (idx < raw.len and out.items.len < decode_limit) : (idx += 1) {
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
                'n', 't' => ' ',
                'a', 'b', 'f', 'r', 'v' => continue,
                '"' => '"',
                '\'' => '\'',
                '\\' => '\\',
                '?' => '?',
                else => continue,
            };
            try out.append(gpa, decoded);
            continue;
        }
        if (ch < 0x20 or ch == 0x7f) continue;
        try out.append(gpa, ch);
    }

    if (out.items.len > MAX_ASSERT_MSG_BYTES) {
        out.items.len = proc.truncateUtf8(out.items, MAX_ASSERT_MSG_BYTES).len;
    }
    if (out.items.len == 0 or !std.unicode.utf8ValidateSlice(out.items)) {
        out.deinit(gpa);
        return null;
    }
    return try out.toOwnedSlice(gpa);
}

fn makeMsgPtrEvent(val: []const u8) cbmc.TraceEvent {
    return .{
        .step_type = .assignment,
        .file = @constCast("shim/cbmc.h"),
        .function = @constCast("ziguard_assert"),
        .line = 140,
        .lhs = @constCast("msg_ptr"),
        .value_data = @constCast(val),
        .callee = @constCast(""),
        .reason = @constCast(""),
    };
}

test "extractAssertMessage handles UTF-8, truncation, offsets, and controls" {
    var safe = std.heap.SafeAllocator.init(std.heap.page_allocator, .{});
    {
        const gpa = safe.allocator();
        const pad: [255]u8 = @splat('a');
        const assert_c =
            "static struct arr_13s const __anon_42 = {\"sum must wrap\"};\n" ++
            "static struct arr_10s const __anon_99 = {\"caf\\303\\251!\"};\n" ++
            "static struct arr_4s const __anon_77 = {\"\\377\"};\n" ++
            "static struct arr_8s const __anon_88 = {\"x\\a\\b\\f\\vy\"};\n" ++
            "static struct arr_257s const __anon_55 = {\"" ++ &pad ++
            "\\303\\251\"};\n" ++
            "void proof_a(void) {\n" ++
            " ziguard_assert(t0, ((uint8_t const *)&__anon_42), 13ul);\n" ++
            " ziguard_assert(t1, ((uint8_t const *)&__anon_42 + 7), 6ul);\n" ++
            "}\n";

        var ok_trace = [_]cbmc.TraceEvent{makeMsgPtrEvent("__anon_42.array")};
        const msg = (try extractAssertMessage(
            gpa,
            assert_c,
            "/tmp/demo.c",
            &ok_trace,
        )).?;
        defer gpa.free(msg);
        try std.testing.expectEqualStrings("sum must wrap", msg);

        // Dynamic message after passing literal must not inherit earlier msg.
        var dyn_trace = [_]cbmc.TraceEvent{
            ok_trace[0],
            makeMsgPtrEvent("buf!0@1"),
        };
        try std.testing.expect((try extractAssertMessage(
            gpa,
            assert_c,
            "/tmp/demo.c",
            &dyn_trace,
        )) == null);

        // Offset sub-slice must return null rather than printing full literal.
        var off_trace = [_]cbmc.TraceEvent{.{
            .step_type = .assignment,
            .file = @constCast("/tmp/demo.c"),
            .function = @constCast("proof_a"),
            .line = 8,
            .lhs = @constCast("t1"),
            .value_data = @constCast("0"),
            .callee = @constCast(""),
            .reason = @constCast(""),
        }};
        try std.testing.expect((try extractAssertMessage(
            gpa,
            assert_c,
            "/tmp/demo.c",
            &off_trace,
        )) == null);
        try std.testing.expect(
            extractAnonIdent("&__anon_42.array[7l]") == null,
        );
        try std.testing.expectEqualStrings(
            "__anon_42",
            extractAnonIdent("&__anon_42.array[0l]").?,
        );

        // Valid UTF-8 octal escape decodes cleanly.
        var utf8_trace = [_]cbmc.TraceEvent{makeMsgPtrEvent("__anon_99.array")};
        const utf8_msg = (try extractAssertMessage(
            gpa,
            assert_c,
            "/tmp/demo.c",
            &utf8_trace,
        )).?;
        defer gpa.free(utf8_msg);
        try std.testing.expectEqualStrings("café!", utf8_msg);

        // Invalid raw UTF-8 byte returns null rather than breaking JSON.
        var bad_utf8 = [_]cbmc.TraceEvent{makeMsgPtrEvent("__anon_77.array")};
        try std.testing.expect((try extractAssertMessage(
            gpa,
            assert_c,
            "/tmp/demo.c",
            &bad_utf8,
        )) == null);

        // Control escapes \a \b \f \v are stripped cleanly.
        var ctrl_trace = [_]cbmc.TraceEvent{makeMsgPtrEvent("__anon_88.array")};
        const ctrl_msg = (try extractAssertMessage(
            gpa,
            assert_c,
            "/tmp/demo.c",
            &ctrl_trace,
        )).?;
        defer gpa.free(ctrl_msg);
        try std.testing.expectEqualStrings("xy", ctrl_msg);

        // Multi-byte UTF-8 straddling the 256-byte cap truncates cleanly.
        var trunc_trace = [_]cbmc.TraceEvent{
            makeMsgPtrEvent("__anon_55.array"),
        };
        const trunc_msg = (try extractAssertMessage(
            gpa,
            assert_c,
            "/tmp/demo.c",
            &trunc_trace,
        )).?;
        defer gpa.free(trunc_msg);
        try std.testing.expectEqual(@as(usize, 255), trunc_msg.len);
        try std.testing.expect(std.unicode.utf8ValidateSlice(trunc_msg));
    }
    try std.testing.expectEqual(@as(usize, 0), safe.deinit());
}

test {
    std.testing.refAllDecls(@This());
}
