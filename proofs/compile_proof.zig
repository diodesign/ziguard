//! Formal self-verification of `src/cli/pipeline/c_scan.zig`.
//!
//! Directly imports `src/cli/pipeline.zig` (`--dep pipeline=...`) and proves
//! `sanitizeStemInto`, `parseZigEnvLibDir`, and `detectBloatSymbol` never panic
//! and satisfy strict filename-sanitization, truncation, and lexical bloat
//! scanning invariants.

const std = @import("std");
const zkani = @import("zkani");
const pipeline = @import("pipeline");

pub const panic = zkani.panic;

const compile = pipeline.compile;

const MAX_PATH_BUF: usize = 8;
const TRUNC_PATH_BUF: usize = compile.MAX_SAFE_STEM_LEN + 6;
const MAX_ENV_BUF: usize = 13;
const MAX_C_BUF: usize = 14;

pub export fn proof_sanitize_stem_safety() void {
    const path_buf = zkani.any([MAX_PATH_BUF]u8);
    const len = zkani.any(usize);
    zkani.assume(len <= MAX_PATH_BUF);

    var out_buf: [compile.MAX_SAFE_STEM_LEN]u8 = undefined;
    const stem = compile.sanitizeStemInto(&out_buf, path_buf[0..len]);

    zkani.assert(stem.len >= 1, "sanitized stem is always non-empty");
    zkani.assert(
        stem.len <= compile.MAX_SAFE_STEM_LEN,
        "sanitized stem respects max length cap",
    );

    var had_underscore = false;
    for (stem) |ch| {
        const is_safe = (ch >= 'a' and ch <= 'z') or
            (ch >= 'A' and ch <= 'Z') or
            (ch >= '0' and ch <= '9') or
            ch == '_' or ch == '-';
        zkani.assert(is_safe, "sanitized stem contains only [A-Za-z0-9_-]");
        zkani.assert(
            ch != '/' and ch != '\\' and ch != '.' and ch != 0,
            "path separators, dots, and NUL are impossible in stem",
        );
        if (ch == '_') had_underscore = true;
    }

    zkani.cover(len == 0 and stem.len == 1 and stem[0] == 'h');
    zkani.cover(len >= 4 and stem.len == 1 and stem[0] == 'h');
    zkani.cover(stem.len > 1 and had_underscore);
    zkani.cover(stem.len > 1 and !had_underscore);
}

pub export fn proof_sanitize_stem_truncation() void {
    const fill = zkani.any(u8);
    zkani.assume(fill != '/' and fill != '\\' and fill != '.');
    const long_buf: [TRUNC_PATH_BUF]u8 = @splat(fill);
    const len = zkani.any(usize);
    zkani.assume(len >= compile.MAX_SAFE_STEM_LEN and len <= TRUNC_PATH_BUF);

    var out_buf: [compile.MAX_SAFE_STEM_LEN]u8 = undefined;
    const stem = compile.sanitizeStemInto(&out_buf, long_buf[0..len]);

    zkani.assert(
        stem.len == compile.MAX_SAFE_STEM_LEN,
        "inputs >= MAX_SAFE_STEM_LEN clamp cleanly to cap",
    );
    for (stem) |ch| {
        const is_safe = (ch >= 'a' and ch <= 'z') or
            (ch >= 'A' and ch <= 'Z') or
            (ch >= '0' and ch <= '9') or
            ch == '_' or ch == '-';
        zkani.assert(is_safe, "truncated stem bytes stay in [A-Za-z0-9_-]");
    }

    zkani.cover(len > compile.MAX_SAFE_STEM_LEN);
    zkani.cover(len == compile.MAX_SAFE_STEM_LEN);
}

pub export fn proof_parse_zig_env_lib_dir() void {
    const env_buf = zkani.any([MAX_ENV_BUF]u8);
    const env_len = zkani.any(usize);
    zkani.assume(env_len <= MAX_ENV_BUF);
    const env_slice = env_buf[0..env_len];

    const lib_dir = compile.parseZigEnvLibDir(env_slice);
    if (lib_dir) |dir| {
        zkani.assert(dir.len >= 1, "parsed lib_dir is non-empty");
        zkani.assert(dir.len < env_len, "parsed lib_dir fits inside input");
        for (dir) |ch| {
            zkani.assert(ch != '"', "parsed lib_dir contains no quotes");
        }
    }

    zkani.cover(lib_dir != null);
    zkani.cover(lib_dir == null);
}

pub export fn proof_detect_bloat_symbol() void {
    const c_buf = zkani.any([MAX_C_BUF]u8);
    const c_len = zkani.any(usize);
    zkani.assume(c_len <= MAX_C_BUF);
    const bloat = compile.detectBloatSymbol(c_buf[0..c_len]);
    if (bloat) |sym| {
        zkani.assert(sym.len > 0, "bloat symbol name is non-empty");
    }

    zkani.cover(bloat != null);
    zkani.cover(bloat == null);
}

pub export fn proof_detect_bloat_known_markers() void {
    const multi = compile.parseZigEnvLibDir(
        ".{ .zig_exe = \"/bin/zig\", .lib_dir = \"/lib\" }",
    );
    zkani.assert(
        multi != null and std.mem.eql(u8, multi.?, "/lib"),
        "parseZigEnvLibDir extracts .lib_dir rather than .zig_exe",
    );
    zkani.assert(
        compile.detectBloatSymbol("debug_defaultPanic__") != null,
        "defaultPanic bloat marker detected",
    );
    zkani.assert(
        compile.detectBloatSymbol("/* debug.defaultPanic */") != null,
        "defaultPanic comment bloat marker detected",
    );
    zkani.assert(
        compile.detectBloatSymbol("struct Io_Threaded_") != null,
        "Io_Threaded bloat marker detected",
    );
    zkani.assert(
        compile.detectBloatSymbol("struct Dwarf_") != null,
        "Dwarf bloat marker detected",
    );
    zkani.assert(
        compile.detectBloatSymbol("debug_Dwarf_1") != null,
        "debug_Dwarf_ bloat marker detected",
    );
    zkani.assert(
        compile.detectBloatSymbol("\"struct Dwarf_\"") == null,
        "quoted string literals do not trigger bloat false positives",
    );
    zkani.assert(
        compile.detectBloatSymbol("char q = '\\\"'; struct Dwarf_1 {};") !=
            null,
        "escaped quote char literal does not hide bloat",
    );
    zkani.assert(
        compile.detectBloatSymbol(
            "/* \" */ void debug_defaultPanic__1(void) {}",
        ) != null,
        "quote inside block comment does not hide bloat",
    );
    zkani.assert(
        compile.detectBloatSymbol(
            "// \"\nvoid debug_defaultPanic__1(void) {}",
        ) != null,
        "quote inside line comment does not hide bloat",
    );
    zkani.assert(
        compile.detectBloatSymbol("char q = '\\''; struct Dwarf_1 {};") !=
            null,
        "escaped single-quote char literal tracks escape state",
    );
    zkani.assert(
        compile.detectBloatSymbol(
            "// /*\nvoid debug_defaultPanic__1(void) {}",
        ) != null,
        "line comment prevents /* from entering block comment",
    );
    zkani.assert(
        compile.detectBloatSymbol("\"hello \\\" struct Dwarf_\"") == null,
        "escaped quote inside string does not close string prematurely",
    );
    zkani.assert(
        compile.detectBloatSymbol("\"a\\\"\"; struct Dwarf_1 {};") != null,
        "string closes cleanly after escaped quote so trailing bloat fires",
    );
    zkani.cover(true);
}
