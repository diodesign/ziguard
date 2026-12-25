//! Pure C-source bloat scanning, temp-stem sanitization, and `zig env` parsing.
//!
//! Separated from process I/O in `compile.zig` so these security-critical
//! scanners remain small, self-contained, and directly verifiable by
//! `proofs/compile.zig`.

const std = @import("std");
const Allocator = std.mem.Allocator;

// Bounds sanitized temp-file stems to avoid OS filename length limits while
// preserving human-readable `.c` / `.goto` names under `/tmp/ziguard-run-*`.
pub const MAX_SAFE_STEM_LEN: usize = 64;

const COMMENT_BLOAT_MARKER = "/* debug.defaultPanic";

// Zig C-backend declarations emitted only when hosted `defaultPanic` /
// `Io.Threaded` / DWARF unwinding is pulled in instead of `ziguard.panic`.
const D_BLOAT_MARKERS = [_][]const u8{
    "debug_defaultPanic__",
    "debug_Dwarf_",
};
const S_BLOAT_MARKER = "struct Io_Threaded_";

const LexState = enum {
    normal,
    in_string,
    in_char,
    in_line_comment,
    in_block_comment,
};

pub fn parseZigEnvLibDir(env_text: []const u8) ?[]const u8 {
    const needle = ".lib_dir";
    const start = std.mem.indexOf(u8, env_text, needle) orelse return null;
    const line_end = std.mem.indexOfScalarPos(u8, env_text, start, '\n') orelse
        env_text.len;
    const line = env_text[start..line_end];
    const eq = std.mem.indexOfScalar(u8, line, '=') orelse return null;
    var pos = eq + 1;
    while (pos < line.len and (line[pos] == ' ' or line[pos] == '\t')) {
        pos += 1;
    }
    if (pos >= line.len or line[pos] != '"') return null;
    const q2 = std.mem.indexOfScalarPos(u8, line, pos + 1, '"') orelse
        return null;
    if (q2 <= pos + 1) return null;
    return line[pos + 1 .. q2];
}

fn pathBasename(path: []const u8) []const u8 {
    var start: usize = 0;
    for (path, 0..) |ch, i| {
        if (ch == '/' or ch == '\\') start = i + 1;
    }
    return path[start..];
}

pub fn sanitizeStemInto(
    buf: *[MAX_SAFE_STEM_LEN]u8,
    path: []const u8,
) []u8 {
    const base = pathBasename(path);
    const trimmed = if (std.mem.endsWith(u8, base, ".zig"))
        base[0 .. base.len - 4]
    else
        base;
    const max_len: usize = @min(trimmed.len, MAX_SAFE_STEM_LEN);
    if (max_len == 0) {
        buf[0] = 'h';
        return buf[0..1];
    }
    for (trimmed[0..max_len], 0..) |ch, idx| {
        const ok = (ch >= 'a' and ch <= 'z') or
            (ch >= 'A' and ch <= 'Z') or
            (ch >= '0' and ch <= '9') or
            ch == '_' or ch == '-';
        buf[idx] = if (ok) ch else '_';
    }
    return buf[0..max_len];
}

pub fn sanitizeStem(gpa: Allocator, path: []const u8) ![]u8 {
    var buf: [MAX_SAFE_STEM_LEN]u8 = undefined;
    const stem = sanitizeStemInto(&buf, path);
    return try gpa.dupe(u8, stem);
}

fn startsWithComptime(haystack: []const u8, comptime needle: []const u8) bool {
    if (haystack.len < needle.len) return false;
    const prefix: *const [needle.len]u8 = haystack[0..needle.len];
    inline for (needle, 0..) |b, idx| {
        if (prefix[idx] != b) return false;
    }
    return true;
}

fn isCIdentChar(ch: u8) bool {
    return (ch >= 'a' and ch <= 'z') or
        (ch >= 'A' and ch <= 'Z') or
        (ch >= '0' and ch <= '9') or
        ch == '_';
}

/// Scans emitted C text for hosted-panic bloat markers while lexing C string
/// literals, character literals, line comments (`//`), and block comments
/// (`/* ... */`) so quotes inside comments or escaped char literals can never
/// desynchronize string state and hide real bloat.
pub fn detectBloatSymbol(c_text: []const u8) ?[]const u8 {
    var state: LexState = .normal;
    var escaped = false;
    var prev_was_star = false;
    var skip_next = false;

    for (c_text, 0..) |ch, i| {
        if (skip_next) {
            skip_next = false;
            continue;
        }
        switch (state) {
            .in_string => {
                if (escaped) {
                    escaped = false;
                } else if (ch == '\\') {
                    escaped = true;
                } else if (ch == '"' or ch == '\n') {
                    state = .normal;
                }
            },
            .in_char => {
                if (escaped) {
                    escaped = false;
                } else if (ch == '\\') {
                    escaped = true;
                } else if (ch == '\'' or ch == '\n') {
                    state = .normal;
                }
            },
            .in_line_comment => {
                if (ch == '\n') state = .normal;
            },
            .in_block_comment => {
                if (prev_was_star and ch == '/') {
                    state = .normal;
                    prev_was_star = false;
                } else {
                    prev_was_star = (ch == '*');
                }
            },
            .normal => {
                if (ch == '"') {
                    state = .in_string;
                    escaped = false;
                    continue;
                }
                if (ch == '\'') {
                    state = .in_char;
                    escaped = false;
                    continue;
                }
                if (ch == '/' and i + 1 < c_text.len) {
                    const next = c_text[i + 1];
                    if (next == '/') {
                        state = .in_line_comment;
                        skip_next = true;
                        continue;
                    }
                    if (next == '*') {
                        if (startsWithComptime(
                            c_text[i..],
                            COMMENT_BLOAT_MARKER,
                        )) {
                            return COMMENT_BLOAT_MARKER;
                        }
                        state = .in_block_comment;
                        prev_was_star = false;
                        skip_next = true;
                        continue;
                    }
                }
                if (ch == 'd' and (i == 0 or !isCIdentChar(c_text[i - 1]))) {
                    inline for (D_BLOAT_MARKERS) |sym| {
                        if (startsWithComptime(c_text[i..], sym)) return sym;
                    }
                } else if (ch == 's' and
                    (i == 0 or !isCIdentChar(c_text[i - 1])))
                {
                    if (startsWithComptime(c_text[i..], S_BLOAT_MARKER)) {
                        return S_BLOAT_MARKER;
                    }
                }
            },
        }
    }
    return null;
}

test "parseZigEnvLibDir, sanitizeStem, and detectBloatSymbol lexical safety" {
    var safe = std.heap.SafeAllocator.init(std.heap.page_allocator, .{});
    {
        const gpa = safe.allocator();
        const env_sample =
            \\.{
            \\ .zig_exe = "/usr/bin/zig",
            \\ .lib_dir = "/opt/zig/lib",
            \\}
        ;
        try std.testing.expectEqualStrings(
            "/opt/zig/lib",
            parseZigEnvLibDir(env_sample).?,
        );
        const null_env =
            \\.{
            \\ .lib_dir = null,
            \\ .global_cache_dir = "/tmp/cache",
            \\}
        ;
        try std.testing.expect(parseZigEnvLibDir(null_env) == null);
        try std.testing.expect(
            parseZigEnvLibDir(".lib_dir = null, .other = \"/x\"") == null,
        );

        const stem = try sanitizeStem(gpa, "../../weird name;rm -rf.zig");
        defer gpa.free(stem);
        try std.testing.expectEqualStrings("weird_name_rm_-rf", stem);

        try std.testing.expectEqualStrings(
            "debug_defaultPanic__",
            detectBloatSymbol("void debug_defaultPanic__1(void) {}").?,
        );
        try std.testing.expectEqualStrings(
            "struct Io_Threaded_",
            detectBloatSymbol("struct Io_Threaded_2624 { int x; };").?,
        );
        try std.testing.expectEqualStrings(
            "debug_Dwarf_",
            detectBloatSymbol("void debug_Dwarf_1(void) {}").?,
        );
        try std.testing.expectEqualStrings(
            "/* debug.defaultPanic",
            detectBloatSymbol("/* debug.defaultPanic */\nvoid f(void) {}").?,
        );
        try std.testing.expect(
            detectBloatSymbol("void proof_Dwarf_section() {}") == null,
        );
        try std.testing.expect(
            detectBloatSymbol("struct Dwarf_1 { int x; };") == null,
        );
        try std.testing.expect(
            detectBloatSymbol("struct Dwarf_Header_1 { int x; };") == null,
        );
        try std.testing.expect(
            detectBloatSymbol("void my_debug_Dwarf_helper(void) {}") == null,
        );
        const lit = "const char *s = \"debug_defaultPanic__\";";
        try std.testing.expect(detectBloatSymbol(lit) == null);
        try std.testing.expectEqualStrings(
            "debug_Dwarf_",
            detectBloatSymbol("char q = '\"'; debug_Dwarf_1();").?,
        );
        try std.testing.expectEqualStrings(
            "debug_Dwarf_",
            detectBloatSymbol("char q = '\\\"'; debug_Dwarf_1();").?,
        );
        try std.testing.expectEqualStrings(
            "debug_Dwarf_",
            detectBloatSymbol("char q = '\\\\'; debug_Dwarf_1();").?,
        );
        try std.testing.expectEqualStrings(
            "debug_defaultPanic__",
            detectBloatSymbol("/* \" */ void debug_defaultPanic__1(void) {}").?,
        );
        try std.testing.expectEqualStrings(
            "debug_defaultPanic__",
            detectBloatSymbol(
                "/* weird\"Type */ void debug_defaultPanic__1(void) {}",
            ).?,
        );
        try std.testing.expectEqualStrings(
            "debug_defaultPanic__",
            detectBloatSymbol("// \"\nvoid debug_defaultPanic__1(void) {}").?,
        );
        try std.testing.expectEqualStrings(
            "debug_Dwarf_",
            detectBloatSymbol("char q = '\\''; debug_Dwarf_1();").?,
        );
        try std.testing.expectEqualStrings(
            "debug_defaultPanic__",
            detectBloatSymbol("// /*\nvoid debug_defaultPanic__1(void) {}").?,
        );
        try std.testing.expect(
            detectBloatSymbol("\"hello \\\" debug_Dwarf_1\"") == null,
        );
        try std.testing.expectEqualStrings(
            "debug_Dwarf_",
            detectBloatSymbol("\"a\\\"\"; debug_Dwarf_1();").?,
        );
    }
    try std.testing.expectEqual(@as(usize, 0), safe.deinit());
}

test {
    std.testing.refAllDecls(@This());
}
