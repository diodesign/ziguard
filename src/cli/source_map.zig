//! Maps CBMC C-file failure locations back to original `.zig` sources.
//!
//! Supports both C `#line <N> "<file>"` directives and Zig 0.17.0 `-ofmt=c`
//! debug comments (`/* module.func */`, `/* module.Type.method */`,
//! `/* rel_line:col */`, and `/* inline:... */`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const cbmc = @import("cbmc.zig");
const idx_mod = @import("source_map/index.zig");

pub const index = idx_mod;
pub const SourceIndex = idx_mod.SourceIndex;

pub const MAX_BACKSCAN_LINES: usize = 256;

pub const MappedLocation = struct {
    file: []u8,
    line: usize,
    column: usize,
    source_line: []u8,

    pub fn deinit(self: *MappedLocation, gpa: Allocator) void {
        gpa.free(self.file);
        gpa.free(self.source_line);
    }
};

/// Resolves the innermost user-code failure location from a CBMC trace and
/// the generated C file back to original `.zig` `file:line:col`.
pub fn mapFailureFromTrace(
    gpa: Allocator,
    c_text: []const u8,
    c_path: []const u8,
    src_index: *const SourceIndex,
    trace: []const cbmc.TraceEvent,
) !?MappedLocation {
    var c_lines: std.ArrayList([]const u8) = .empty;
    defer c_lines.deinit(gpa);
    try splitLines(gpa, c_text, &c_lines);

    var failed_fn: ?[]const u8 = null;
    var i: usize = trace.len;
    while (i > 0) {
        i -= 1;
        const ev = trace[i];
        if (ev.line == 0) continue;
        if (!isUserTraceFrame(ev.file, ev.function, c_path)) continue;
        if (failed_fn) |prev_fn| {
            // Never attribute a failure to an unrelated earlier statement in
            // the same function whose innermost trace line failed to map.
            if (std.mem.eql(u8, prev_fn, ev.function)) continue;
        }

        const call_hint = try findCallerSourceHint(
            gpa,
            c_lines.items,
            c_path,
            src_index,
            trace[0..i],
            ev.function,
        );
        defer if (call_hint) |h| gpa.free(h);

        if (try mapCLineWithHint(
            gpa,
            c_lines.items,
            ev.line,
            src_index,
            call_hint,
        )) |mapped| {
            return mapped;
        }
        failed_fn = ev.function;
    }
    return null;
}

fn findCallerSourceHint(
    gpa: Allocator,
    c_lines: []const []const u8,
    c_path: []const u8,
    src_index: *const SourceIndex,
    prior_trace: []const cbmc.TraceEvent,
    target_fn: []const u8,
) !?[]u8 {
    var j: usize = prior_trace.len;
    while (j > 0) {
        j -= 1;
        const prev = prior_trace[j];
        if (prev.step_type != .@"function-call") continue;
        if (!std.mem.eql(u8, prev.callee, target_fn)) continue;
        if (prev.line == 0) continue;
        if (!isUserTraceFrame(prev.file, prev.function, c_path)) continue;
        if (try mapCLineWithHint(
            gpa,
            c_lines,
            prev.line,
            src_index,
            null,
        )) |loc| {
            var owned = loc;
            defer owned.deinit(gpa);
            if (owned.source_line.len == 0) return null;
            return try gpa.dupe(u8, owned.source_line);
        }
        return null;
    }
    return null;
}

/// Maps a 1-based C file line number to `.zig` `file:line:col` using either
/// `#line` directives or Zig `-ofmt=c` function + `/* rel:col */` comments.
pub fn mapCLine(
    gpa: Allocator,
    c_lines: []const []const u8,
    c_line: usize,
    src_index: *const SourceIndex,
) !?MappedLocation {
    return mapCLineWithHint(gpa, c_lines, c_line, src_index, null);
}

fn mapCLineWithHint(
    gpa: Allocator,
    c_lines: []const []const u8,
    c_line: usize,
    src_index: *const SourceIndex,
    caller_hint: ?[]const u8,
) !?MappedLocation {
    if (c_line == 0 or c_line > c_lines.len) return null;

    if (try mapViaHashLine(gpa, c_lines, c_line, src_index)) |loc| return loc;

    const fn_header = findEnclosingZigFnComment(c_lines, c_line) orelse
        return null;
    const rel = findNearestRelLineCol(
        c_lines,
        c_line,
        fn_header.line_idx,
    ) orelse return null;

    const resolved = idx_mod.resolveZigFunction(
        src_index,
        fn_header.comment,
        rel.rel_line,
        caller_hint,
    ) orelse return null;
    const abs_line = computeAbsoluteLine(resolved.decl_line, rel.rel_line);
    const snippet = idx_mod.getSourceLine(resolved.file.source, abs_line);

    const dup_file = try gpa.dupe(u8, resolved.file.file_path);
    errdefer gpa.free(dup_file);
    const dup_snippet = try gpa.dupe(u8, snippet);
    errdefer gpa.free(dup_snippet);

    return .{
        .file = dup_file,
        .line = abs_line,
        .column = rel.column,
        .source_line = dup_snippet,
    };
}

pub fn isUserTraceFrame(
    file: []const u8,
    function: []const u8,
    c_path: []const u8,
) bool {
    if (file.len == 0) return false;
    const same_c = std.mem.eql(u8, file, c_path) or
        std.mem.eql(
            u8,
            std.fs.path.basename(file),
            std.fs.path.basename(c_path),
        );
    if (!same_c) return false;
    if (std.mem.eql(u8, function, "ziguard_assert")) return false;
    if (std.mem.eql(u8, function, "ziguard_trap")) return false;
    if (std.mem.startsWith(u8, function, "ziguard_panic_")) return false;
    if (std.mem.startsWith(u8, function, "lib_panic_")) return false;
    if (std.mem.startsWith(u8, function, "lib_any")) return false;
    if (std.mem.startsWith(u8, function, "zig_e___CPROVER_")) return false;
    if (std.mem.startsWith(u8, function, "__CPROVER_")) return false;
    return true;
}

pub fn splitLines(
    gpa: Allocator,
    text: []const u8,
    out: *std.ArrayList([]const u8),
) !void {
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |line| {
        try out.append(gpa, line);
    }
}

fn mapViaHashLine(
    gpa: Allocator,
    c_lines: []const []const u8,
    c_line: usize,
    src_index: *const SourceIndex,
) !?MappedLocation {
    var idx = c_line - 1;
    var scanned: usize = 0;
    while (scanned < MAX_BACKSCAN_LINES) : (scanned += 1) {
        const line = std.mem.trim(u8, c_lines[idx], " \t");
        if (std.mem.startsWith(u8, line, "#line ")) {
            const rest = std.mem.trim(u8, line[6..], " \t");
            const sp = std.mem.indexOfScalar(u8, rest, ' ') orelse return null;
            const base_line = std.fmt.parseInt(usize, rest[0..sp], 10) catch
                return null;
            const file_part = std.mem.trim(u8, rest[sp + 1 ..], " \t\"");
            const delta = c_line - 1 - idx;
            const abs_line = computeAbsoluteLine(base_line, delta);
            const snippet = idx_mod.lookupSnippetByPath(
                src_index,
                file_part,
                abs_line,
            );

            const dup_file = try gpa.dupe(u8, file_part);
            errdefer gpa.free(dup_file);
            const dup_snip = try gpa.dupe(u8, snippet);
            errdefer gpa.free(dup_snip);
            return .{
                .file = dup_file,
                .line = abs_line,
                .column = 1,
                .source_line = dup_snip,
            };
        }
        if (idx == 0) break;
        idx -= 1;
    }
    return null;
}

const FnComment = struct {
    line_idx: usize,
    comment: []const u8,
};

fn findEnclosingZigFnComment(
    c_lines: []const []const u8,
    c_line: usize,
) ?FnComment {
    // Strictly bounded by c_line (decreasing to 0) so functions longer than
    // 1024 emitted C lines (e.g. unrolled `inline for`) always resolve.
    var idx = c_line - 1;
    while (true) {
        const raw = c_lines[idx];
        if (raw.len > 2 and raw[0] != ' ' and raw[0] != '\t' and
            std.mem.endsWith(u8, raw, "{"))
        {
            if (idx + 1 < c_lines.len) {
                const next = std.mem.trim(u8, c_lines[idx + 1], " \t");
                if (extractBlockComment(next)) |inner| {
                    return .{ .line_idx = idx + 1, .comment = inner };
                }
            }
            return null;
        }
        if (idx == 0) break;
        idx -= 1;
    }
    return null;
}

pub const RelLoc = struct {
    rel_line: usize,
    column: usize,
};

/// Computes the 1-based absolute `.zig` line number from a function's
/// declaration line and a 1-based relative offset without overflow or
/// underflow.
pub fn computeAbsoluteLine(decl_line: usize, rel_line: usize) usize {
    return decl_line +| (rel_line -| 1);
}

fn findNearestRelLineCol(
    c_lines: []const []const u8,
    c_line: usize,
    fn_header_idx: usize,
) ?RelLoc {
    var idx = c_line - 1;
    var skipped_inline = false;
    var candidate: ?RelLoc = null;

    var steps: usize = 0;
    while (idx > fn_header_idx and steps < MAX_BACKSCAN_LINES) : (steps += 1) {
        const trimmed = std.mem.trim(u8, c_lines[idx], " \t");
        if (isBlockBoundary(trimmed)) {
            if (candidate != null and !skipped_inline) return candidate;
        }
        if (extractBlockComment(trimmed)) |inner| {
            if (std.mem.startsWith(u8, inner, "inline:")) {
                candidate = null;
                skipped_inline = true;
            } else if (parseRelLineCol(inner)) |loc| {
                if (skipped_inline) return loc;
                if (candidate == null) candidate = loc;
            }
        }
        idx -= 1;
    }
    return candidate;
}

fn isBlockBoundary(trimmed: []const u8) bool {
    return std.mem.startsWith(u8, trimmed, "zig_block_") or
        std.mem.startsWith(u8, trimmed, "goto zig_block_");
}

fn extractBlockComment(trimmed: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, trimmed, "/*") or
        !std.mem.endsWith(u8, trimmed, "*/") or trimmed.len < 4)
    {
        return null;
    }
    return std.mem.trim(u8, trimmed[2 .. trimmed.len - 2], " \t");
}

pub fn parseRelLineCol(inner: []const u8) ?RelLoc {
    const colon = std.mem.indexOfScalar(u8, inner, ':') orelse return null;
    const rel_line = std.fmt.parseInt(usize, inner[0..colon], 10) catch
        return null;
    const column = std.fmt.parseInt(usize, inner[colon + 1 ..], 10) catch
        return null;
    if (rel_line == 0) return null;
    return .{ .rel_line = rel_line, .column = column };
}

test "mapCLine resolves nested structs, block boundaries, and maxInt safely" {
    var safe = std.heap.SafeAllocator.init(std.heap.page_allocator, .{});
    {
        const gpa = safe.allocator();
        var idx: SourceIndex = .{};
        defer idx.deinit(gpa);

        const zig_src = try gpa.dupeSentinel(
            u8,
            \\const Alpha = struct {
            \\    pub fn check(x: u32) u32 {
            \\        return x;
            \\    }
            \\};
            \\const Beta = struct {
            \\    pub fn check(x: u32) u32 {
            \\        return x + 1;
            \\    }
            \\};
            \\pub export fn proof_x() void {
            \\    empty();
            \\    unreachable;
            \\}
        ,
            0,
        );
        try idx.addSource(gpa, null, true, "examples/demo.zig", zig_src);

        const c_src =
            \\static uint32_t demo_Beta_check__1(uint32_t a0) {
            \\ /* demo.Beta.check */
            \\ /* 2:18 */
            \\ lib_panic_integerOverflow__1();
            \\}
            \\void proof_x(void) {
            \\ /* demo.proof_x */
            \\ /* 2:10 */
            \\ /* inline:demo.empty */
            \\ goto zig_block_0;
            \\zig_block_0:;
            \\ /* 3:5 */
            \\ lib_panic_reachedUnreachable__1();
            \\}
            \\static uint32_t other_compute__1(uint32_t a0) {
            \\ /* unindexed_mod.check */
            \\ /* 18446744073709551615:5 */
            \\ lib_panic_integerOverflow__1();
            \\}
        ;

        var c_lines: std.ArrayList([]const u8) = .empty;
        defer c_lines.deinit(gpa);
        try splitLines(gpa, c_src, &c_lines);

        var loc_beta = (try mapCLine(gpa, c_lines.items, 4, &idx)).?;
        defer loc_beta.deinit(gpa);
        try std.testing.expectEqual(@as(usize, 8), loc_beta.line);
        try std.testing.expectEqualStrings(
            "return x + 1;",
            loc_beta.source_line,
        );

        var loc_after_inline = (try mapCLine(gpa, c_lines.items, 13, &idx)).?;
        defer loc_after_inline.deinit(gpa);
        try std.testing.expectEqual(@as(usize, 13), loc_after_inline.line);
        try std.testing.expectEqualStrings(
            "unreachable;",
            loc_after_inline.source_line,
        );

        const unindexed = try mapCLine(gpa, c_lines.items, 18, &idx);
        try std.testing.expect(unindexed == null);

        try std.testing.expect(
            isUserTraceFrame("/tmp/a.c", "zig_parser_step__1", "/tmp/a.c"),
        );
        try std.testing.expect(
            isUserTraceFrame("/tmp/a.c", "ziguard_demo_run__2", "/tmp/a.c"),
        );
        try std.testing.expect(
            !isUserTraceFrame("/tmp/a.c", "ziguard_assert", "/tmp/a.c"),
        );
        try std.testing.expect(
            !isUserTraceFrame("/tmp/a.c", "ziguard_panic_call", "/tmp/a.c"),
        );
        try std.testing.expect(
            !isUserTraceFrame("/tmp/a.c", "zig_e___CPROVER_cover", "/tmp/a.c"),
        );
    }
    try std.testing.expectEqual(@as(usize, 0), safe.deinit());
}

test {
    std.testing.refAllDecls(@This());
    _ = @import("source_map/index.zig");
}
