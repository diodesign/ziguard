//! Formal self-verification of `src/cli/args.zig`.
//!
//! Directly imports production `args` (`--dep args=src/cli/args.zig`) and
//! proves `parseDepSpec`, `Optimize`, `validatePathArg`,
//! `validateNonFlagValue`, and `parseBoundedU32` uphold security and soundness
//! invariants across all bounded symbolic inputs.

const std = @import("std");
const zkani = @import("zkani");
const args = @import("args");

pub const panic = zkani.panic;

const MAX_DEP_BUF: usize = 7;
const MAX_VAL_BUF: usize = 4;
const MAX_OPT_BUF: usize = 12;

fn bytesEql(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |ca, cb| {
        if (ca != cb) return false;
    }
    return true;
}

pub export fn proof_parse_dep_spec_safety() void {
    const buf = zkani.any([MAX_DEP_BUF]u8);
    const len = zkani.any(usize);
    zkani.assume(len <= MAX_DEP_BUF);
    const slice = buf[0..len];

    var saw_ok = false;
    var saw_invalid_dep = false;
    var saw_reserved = false;
    var saw_invalid_path = false;

    if (args.parseDepSpec(slice)) |dep| {
        saw_ok = true;
        zkani.assert(dep.name.len > 0, "module name is non-empty");
        zkani.assert(dep.path.len > 0, "module path is non-empty");
        zkani.assert(
            !bytesEql(dep.name, "root") and
                !bytesEql(dep.name, "zkani") and
                !bytesEql(dep.name, "std") and
                !bytesEql(dep.name, "builtin"),
            "reserved module names are never accepted",
        );
        const first = dep.name[0];
        const first_ok = (first >= 'a' and first <= 'z') or
            (first >= 'A' and first <= 'Z') or first == '_';
        zkani.assert(first_ok, "module name starts with valid ident char");
        for (dep.name[1..]) |ch| {
            const tail_ok = (ch >= 'a' and ch <= 'z') or
                (ch >= 'A' and ch <= 'Z') or
                (ch >= '0' and ch <= '9') or ch == '_';
            zkani.assert(
                tail_ok,
                "every subsequent ident char is in [A-Za-z0-9_]",
            );
        }
        zkani.assert(dep.path[0] != '-', "leading-dash flag injection blocked");
        for (dep.path) |ch| {
            zkani.assert(ch != 0, "module path contains no NUL byte");
        }
    } else |err| switch (err) {
        error.InvalidDepSpec => saw_invalid_dep = true,
        error.ReservedDepName => saw_reserved = true,
        error.InvalidPathValue => saw_invalid_path = true,
        else => zkani.assert(false, "unexpected parseDepSpec error"),
    }

    zkani.cover(saw_ok);
    zkani.cover(saw_invalid_dep);
    zkani.cover(saw_reserved);
    zkani.cover(saw_invalid_path);
}

pub export fn proof_parse_dep_spec_explicit_rejections() void {
    zkani.assert(
        args.parseDepSpec("root=a.zig") == error.ReservedDepName,
        "root reserved name rejected",
    );
    zkani.assert(
        args.parseDepSpec("zkani=a.zig") == error.ReservedDepName,
        "zkani reserved name rejected",
    );
    zkani.assert(
        args.parseDepSpec("std=a.zig") == error.ReservedDepName,
        "std reserved name rejected",
    );
    zkani.assert(
        args.parseDepSpec("builtin=a.zig") == error.ReservedDepName,
        "builtin reserved name rejected",
    );
    zkani.assert(
        args.parseDepSpec("foo=-evil.zig") == error.InvalidPathValue,
        "leading-dash path rejected",
    );
    zkani.assert(
        args.parseDepSpec("1bad=x.zig") == error.InvalidDepSpec,
        "leading-digit module name rejected",
    );
    zkani.assert(
        args.parseDepSpec("a-b=x.zig") == error.InvalidDepSpec,
        "hyphenated module name rejected",
    );
    zkani.cover(true);
}

pub export fn proof_optimize_mode_safety() void {
    const opt = zkani.any(args.Optimize);
    const flag = opt.zigFlag();
    zkani.assert(
        !std.mem.eql(u8, flag, "-OReleaseFast"),
        "ReleaseFast can never be emitted",
    );
    zkani.assert(
        !std.mem.eql(u8, flag, "-OReleaseSmall"),
        "ReleaseSmall can never be emitted",
    );
    zkani.assert(
        std.mem.eql(u8, flag, "-ODebug") or
            std.mem.eql(u8, flag, "-OReleaseSafe"),
        "only safety-checked Zig optimize flags are permitted",
    );

    const buf = zkani.any([MAX_OPT_BUF]u8);
    const len = zkani.any(usize);
    zkani.assume(len <= MAX_OPT_BUF);
    const parsed = std.meta.stringToEnum(args.Optimize, buf[0..len]);

    zkani.assert(
        std.meta.stringToEnum(args.Optimize, "ReleaseFast") == null,
        "ReleaseFast is rejected by parser",
    );
    zkani.assert(
        std.meta.stringToEnum(args.Optimize, "ReleaseSmall") == null,
        "ReleaseSmall is rejected by parser",
    );

    zkani.cover(opt == .Debug);
    zkani.cover(opt == .ReleaseSafe);
    zkani.cover(parsed != null);
    zkani.cover(parsed == null);
}

pub export fn proof_validators_and_bounded_u32() void {
    const buf = zkani.any([MAX_VAL_BUF]u8);
    const len = zkani.any(usize);
    zkani.assume(len <= MAX_VAL_BUF);
    const s = buf[0..len];

    var path_ok = false;
    if (args.validatePathArg(s)) {
        path_ok = true;
        zkani.assert(s.len > 0, "valid path is non-empty");
        for (s) |ch| zkani.assert(ch != 0, "valid path has no NUL");
    } else |_| {}

    var non_flag_ok = false;
    if (args.validateNonFlagValue(s)) {
        non_flag_ok = true;
        zkani.assert(s.len > 0 and s[0] != '-', "non-flag cannot start with -");
        for (s) |ch| zkani.assert(ch != 0, "non-flag value has no NUL");
    } else |_| {}

    const min_v = zkani.any(u32);
    const max_v = zkani.any(u32);
    zkani.assume(min_v <= max_v);

    var u32_ok = false;
    var u32_oor = false;
    var u32_bad = false;
    if (args.parseBoundedU32(s, min_v, max_v)) |val| {
        u32_ok = true;
        zkani.assert(val >= min_v and val <= max_v, "parsed u32 is in bounds");
    } else |err| switch (err) {
        error.OutOfRange => u32_oor = true,
        error.InvalidInteger => u32_bad = true,
        else => zkani.assert(false, "unexpected parseBoundedU32 error"),
    }

    zkani.cover(path_ok);
    zkani.cover(!path_ok);
    zkani.cover(non_flag_ok);
    zkani.cover(!non_flag_ok and path_ok);
    zkani.cover(u32_ok);
    zkani.cover(u32_oor);
    zkani.cover(u32_bad);
}
