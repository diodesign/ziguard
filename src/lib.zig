//! Core formal verification primitives for ziguard (Zig -> C -> CBMC).
//!
//! Proof harnesses import this module as `@import("ziguard")` and use `any`,
//! `assume`, `assert`, and `cover` to specify symbolic inputs, preconditions,
//! safety properties, and reachability checks.

const std = @import("std");

/// Loop-free Zig 0.17.0 panic handler namespace for CBMC verification.
pub const panic = @import("lib/panic.zig");

const WIDE_INT_CHUNK_BITS: u16 = 64;
const INLINE_ARRAY_UNROLL_LIMIT: usize = 64;
const ENUM_QUOTA_PER_VARIANT: usize = 4;
const ENUM_QUOTA_BASE: usize = 1000;

// CBMC built-in verification primitives (backed by shim/cbmc.h).
extern fn __CPROVER_assume(cond: bool) void;
extern fn __CPROVER_cover(cond: bool) void;
extern fn ziguard_assert(cond: bool, msg_ptr: [*]const u8, msg_len: usize) void;

// CBMC native nondeterminism primitives. CBMC treats any undefined function
// prefixed with `nondet_` as an unconstrained symbolic value generator of its
// return type without triggering `no-body` failures.
extern fn nondet_bool() bool;
extern fn nondet_u8() u8;
extern fn nondet_u16() u16;
extern fn nondet_u32() u32;
extern fn nondet_u64() u64;
extern fn nondet_i8() i8;
extern fn nondet_i16() i16;
extern fn nondet_i32() i32;
extern fn nondet_i64() i64;
extern fn nondet_f32() f32;
extern fn nondet_f64() f64;

/// Constrains symbolic execution to paths where `cond` holds.
pub inline fn assume(cond: bool) void {
    __CPROVER_assume(cond);
}

/// Verifies that `cond` holds on all reachable symbolic paths.
///
/// `msg` may be a string literal coerced to `[]const u8` or any runtime slice.
/// It is forwarded to `ziguard_assert` without dereferencing so
/// `--pointer-check` and `--bounds-check` never raise false positives on slice
/// metadata.
pub inline fn assert(cond: bool, msg: []const u8) void {
    ziguard_assert(cond, msg.ptr, msg.len);
}

/// Marks a reachability goal for CBMC `--cover cover`.
///
/// Marked `inline` so each `ziguard.cover(...)` call site emits its own
/// `__CPROVER_cover` call in the enclosing proof harness and is tracked as an
/// independent coverage goal.
pub inline fn cover(cond: bool) void {
    __CPROVER_cover(cond);
}

/// Returns an unconstrained nondeterministic value of type `T`.
///
/// Supported types:
/// - `void`
/// - `bool`
/// - Signed and unsigned integers of any bit width (`i8`..`i256`+,
///   `u8`..`u256`+, `isize`, `usize`, and arbitrary-width integers such as
///   `u1`, `u3`, `i7`, `u12`, `u24`) with exact value domain
/// - IEEE-754 floating-point types `f32` and `f64`
/// - Enums (exhaustive enums are constrained to valid declared tags via
///   `assume`; non-exhaustive enums range over all values of their backing
///   tag type)
/// - Arrays `[N]E` (recursively populated, preserving any sentinel; arrays
///   with `len > 64` use a runtime `for` loop and require `--unwind >= len + 1`
///   or `--unwindset` when `--unwinding-assertions` is enabled)
/// - Structs (regular, `packed`, `extern`; recursively populated, skipping
///   `comptime` fields)
/// - Optionals `?E` (`if (any(bool)) any(E) else null`)
pub fn any(comptime T: type) T {
    return switch (@typeInfo(T)) {
        .void => {},
        .bool => nondet_bool(),
        .int => |info| anyInt(T, info),
        .float => |info| switch (info.bits) {
            32 => nondet_f32(),
            64 => nondet_f64(),
            else => @compileError(
                "ziguard.any: unsupported floating-point type '" ++
                    @typeName(T) ++
                    "' (CBMC C math support is limited to f32 and f64)",
            ),
        },
        .@"enum" => |info| anyEnum(T, info),
        .array => |info| anyArray(T, info),
        .@"struct" => |info| anyStruct(T, info),
        .optional => |info| if (any(bool)) any(info.child) else null,
        .pointer => @compileError(
            "ziguard.any: pointer/slice type '" ++ @typeName(T) ++
                "' is not supported because unconstrained addresses or " ++
                "slice lengths are unsound; instead construct a fixed-size " ++
                "backing array with ziguard.any([N]Elem) and take a pointer " ++
                "or slice to it",
        ),
        else => @compileError(
            "ziguard.any: unsupported type '" ++ @typeName(T) ++
                "' (" ++ @tagName(@typeInfo(T)) ++ ")",
        ),
    };
}

fn anyInt(comptime T: type, comptime info: std.lang.Type.Int) T {
    if (info.bits == 0) return 0;

    if (info.signedness == .unsigned) {
        if (info.bits == 8) return @as(T, nondet_u8());
        if (info.bits == 16) return @as(T, nondet_u16());
        if (info.bits == 32) return @as(T, nondet_u32());
        if (info.bits == 64) return @as(T, nondet_u64());
        if (info.bits < 8) return @truncate(nondet_u8());
        if (info.bits < 16) return @truncate(nondet_u16());
        if (info.bits < 32) return @truncate(nondet_u32());
        if (info.bits < 64) return @truncate(nondet_u64());

        // Assemble wide unsigned integers from 64-bit chunks so we never rely
        // on C ABI support for wider-than-64-bit return types.
        var acc: T = 0;
        comptime var remaining: u16 = info.bits;
        comptime var shift: u16 = 0;
        inline while (remaining > 0) {
            const chunk_bits: u16 = @min(remaining, WIDE_INT_CHUNK_BITS);
            const Chunk = @Int(.unsigned, chunk_bits);
            const chunk: Chunk = any(Chunk);
            acc |= @as(T, chunk) << @intCast(shift);
            remaining -= chunk_bits;
            shift += chunk_bits;
        }
        return acc;
    } else {
        if (info.bits == 8) return @as(T, nondet_i8());
        if (info.bits == 16) return @as(T, nondet_i16());
        if (info.bits == 32) return @as(T, nondet_i32());
        if (info.bits == 64) return @as(T, nondet_i64());

        // Bit-casting an exact-width unsigned nondet preserves the complete
        // two's-complement domain [minInt(T), maxInt(T)].
        const Unsigned = @Int(.unsigned, info.bits);
        return @bitCast(any(Unsigned));
    }
}

fn anyEnum(comptime T: type, comptime info: std.lang.Type.Enum) T {
    if (info.mode == .exhaustive and info.field_values.len == 0) {
        @compileError(
            "ziguard.any: cannot construct value of empty exhaustive enum '" ++
                @typeName(T) ++ "'",
        );
    }
    const raw = any(info.tag_type);
    if (info.mode == .exhaustive) {
        @setEvalBranchQuota(
            info.field_values.len * ENUM_QUOTA_PER_VARIANT + ENUM_QUOTA_BASE,
        );
        var valid = false;
        inline for (info.field_values) |val| {
            if (raw == @as(info.tag_type, val)) {
                valid = true;
            }
        }
        assume(valid);
    }
    return @fromBackingInt(raw);
}

fn anyArray(comptime T: type, comptime info: std.lang.Type.Array) T {
    var result: T = undefined;
    if (info.len <= INLINE_ARRAY_UNROLL_LIMIT) {
        inline for (0..info.len) |i| {
            result[i] = any(info.child);
        }
    } else {
        for (0..info.len) |i| {
            result[i] = any(info.child);
        }
    }
    if (info.sentinel()) |s| {
        result[info.len] = s;
    }
    return result;
}

fn anyStruct(comptime T: type, comptime info: std.lang.Type.Struct) T {
    var result: T = undefined;
    inline for (
        info.field_names,
        info.field_types,
        info.field_attrs,
    ) |name, FieldType, attrs| {
        if (!attrs.@"comptime") {
            @field(result, name) = any(FieldType);
        }
    }
    return result;
}

test "any constructs zero-bit primitives, arrays, sentinels, and structs" {
    const ComptimeStruct = struct {
        comptime magic: u8 = 0x5a,
        unit: void,
        zero: u0,
        small_arr: [4]u0,
        large_arr: [70]u0,
        sentinel_arr: [3:0]u0,
    };

    const s = any(ComptimeStruct);
    try std.testing.expectEqual(@as(u8, 0x5a), s.magic);
    try std.testing.expectEqual({}, s.unit);
    try std.testing.expectEqual(@as(u0, 0), s.zero);
    try std.testing.expectEqual(@as(usize, 4), s.small_arr.len);
    try std.testing.expectEqual(@as(usize, 70), s.large_arr.len);
    try std.testing.expectEqual(@as(u0, 0), s.sentinel_arr[3]);
}

test "core verification primitive signatures" {
    try std.testing.expectEqual(
        void,
        @typeInfo(@TypeOf(assume)).@"fn".return_type.?,
    );
    try std.testing.expectEqual(
        void,
        @typeInfo(@TypeOf(assert)).@"fn".return_type.?,
    );
    try std.testing.expectEqual(
        void,
        @typeInfo(@TypeOf(cover)).@"fn".return_type.?,
    );
}

test {
    std.testing.refAllDecls(@This());
    _ = @import("lib/panic.zig");
}
