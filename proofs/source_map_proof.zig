//! Formal self-verification of `src/cli/source_map.zig`,
//! `src/cli/source_map/index.zig`, and `src/cli/counterexample.zig`.
//!
//! Directly imports `src/cli/pipeline.zig` (`--dep pipeline=...`) and proves
//! path-stem extraction, source-line lookup, relative/absolute line arithmetic,
//! and counterexample string helpers never panic or overflow.

const std = @import("std");
const zkani = @import("zkani");
const pipeline = @import("pipeline");

pub const panic = zkani.panic;

const source_map = pipeline.source_map;
const src_index = source_map.index;
const cex = pipeline.counterexample;

const MAX_PATH_BUF: usize = 8;
const MAX_SRC_BUF: usize = 6;
const MAX_REL_BUF: usize = 4;
const MAX_FN_BUF: usize = 8;
const MAX_LHS_BUF: usize = 5;

pub export fn proof_stem_from_path_safety() void {
    const path_buf = zkani.any([MAX_PATH_BUF]u8);
    const path_len = zkani.any(usize);
    zkani.assume(path_len <= MAX_PATH_BUF);
    const path = path_buf[0..path_len];

    const stem = src_index.stemFromPath(path);
    zkani.assert(stem.len <= path.len, "stem never exceeds input path length");
    for (stem) |ch| {
        zkani.assert(ch != '/', "stem contains no POSIX directory separator");
    }

    zkani.cover(std.mem.endsWith(u8, path, ".zig") and stem.len < path.len);
    zkani.cover(!std.mem.endsWith(u8, path, ".zig") and stem.len > 0);
    zkani.cover(stem.len == 0);
}

pub export fn proof_get_source_line_safety() void {
    const src_buf = zkani.any([MAX_SRC_BUF]u8);
    const src_len = zkani.any(usize);
    zkani.assume(src_len <= MAX_SRC_BUF);
    const line_no = zkani.any(usize);

    const line = src_index.getSourceLine(src_buf[0..src_len], line_no);
    zkani.assert(line.len <= src_len, "source line fits within source buffer");
    if (line_no == 0) {
        zkani.assert(line.len == 0, "line 0 returns empty slice");
    }
    for (line) |ch| {
        zkani.assert(ch != '\n', "returned source line contains no newline");
    }
    if (line.len > 0) {
        const first = line[0];
        const last = line[line.len - 1];
        zkani.assert(
            first != ' ' and first != '\t' and first != '\r',
            "leading whitespace and CR are trimmed",
        );
        zkani.assert(
            last != ' ' and last != '\t' and last != '\r',
            "trailing whitespace and CR are trimmed",
        );
    }

    const crlf_line = src_index.getSourceLine("a\r\nb\r\n", 2);
    zkani.assert(
        std.mem.eql(u8, crlf_line, "b"),
        "CRLF lines strip trailing CR accurately",
    );
    const max_line = src_index.getSourceLine(
        "a\r\nb\r\n",
        std.math.maxInt(usize),
    );
    zkani.assert(max_line.len == 0, "maxInt line number returns empty safely");

    zkani.cover(line_no == 0);
    zkani.cover(line.len > 0);
    zkani.cover(line_no > 0 and line.len == 0);
}

pub export fn proof_parse_rel_line_col_safety() void {
    const rel_buf = zkani.any([MAX_REL_BUF]u8);
    const rel_len = zkani.any(usize);
    zkani.assume(rel_len <= MAX_REL_BUF);

    const parsed = source_map.parseRelLineCol(rel_buf[0..rel_len]);
    if (parsed) |loc| {
        zkani.assert(loc.rel_line >= 1, "parsed relative line is 1-based");
    }

    zkani.cover(parsed != null);
    zkani.cover(parsed == null);
}

pub export fn proof_compute_absolute_line_safety() void {
    const decl_line = zkani.any(usize);
    const rel_line = zkani.any(usize);
    const abs_line = source_map.computeAbsoluteLine(decl_line, rel_line);

    if (rel_line == 0) {
        zkani.assert(abs_line == decl_line, "rel_line 0 preserves decl_line");
    } else {
        const sum, const ov = @addWithOverflow(decl_line, rel_line - 1);
        const expected = if (ov != 0) std.math.maxInt(usize) else sum;
        zkani.assert(
            abs_line == expected,
            "computeAbsoluteLine equals exact saturating decl + (rel - 1)",
        );
    }

    zkani.cover(rel_line == 0);
    zkani.cover(rel_line == 1 and decl_line > 0);
    zkani.cover(rel_line > 1 and abs_line < std.math.maxInt(usize));
    zkani.cover(rel_line > 1 and abs_line == std.math.maxInt(usize));
}

pub export fn proof_counterexample_helpers_safety() void {
    const fn_buf = zkani.any([MAX_FN_BUF]u8);
    const fn_len = zkani.any(usize);
    zkani.assume(fn_len <= MAX_FN_BUF);
    const fn_slice = fn_buf[0..fn_len];

    const stripped = cex.stripZigMangledSuffix(fn_slice);
    zkani.assert(stripped.len <= fn_len, "stripped fn never exceeds input");
    if (fn_len > 0) {
        zkani.assert(
            stripped.len > 0,
            "non-empty function name never strips to empty",
        );
    }

    const line_buf = zkani.any([MAX_FN_BUF]u8);
    const line_len = zkani.any(usize);
    zkani.assume(line_len <= MAX_FN_BUF);
    const lhs_buf = zkani.any([MAX_LHS_BUF]u8);
    const lhs_len = zkani.any(usize);
    zkani.assume(lhs_len <= MAX_LHS_BUF);

    const assigns = cex.lineAssignsLhs(
        line_buf[0..line_len],
        lhs_buf[0..lhs_len],
    );
    if (lhs_len == 0) {
        zkani.assert(!assigns, "empty lhs never matches an assignment");
    }

    zkani.cover(stripped.len < fn_len);
    zkani.cover(stripped.len == fn_len and fn_len > 0);
    zkani.cover(assigns);
    zkani.cover(!assigns and lhs_len > 0);
}
