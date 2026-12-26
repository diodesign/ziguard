//! Formal self-verification of `src/cli/pipeline/c_scan.zig`.
//!
//! Directly imports `src/cli/pipeline.zig` (`--dep pipeline=...`) and proves
//! `sanitizeStemInto`, `parseZigEnvLibDir`, and `detectBloatSymbol` never panic
//! and satisfy strict filename-sanitization, truncation, and lexical bloat
//! scanning invariants.

const std = @import("std");
const ziguard = @import("ziguard");
const pipeline = @import("pipeline");

pub const panic = ziguard.panic;

const compile = pipeline.compile;

const MAX_PATH_BUF: usize = 8;
const TRUNC_PATH_BUF: usize = compile.MAX_SAFE_STEM_LEN + 6;
const MAX_ENV_BUF: usize = 13;
const MAX_C_BUF: usize = 14;
const MAX_ASM_BUF: usize = 10;

pub export fn proof_sanitize_stem_safety() void {
    const path_buf = ziguard.any([MAX_PATH_BUF]u8);
    const len = ziguard.any(usize);
    ziguard.assume(len <= MAX_PATH_BUF);

    var out_buf: [compile.MAX_SAFE_STEM_LEN]u8 = undefined;
    const stem = compile.sanitizeStemInto(&out_buf, path_buf[0..len]);

    ziguard.assert(stem.len >= 1, "sanitized stem is always non-empty");
    ziguard.assert(
        stem.len <= compile.MAX_SAFE_STEM_LEN,
        "sanitized stem respects max length cap",
    );

    var had_underscore = false;
    for (stem) |ch| {
        const is_safe = (ch >= 'a' and ch <= 'z') or
            (ch >= 'A' and ch <= 'Z') or
            (ch >= '0' and ch <= '9') or
            ch == '_' or ch == '-';
        ziguard.assert(is_safe, "sanitized stem contains only [A-Za-z0-9_-]");
        ziguard.assert(
            ch != '/' and ch != '\\' and ch != '.' and ch != 0,
            "path separators, dots, and NUL are impossible in stem",
        );
        if (ch == '_') had_underscore = true;
    }

    ziguard.cover(len == 0 and stem.len == 1 and stem[0] == 'h');
    ziguard.cover(len >= 4 and stem.len == 1 and stem[0] == 'h');
    ziguard.cover(stem.len > 1 and had_underscore);
    ziguard.cover(stem.len > 1 and !had_underscore);
}

pub export fn proof_sanitize_stem_truncation() void {
    const fill = ziguard.any(u8);
    ziguard.assume(fill != '/' and fill != '\\' and fill != '.');
    const long_buf: [TRUNC_PATH_BUF]u8 = @splat(fill);
    const len = ziguard.any(usize);
    ziguard.assume(len >= compile.MAX_SAFE_STEM_LEN and len <= TRUNC_PATH_BUF);

    var out_buf: [compile.MAX_SAFE_STEM_LEN]u8 = undefined;
    const stem = compile.sanitizeStemInto(&out_buf, long_buf[0..len]);

    ziguard.assert(
        stem.len == compile.MAX_SAFE_STEM_LEN,
        "inputs >= MAX_SAFE_STEM_LEN clamp cleanly to cap",
    );
    for (stem) |ch| {
        const is_safe = (ch >= 'a' and ch <= 'z') or
            (ch >= 'A' and ch <= 'Z') or
            (ch >= '0' and ch <= '9') or
            ch == '_' or ch == '-';
        ziguard.assert(is_safe, "truncated stem bytes stay in [A-Za-z0-9_-]");
    }

    ziguard.cover(len > compile.MAX_SAFE_STEM_LEN);
    ziguard.cover(len == compile.MAX_SAFE_STEM_LEN);
}

pub export fn proof_parse_zig_env_lib_dir() void {
    const env_buf = ziguard.any([MAX_ENV_BUF]u8);
    const env_len = ziguard.any(usize);
    ziguard.assume(env_len <= MAX_ENV_BUF);
    const env_slice = env_buf[0..env_len];

    const lib_dir = compile.parseZigEnvLibDir(env_slice);
    if (lib_dir) |dir| {
        ziguard.assert(dir.len >= 1, "parsed lib_dir is non-empty");
        ziguard.assert(dir.len < env_len, "parsed lib_dir fits inside input");
        for (dir) |ch| {
            ziguard.assert(ch != '"', "parsed lib_dir contains no quotes");
        }
    }

    ziguard.cover(lib_dir != null);
    ziguard.cover(lib_dir == null);
}

pub export fn proof_detect_bloat_symbol() void {
    const c_buf = ziguard.any([MAX_C_BUF]u8);
    const c_len = ziguard.any(usize);
    ziguard.assume(c_len <= MAX_C_BUF);
    const bloat = compile.detectBloatSymbol(c_buf[0..c_len]);
    if (bloat) |sym| {
        ziguard.assert(sym.len > 0, "bloat symbol name is non-empty");
    }

    ziguard.cover(bloat != null);
    ziguard.cover(bloat == null);
}

pub export fn proof_detect_bloat_known_markers() void {
    const multi = compile.parseZigEnvLibDir(
        ".{ .zig_exe = \"/bin/zig\", .lib_dir = \"/lib\" }",
    );
    ziguard.assert(
        multi != null and std.mem.eql(u8, multi.?, "/lib"),
        "parseZigEnvLibDir extracts .lib_dir rather than .zig_exe",
    );
    ziguard.assert(
        compile.parseZigEnvLibDir(".lib_dir = null,\n .other = \"/x\"") ==
            null,
        "parseZigEnvLibDir does not cross newlines into other fields",
    );
    ziguard.assert(
        compile.parseZigEnvLibDir(".lib_dir = null, .other = \"/x\"") == null,
        "parseZigEnvLibDir requires quote immediately after '='",
    );
    ziguard.assert(
        compile.detectBloatSymbol("debug_defaultPanic__") != null,
        "defaultPanic bloat marker detected",
    );
    ziguard.assert(
        compile.detectBloatSymbol("/* debug.defaultPanic */") != null,
        "defaultPanic comment bloat marker detected",
    );
    ziguard.assert(
        compile.detectBloatSymbol("struct Io_Threaded_") != null,
        "Io_Threaded bloat marker detected",
    );
    ziguard.assert(
        compile.detectBloatSymbol("struct Dwarf_1") == null,
        "file-as-struct Dwarf.zig does not trigger bloat false positive",
    );
    ziguard.assert(
        compile.detectBloatSymbol("struct Dwarf_Header_1") == null,
        "user file Dwarf.zig struct does not trigger bloat false positive",
    );
    ziguard.assert(
        compile.detectBloatSymbol("void my_debug_Dwarf_helper(void) {}") ==
            null,
        "prefixed user helper does not trigger bloat false positive",
    );
    ziguard.assert(
        compile.detectBloatSymbol("debug_Dwarf_1") != null,
        "debug_Dwarf_ bloat marker detected",
    );
    ziguard.assert(
        compile.detectBloatSymbol("\"debug_Dwarf_1\"") == null,
        "quoted string literals do not trigger bloat false positives",
    );
    ziguard.assert(
        compile.detectBloatSymbol("char q = '\\\"'; debug_Dwarf_1();") != null,
        "escaped quote char literal does not hide bloat",
    );
    ziguard.assert(
        compile.detectBloatSymbol(
            "/* \" */ void debug_defaultPanic__1(void) {}",
        ) != null,
        "quote inside block comment does not hide bloat",
    );
    ziguard.assert(
        compile.detectBloatSymbol(
            "// \"\nvoid debug_defaultPanic__1(void) {}",
        ) != null,
        "quote inside line comment does not hide bloat",
    );
    ziguard.assert(
        compile.detectBloatSymbol("char q = '\\''; debug_Dwarf_1();") != null,
        "escaped single-quote char literal tracks escape state",
    );
    ziguard.assert(
        compile.detectBloatSymbol(
            "// /*\nvoid debug_defaultPanic__1(void) {}",
        ) != null,
        "line comment prevents /* from entering block comment",
    );
    ziguard.assert(
        compile.detectBloatSymbol("\"hello \\\" debug_Dwarf_1\"") == null,
        "escaped quote inside string does not close string prematurely",
    );
    ziguard.assert(
        compile.detectBloatSymbol("\"a\\\"\"; debug_Dwarf_1();") != null,
        "string closes cleanly after escaped quote so trailing bloat fires",
    );
    ziguard.cover(true);
}

pub export fn proof_detect_inline_asm_safety() void {
    const asm_buf = ziguard.any([MAX_ASM_BUF]u8);
    const asm_len = ziguard.any(usize);
    ziguard.assume(asm_len <= MAX_ASM_BUF);
    const hit = compile.detectInlineAsm(asm_buf[0..asm_len]);
    if (hit) |kw| {
        ziguard.assert(kw.len > 0, "detected asm keyword is non-empty");
    }

    ziguard.cover(hit != null);
    ziguard.cover(hit == null);
}

pub export fn proof_detect_inline_asm_patterns() void {
    ziguard.assert(
        compile.detectInlineAsm("__asm volatile(\"csrrci\"::);") != null,
        "volatile inline asm is detected",
    );
    ziguard.assert(
        compile.detectInlineAsm("__asm(\"nop\":);") != null,
        "non-volatile inline asm is detected",
    );
    ziguard.assert(
        compile.detectInlineAsm("__asm__(\"wfi\");") != null,
        "double-underscore inline asm is detected",
    );
    ziguard.assert(
        compile.detectInlineAsm("asm volatile(\"wfi\");") != null,
        "plain asm keyword is detected",
    );
    ziguard.assert(
        compile.detectInlineAsm("__asm volatile(\"\"::: \"memory\");") != null,
        "memory-clobber inline asm is detected",
    );
    ziguard.assert(
        compile.detectInlineAsm("__asm volatile(\"pause\"::);") == null,
        "exact spinLoopHint pause is permitted",
    );
    ziguard.assert(
        compile.detectInlineAsm("__asm volatile(\"isb\"::);") == null,
        "exact spinLoopHint isb is permitted",
    );
    ziguard.assert(
        compile.detectInlineAsm("__asm volatile(\"pause\":::\"m\");") != null,
        "pause with clobber is still rejected",
    );
    ziguard.assert(
        compile.detectInlineAsm("int wasm_mvp = 0; s.asm = 1;") == null,
        "identifiers and fields containing asm do not false-positive",
    );
    ziguard.assert(
        compile.detectInlineAsm("\"__asm(\\\"nop\\\")\"") == null,
        "asm inside string literal is ignored",
    );
    ziguard.assert(
        compile.detectInlineAsm("/* \" */ __asm(\"nop\");") != null,
        "quote inside block comment does not hide inline asm",
    );
    ziguard.assert(
        compile.detectInlineAsm("char q = '\\\"'; __asm(\"nop\");") != null,
        "escaped quote char literal does not hide inline asm",
    );
    ziguard.cover(true);
}
