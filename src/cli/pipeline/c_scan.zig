//! Pure C-source bloat/inline-asm scanning, temp-stem sanitization, and
//! `zig env` parsing.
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

const SPIN_HINT_PREFIX = "__asm volatile(\"";
const MIN_SPIN_HINT_LEN: usize = 24;

// Exact zero-operand, zero-clobber CPU hint statements emitted by Zig's
// `std.atomic.spinLoopHint()`. Each is an architectural no-op in sequential
// semantics; every other inline assembly statement is rejected loudly.
const BENIGN_SPIN_HINTS = [_][]const u8{
    "__asm volatile(\"pause\"::);",
    "__asm volatile(\"isb\"::);",
    "__asm volatile(\"yield\"::);",
    "__asm volatile(\"or 27, 27, 27\"::);",
    "__asm volatile(\"pause(#1)\"::);",
    "__asm volatile(\"rd %%ccr, %%g0\"::);",
};

const UNDERSCORE_ASM_QUALIFIERS = [_][]const u8{
    "__volatile__",
    "__volatile",
    "__inline__",
    "__inline",
};

const CLexer = struct {
    state: enum {
        normal,
        in_string,
        in_char,
        in_line_comment,
        in_block_comment,
    } = .normal,
    escaped: bool = false,
    prev_was_star: bool = false,

    const Step = enum { normal_char, skipped, skip_pair, block_comment_start };

    fn feed(self: *CLexer, c_text: []const u8, i: usize) Step {
        const ch = c_text[i];
        switch (self.state) {
            .in_string => {
                if (self.escaped) {
                    self.escaped = false;
                } else if (ch == '\\') {
                    self.escaped = true;
                } else if (ch == '"' or ch == '\n') {
                    self.state = .normal;
                }
                return .skipped;
            },
            .in_char => {
                if (self.escaped) {
                    self.escaped = false;
                } else if (ch == '\\') {
                    self.escaped = true;
                } else if (ch == '\'' or ch == '\n') {
                    self.state = .normal;
                }
                return .skipped;
            },
            .in_line_comment => {
                if (ch == '\n') self.state = .normal;
                return .skipped;
            },
            .in_block_comment => {
                if (self.prev_was_star and ch == '/') {
                    self.state = .normal;
                    self.prev_was_star = false;
                } else {
                    self.prev_was_star = (ch == '*');
                }
                return .skipped;
            },
            .normal => {
                if (ch == '"') {
                    self.state = .in_string;
                    self.escaped = false;
                    return .skipped;
                }
                if (ch == '\'') {
                    self.state = .in_char;
                    self.escaped = false;
                    return .skipped;
                }
                if (ch == '/' and i + 1 < c_text.len) {
                    const next = c_text[i + 1];
                    if (next == '/') {
                        self.state = .in_line_comment;
                        return .skip_pair;
                    }
                    if (next == '*') {
                        self.state = .in_block_comment;
                        self.prev_was_star = false;
                        return .block_comment_start;
                    }
                }
                return .normal_char;
            },
        }
    }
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

fn isAsciiSpace(ch: u8) bool {
    return ch == ' ' or ch == '\t' or ch == '\n' or ch == '\r';
}

fn matchKeywordAt(haystack: []const u8, comptime kw: []const u8) bool {
    if (!startsWithComptime(haystack, kw)) return false;
    return haystack.len == kw.len or !isCIdentChar(haystack[kw.len]);
}

fn isAsmQualifierAt(slice: []const u8) bool {
    return switch (slice[0]) {
        'v' => matchKeywordAt(slice, "volatile"),
        'i' => matchKeywordAt(slice, "inline"),
        'g' => matchKeywordAt(slice, "goto"),
        '_' => blk: {
            inline for (UNDERSCORE_ASM_QUALIFIERS) |qual| {
                if (matchKeywordAt(slice, qual)) break :blk true;
            }
            break :blk false;
        },
        else => false,
    };
}

fn benignSpinHintLen(slice: []const u8) usize {
    if (slice.len < MIN_SPIN_HINT_LEN) return 0;
    if (!startsWithComptime(slice, SPIN_HINT_PREFIX)) return 0;
    inline for (BENIGN_SPIN_HINTS) |hint| {
        if (startsWithComptime(slice, hint)) return hint.len;
    }
    return 0;
}

fn matchAsmKeyword(slice: []const u8) ?[]const u8 {
    if (slice[0] == '_') {
        if (matchKeywordAt(slice, "__asm__")) return "__asm__";
        if (matchKeywordAt(slice, "__asm")) return "__asm";
        return null;
    }
    if (slice[0] == 'a' and matchKeywordAt(slice, "asm")) return "asm";
    return null;
}

/// Scans emitted C text for hosted-panic bloat markers while lexing C string
/// literals, character literals, line comments (`//`), and block comments
/// (`/* ... */`) so quotes inside comments or escaped char literals can never
/// desynchronize string state and hide real bloat.
pub fn detectBloatSymbol(c_text: []const u8) ?[]const u8 {
    var lex: CLexer = .{};
    var skip: usize = 0;
    for (c_text, 0..) |ch, i| {
        if (skip > 0) {
            skip -= 1;
            continue;
        }
        switch (lex.feed(c_text, i)) {
            .skipped => continue,
            .skip_pair => {
                skip = 1;
                continue;
            },
            .block_comment_start => {
                if (startsWithComptime(c_text[i..], COMMENT_BLOAT_MARKER)) {
                    return COMMENT_BLOAT_MARKER;
                }
                skip = 1;
                continue;
            },
            .normal_char => {},
        }
        if (ch == 'd' and (i == 0 or !isCIdentChar(c_text[i - 1]))) {
            inline for (D_BLOAT_MARKERS) |sym| {
                if (startsWithComptime(c_text[i..], sym)) return sym;
            }
        } else if (ch == 's' and (i == 0 or !isCIdentChar(c_text[i - 1]))) {
            if (startsWithComptime(c_text[i..], S_BLOAT_MARKER)) {
                return S_BLOAT_MARKER;
            }
        }
    }
    return null;
}

/// Scans emitted C text for inline assembly statements while lexing C string
/// literals, character literals, line comments (`//`), and block comments
/// (`/* ... */`). Allows only the exact zero-operand, zero-clobber CPU hint
/// statements emitted by `std.atomic.spinLoopHint()`.
pub fn detectInlineAsm(c_text: []const u8) ?[]const u8 {
    var lex: CLexer = .{};
    var skip: usize = 0;
    var pending_asm: ?[]const u8 = null;
    for (c_text, 0..) |ch, i| {
        if (skip > 0) {
            skip -= 1;
            continue;
        }
        switch (lex.feed(c_text, i)) {
            .skipped => {
                if (lex.state == .in_string or lex.state == .in_char) {
                    pending_asm = null;
                }
                continue;
            },
            .skip_pair, .block_comment_start => {
                skip = 1;
                continue;
            },
            .normal_char => {},
        }
        if (pending_asm) |kw| {
            if (isAsciiSpace(ch)) continue;
            if (ch == '(' or isAsmQualifierAt(c_text[i..])) return kw;
            pending_asm = null;
        }
        if ((ch == '_' or ch == 'a') and
            (i == 0 or !isCIdentChar(c_text[i - 1])))
        {
            if (matchAsmKeyword(c_text[i..])) |kw| {
                const hint_len = benignSpinHintLen(c_text[i..]);
                if (hint_len > 0) {
                    skip = hint_len - 1;
                    continue;
                }
                pending_asm = kw;
                skip = kw.len - 1;
            }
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
        try std.testing.expect(
            parseZigEnvLibDir(".lib_dir = null,\n .other = \"/x\"") == null,
        );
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
            detectBloatSymbol("struct Dwarf_Header_1 { int x; };") == null,
        );
        try std.testing.expect(
            detectBloatSymbol("void my_debug_Dwarf_helper(void) {}") == null,
        );
        try std.testing.expect(
            detectBloatSymbol("const char *s = \"debug_defaultPanic__\";") ==
                null,
        );
        try std.testing.expectEqualStrings(
            "debug_Dwarf_",
            detectBloatSymbol("char q = '\\\"'; debug_Dwarf_1();").?,
        );
        try std.testing.expectEqualStrings(
            "debug_defaultPanic__",
            detectBloatSymbol(
                "/* weird\"Type */ void debug_defaultPanic__1(void) {}",
            ).?,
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

test "detectInlineAsm rejects inline asm and permits spinLoopHint" {
    try std.testing.expectEqualStrings(
        "__asm",
        detectInlineAsm(
            "__asm volatile(\"csrrci %[ret], mstatus, 0x8\": " ++
                "[ret]\"=r\"(t0):);",
        ).?,
    );
    try std.testing.expectEqualStrings(
        "__asm",
        detectInlineAsm("__asm(\"nop\": [r]\"=r\"(t0):);").?,
    );
    try std.testing.expectEqualStrings(
        "__asm__",
        detectInlineAsm("__asm__ volatile(\"sfence.vma\");").?,
    );
    try std.testing.expectEqualStrings(
        "asm",
        detectInlineAsm("asm volatile (\"wfi\");").?,
    );
    try std.testing.expectEqualStrings(
        "__asm",
        detectInlineAsm("__asm volatile(\"\"::: \"memory\");").?,
    );
    try std.testing.expectEqualStrings(
        "__asm",
        detectInlineAsm("__asm volatile(\"pause\":::\"memory\");").?,
    );
    try std.testing.expectEqualStrings(
        "__asm",
        detectInlineAsm(
            "__asm volatile(\"pause\"::); __asm volatile(\"wfi\"::);",
        ).?,
    );
    try std.testing.expect(
        detectInlineAsm("__asm volatile(\"pause\"::);") == null,
    );
    try std.testing.expect(
        detectInlineAsm("__asm volatile(\"isb\"::);") == null,
    );
    try std.testing.expect(
        detectInlineAsm("__asm volatile(\"yield\"::);") == null,
    );
    try std.testing.expect(
        detectInlineAsm("int wasm_mvp = 0; s.asm = 1; int my_asm = 2;") == null,
    );
    try std.testing.expect(
        detectInlineAsm("const char *s = \"__asm volatile(\\\"nop\\\")\";") ==
            null,
    );
    try std.testing.expect(
        detectInlineAsm("// __asm(\"nop\");\n/* asm volatile(\"wfi\"); */") ==
            null,
    );
    try std.testing.expectEqualStrings(
        "__asm",
        detectInlineAsm("char q = '\\\"'; __asm(\"nop\");").?,
    );
    try std.testing.expectEqualStrings(
        "__asm",
        detectInlineAsm("/* \" */ __asm volatile(\"nop\");").?,
    );
    try std.testing.expectEqualStrings(
        "__asm",
        detectInlineAsm("// /*\n__asm(\"nop\");").?,
    );
    try std.testing.expectEqualStrings(
        "__asm",
        detectInlineAsm("__asm /* c */ volatile(\"wfi\");").?,
    );
    try std.testing.expectEqualStrings(
        "asm",
        detectInlineAsm("asm asm(\"nop\");").?,
    );
}

test {
    std.testing.refAllDecls(@This());
}
