//! Self-test harnesses for tagged unions in `ziguard.any` and convenience
//! helpers `ziguard.anyRange` and `ziguard.anySlice`.

const std = @import("std");
const ziguard = @import("ziguard");

pub const panic = ziguard.panic;

const AutoUnion = union(enum) {
    empty: void,
    scalar: u16,
    pair: struct { a: u8, b: bool },
    impossible: noreturn,
};

const SparseIntUnion = union(enum(i16)) {
    neg = -5,
    mid = 10,
    high = 42,
};

const ExplicitTag = enum(u8) { alpha = 1, beta = 2 };
const ExplicitUnion = union(ExplicitTag) { alpha: void, beta: u8 };

const OpenTag = enum(u8) { ok = 0, retry = 1, _ };
const OpenUnion = union(OpenTag) { ok: void, retry: u8 };

const OuterUnion = union(enum) {
    none: void,
    nested: ExplicitUnion,
};

const SingleInhabited = union(enum) {
    dead: noreturn,
    alive: u8,
};

const Union32 = blk: {
    @setEvalBranchQuota(4000);
    const n = 32;
    var names: [n][]const u8 = undefined;
    var types: [n]type = undefined;
    const attrs: [n]std.lang.Type.Union.FieldAttributes = @splat(.{});
    var vals: [n]u8 = undefined;
    for (0..n) |i| {
        const d = [3]u8{
            'u',
            '0' + @as(u8, @intCast((i / 10) % 10)),
            '0' + @as(u8, @intCast(i % 10)),
        };
        names[i] = &d;
        types[i] = if (i % 2 == 0) void else u8;
        vals[i] = @intCast(i);
    }
    const Tag = @Enum(u8, .exhaustive, &names, &vals);
    break :blk @Union(.auto, Tag, &names, &types, &attrs);
};

/// Must-pass: every supported tagged union form (`union(enum)`,
/// `union(enum(Int))`, `union(ExplicitEnum)`, `union(NonExhaustiveEnum)`,
/// nested, and `noreturn` skipping).
pub export fn proof_tagged_unions_all_forms_pass() void {
    const a = ziguard.any(AutoUnion);
    const a_ok = switch (a) {
        .empty => true,
        .scalar => |v| v == v,
        .pair => |p| p.a == p.a,
        .impossible => unreachable,
    };
    ziguard.assert(a_ok, "AutoUnion skips noreturn field");

    const s = ziguard.any(SparseIntUnion);
    const s_tag: i16 = @backingInt(std.meta.activeTag(s));
    ziguard.assert(
        s_tag == -5 or s_tag == 10 or s_tag == 42,
        "sparse signed discriminant stays valid",
    );

    const o = ziguard.any(OpenUnion);
    const o_tag: OpenTag = o;
    ziguard.assert(
        o_tag == .ok or o_tag == .retry,
        "non-exhaustive tagged union never emits unnamed tag",
    );

    const outer = ziguard.any(OuterUnion);
    const single = ziguard.any(SingleInhabited);
    ziguard.assert(single == .alive, "single inhabited variant selected");

    ziguard.cover(a == .empty);
    ziguard.cover(a == .scalar);
    ziguard.cover(a == .pair);
    ziguard.cover(s == .neg);
    ziguard.cover(s == .high);
    ziguard.cover(o == .ok);
    ziguard.cover(o == .retry);
    ziguard.cover(outer == .nested);
}

/// Must-pass: 32-variant tagged union uses compact 5-bit index selection.
pub export fn proof_union_32_variants_pass() void {
    const u = ziguard.any(Union32);
    const tag: u8 = @backingInt(std.meta.activeTag(u));
    ziguard.assert(tag < 32, "32-variant tag in 0..31");
    ziguard.cover(tag == 0);
    ziguard.cover(tag == 31);
}

/// Must-fail: reading an inactive union field triggers `inactiveUnionField`.
pub export fn proof_inactive_union_field_fail() void {
    const u = ziguard.any(ExplicitUnion);
    const val = u.beta;
    _ = val;
}

/// Must-fail-cover: assuming away a variant leaves its cover goal unsatisfied.
pub export fn proof_unreachable_variant_cover_fail() void {
    const u = ziguard.any(ExplicitUnion);
    ziguard.assume(u != .beta);
    ziguard.cover(u == .alpha);
    ziguard.cover(u == .beta);
}

/// Must-pass: `anyRange` across unsigned, full signed, equal, runtime, wide,
/// and zero-bit integer domains.
pub export fn proof_any_range_pass() void {
    const u = ziguard.anyRange(u8, 3, 11);
    ziguard.assert(u >= 3 and u <= 11, "unsigned range holds");

    const full_i16 = ziguard.anyRange(
        i16,
        std.math.minInt(i16),
        std.math.maxInt(i16),
    );
    ziguard.assert(full_i16 >= std.math.minInt(i16), "full i16 holds");

    const exact = ziguard.anyRange(u32, 7, 7);
    ziguard.assert(exact == 7, "equal bounds return exact value");

    const lo = ziguard.any(i8);
    const hi = ziguard.any(i8);
    ziguard.assume(lo <= hi);
    const dyn = ziguard.anyRange(i8, lo, hi);
    ziguard.assert(dyn >= lo and dyn <= hi, "runtime bounds hold");

    const wide = ziguard.anyRange(u128, 0, 5);
    ziguard.assert(wide <= 5, "u128 range holds");

    const zero = ziguard.anyRange(u0, 0, 0);
    ziguard.assert(zero == 0, "u0 range holds");

    ziguard.cover(u == 3);
    ziguard.cover(u == 11);
    ziguard.cover(full_i16 == std.math.minInt(i16));
    ziguard.cover(full_i16 == std.math.maxInt(i16));
    ziguard.cover(dyn == lo and lo < hi);
    ziguard.cover(wide == 5);
}

/// Must-fail: constant inverted range `min > max` fails loudly.
pub export fn proof_any_range_const_invalid_fail() void {
    const v = ziguard.anyRange(u16, 10, 5);
    ziguard.cover(v == 10);
}

/// Must-fail: symbolic inverted range `lo > hi` fails loudly.
pub export fn proof_any_range_runtime_invalid_fail() void {
    const lo = ziguard.any(i16);
    const hi = ziguard.any(i16);
    const v = ziguard.anyRange(i16, lo, hi);
    ziguard.cover(v == lo);
}

/// Must-pass: `anySlice` for `N == 0`, over-aligned `N == 7`, and `N == 6`.
pub export fn proof_any_slice_pass() void {
    var empty: [0]u8 = .{};
    const s0 = ziguard.anySlice(&empty);
    ziguard.assert(s0.len == 0, "empty backing yields empty slice");

    var backing7: [7]u16 align(8) = undefined;
    const s7 = ziguard.anySlice(&backing7);
    ziguard.assert(s7.len <= 7, "s7 length within backing");
    if (s7.len > 0) {
        ziguard.assert(s7[0] == backing7[0], "slice aliases backing storage");
    }

    var backing6: [6]u8 = undefined;
    const s6 = ziguard.anySlice(&backing6);
    ziguard.assert(s6.len <= 6, "s6 length within backing");

    ziguard.cover(s7.len == 0);
    ziguard.cover(s7.len == 7);
    ziguard.cover(s6.len == 6);
}

/// Must-pass: `anySlice` with `N == 65` (> 64) exercises runtime loop + unwind.
pub export fn proof_any_slice_large_65_pass() void {
    var big: [65]u8 = undefined;
    const s = ziguard.anySlice(&big);
    ziguard.assert(s.len <= 65, "65-byte slice bounded");
    ziguard.cover(s.len == 0);
    ziguard.cover(s.len == 65);
}

/// Must-fail: indexing `s[s.len]` on an `anySlice` triggers `outOfBounds`.
pub export fn proof_any_slice_oob_fail() void {
    var backing: [4]u8 = undefined;
    const s = ziguard.anySlice(&backing);
    const bad = s[s.len];
    _ = bad;
}
