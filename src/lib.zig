//! Core formal verification primitives for zkani (Zig -> C -> CBMC).
//!
//! Proof harnesses import this module as `@import("zkani")` and use `any`,
//! `assume`, `assert`, and `cover` to specify symbolic inputs, preconditions,
//! safety properties, and reachability checks.

const std = @import("std");

// Dedicated CBMC panic helpers (defined in shim/zkani_cbmc_shim.h).
extern fn zkani_panic_call() void;
extern fn zkani_panic_sentinel_mismatch() void;
extern fn zkani_panic_unwrap_error() void;
extern fn zkani_panic_out_of_bounds() void;
extern fn zkani_panic_start_greater_than_end() void;
extern fn zkani_panic_inactive_union_field() void;
extern fn zkani_panic_slice_cast_len_remainder() void;
extern fn zkani_panic_reached_unreachable() void;
extern fn zkani_panic_unwrap_null() void;
extern fn zkani_panic_cast_to_null() void;
extern fn zkani_panic_incorrect_alignment() void;
extern fn zkani_panic_invalid_error_code() void;
extern fn zkani_panic_unexpected_error_code() void;
extern fn zkani_panic_integer_out_of_bounds() void;
extern fn zkani_panic_integer_overflow() void;
extern fn zkani_panic_shl_overflow() void;
extern fn zkani_panic_shr_overflow() void;
extern fn zkani_panic_divide_by_zero() void;
extern fn zkani_panic_exact_division_remainder() void;
extern fn zkani_panic_integer_part_out_of_bounds() void;
extern fn zkani_panic_corrupt_switch() void;
extern fn zkani_panic_shift_rhs_too_big() void;
extern fn zkani_panic_invalid_enum_value() void;
extern fn zkani_panic_for_len_mismatch() void;
extern fn zkani_panic_copy_len_mismatch() void;
extern fn zkani_panic_memcpy_alias() void;
extern fn zkani_panic_noreturn_returned() void;
extern fn zkani_panic_load_uninstantiable_type() void;

/// Loop-free Zig 0.17.0 panic handler namespace for CBMC verification.
///
/// All proof harness root files should declare `pub const panic = zkani.panic;`.
/// On hosted targets (such as `x86_64-linux`), `std.debug.defaultPanic` pulls in
/// ELF/DWARF unwinding, `std.Io.Threaded`, `std.Io.Writer` formatting loops, and
/// allocator machinery on every Zig runtime safety check, which bloats emitted C
/// and causes CBMC timeouts or memory blowups. Setting `pub const panic = zkani.panic;`
/// routes every Zig 0.17.0 runtime safety check directly to a specific CBMC
/// `__CPROVER_assert(0, "Zig panic: ...")` + `__CPROVER_assume(0)` helper with
/// zero formatting loops on both hosted and freestanding targets.
pub const panic = struct {
    pub fn call(_: []const u8, _: ?usize) noreturn {
        @branchHint(.cold);
        @setRuntimeSafety(false);
        zkani_panic_call();
        unreachable;
    }

    pub fn sentinelMismatch(_: anytype, _: anytype) noreturn {
        @branchHint(.cold);
        @setRuntimeSafety(false);
        zkani_panic_sentinel_mismatch();
        unreachable;
    }

    pub fn unwrapError(_: anyerror) noreturn {
        @branchHint(.cold);
        @setRuntimeSafety(false);
        zkani_panic_unwrap_error();
        unreachable;
    }

    pub fn outOfBounds(_: usize, _: usize) noreturn {
        @branchHint(.cold);
        @setRuntimeSafety(false);
        zkani_panic_out_of_bounds();
        unreachable;
    }

    pub fn startGreaterThanEnd(_: usize, _: usize) noreturn {
        @branchHint(.cold);
        @setRuntimeSafety(false);
        zkani_panic_start_greater_than_end();
        unreachable;
    }

    pub fn inactiveUnionField(_: anytype, _: anytype) noreturn {
        @branchHint(.cold);
        @setRuntimeSafety(false);
        zkani_panic_inactive_union_field();
        unreachable;
    }

    pub fn sliceCastLenRemainder(_: usize) noreturn {
        @branchHint(.cold);
        @setRuntimeSafety(false);
        zkani_panic_slice_cast_len_remainder();
        unreachable;
    }

    pub fn reachedUnreachable() noreturn {
        @branchHint(.cold);
        @setRuntimeSafety(false);
        zkani_panic_reached_unreachable();
        unreachable;
    }

    pub fn unwrapNull() noreturn {
        @branchHint(.cold);
        @setRuntimeSafety(false);
        zkani_panic_unwrap_null();
        unreachable;
    }

    pub fn castToNull() noreturn {
        @branchHint(.cold);
        @setRuntimeSafety(false);
        zkani_panic_cast_to_null();
        unreachable;
    }

    pub fn incorrectAlignment() noreturn {
        @branchHint(.cold);
        @setRuntimeSafety(false);
        zkani_panic_incorrect_alignment();
        unreachable;
    }

    pub fn invalidErrorCode() noreturn {
        @branchHint(.cold);
        @setRuntimeSafety(false);
        zkani_panic_invalid_error_code();
        unreachable;
    }

    pub fn unexpectedErrorCode(_: anyerror) noreturn {
        @branchHint(.cold);
        @setRuntimeSafety(false);
        zkani_panic_unexpected_error_code();
        unreachable;
    }

    pub fn integerOutOfBounds() noreturn {
        @branchHint(.cold);
        @setRuntimeSafety(false);
        zkani_panic_integer_out_of_bounds();
        unreachable;
    }

    pub fn integerOverflow() noreturn {
        @branchHint(.cold);
        @setRuntimeSafety(false);
        zkani_panic_integer_overflow();
        unreachable;
    }

    pub fn shlOverflow() noreturn {
        @branchHint(.cold);
        @setRuntimeSafety(false);
        zkani_panic_shl_overflow();
        unreachable;
    }

    pub fn shrOverflow() noreturn {
        @branchHint(.cold);
        @setRuntimeSafety(false);
        zkani_panic_shr_overflow();
        unreachable;
    }

    pub fn divideByZero() noreturn {
        @branchHint(.cold);
        @setRuntimeSafety(false);
        zkani_panic_divide_by_zero();
        unreachable;
    }

    pub fn exactDivisionRemainder() noreturn {
        @branchHint(.cold);
        @setRuntimeSafety(false);
        zkani_panic_exact_division_remainder();
        unreachable;
    }

    pub fn integerPartOutOfBounds() noreturn {
        @branchHint(.cold);
        @setRuntimeSafety(false);
        zkani_panic_integer_part_out_of_bounds();
        unreachable;
    }

    pub fn corruptSwitch() noreturn {
        @branchHint(.cold);
        @setRuntimeSafety(false);
        zkani_panic_corrupt_switch();
        unreachable;
    }

    pub fn shiftRhsTooBig() noreturn {
        @branchHint(.cold);
        @setRuntimeSafety(false);
        zkani_panic_shift_rhs_too_big();
        unreachable;
    }

    pub fn invalidEnumValue() noreturn {
        @branchHint(.cold);
        @setRuntimeSafety(false);
        zkani_panic_invalid_enum_value();
        unreachable;
    }

    pub fn forLenMismatch() noreturn {
        @branchHint(.cold);
        @setRuntimeSafety(false);
        zkani_panic_for_len_mismatch();
        unreachable;
    }

    pub fn copyLenMismatch() noreturn {
        @branchHint(.cold);
        @setRuntimeSafety(false);
        zkani_panic_copy_len_mismatch();
        unreachable;
    }

    pub fn memcpyAlias() noreturn {
        @branchHint(.cold);
        @setRuntimeSafety(false);
        zkani_panic_memcpy_alias();
        unreachable;
    }

    pub fn noreturnReturned() noreturn {
        @branchHint(.cold);
        @setRuntimeSafety(false);
        zkani_panic_noreturn_returned();
        unreachable;
    }

    pub fn loadUninstantiableType() noreturn {
        @branchHint(.cold);
        @setRuntimeSafety(false);
        zkani_panic_load_uninstantiable_type();
        unreachable;
    }
};

// CBMC built-in verification primitives (backed by shim/zkani_cbmc_shim.h).
extern fn __CPROVER_assume(cond: bool) void;
extern fn __CPROVER_cover(cond: bool) void;
extern fn zkani_assert(cond: bool, msg_ptr: [*]const u8, msg_len: usize) void;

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
/// It is forwarded to `zkani_assert` without dereferencing so `--pointer-check`
/// and `--bounds-check` never raise false positives on slice metadata.
pub inline fn assert(cond: bool, msg: []const u8) void {
    zkani_assert(cond, msg.ptr, msg.len);
}

/// Marks a reachability goal for CBMC `--cover cover`.
///
/// Marked `inline` so each `zkani.cover(...)` call site emits its own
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
/// - Signed and unsigned integers of any bit width (`i8`..`i128`, `u8`..`u128`,
///   `isize`, `usize`, and arbitrary-width integers such as `u1`, `u3`, `i7`,
///   `u12`, `u24`) with exact value domain
/// - IEEE-754 floating-point types `f32` and `f64`
/// - Enums (exhaustive enums are constrained to valid declared tags via `assume`;
///   non-exhaustive enums range over all values of their backing tag type)
/// - Arrays `[N]E` (recursively populated, preserving any sentinel; arrays with
///   `len > 64` use a runtime `for` loop and require `--unwind >= len + 1` or
///   `--unwindset` when `--unwinding-assertions` is enabled)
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
                "zkani.any: unsupported floating-point type '" ++ @typeName(T) ++
                    "' (CBMC C math support is currently limited to f32 and f64)",
            ),
        },
        .@"enum" => |info| anyEnum(T, info),
        .array => |info| anyArray(T, info),
        .@"struct" => |info| anyStruct(T, info),
        .optional => |info| if (any(bool)) any(info.child) else null,
        .pointer => @compileError(
            "zkani.any: pointer/slice type '" ++ @typeName(T) ++
                "' is not supported because unconstrained addresses or slice lengths are unsound; " ++
                "instead construct a fixed-size backing array with zkani.any([N]Elem) and take a pointer or slice to it",
        ),
        else => @compileError(
            "zkani.any: unsupported type '" ++ @typeName(T) ++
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

        // Wide unsigned integers (e.g. u128, u96): assemble from 64-bit chunks
        // so we never rely on C ABI support for wider-than-64-bit return types.
        var acc: T = 0;
        comptime var remaining: u16 = info.bits;
        comptime var shift: u16 = 0;
        inline while (remaining > 0) {
            const chunk_bits: u16 = @min(remaining, 64);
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

        // Arbitrary-width and wide signed integers (e.g. i1, i7, i24, i128):
        // bit-casting an exact-width unsigned nondet preserves the complete
        // two's-complement domain [minInt(T), maxInt(T)] including negative values.
        const Unsigned = @Int(.unsigned, info.bits);
        return @bitCast(any(Unsigned));
    }
}

fn anyEnum(comptime T: type, comptime info: std.lang.Type.Enum) T {
    if (info.mode == .exhaustive and info.field_values.len == 0) {
        @compileError("zkani.any: cannot construct value of empty exhaustive enum '" ++ @typeName(T) ++ "'");
    }
    const raw = any(info.tag_type);
    if (info.mode == .exhaustive) {
        @setEvalBranchQuota(info.field_values.len * 4 + 1000);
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
    if (info.len <= 64) {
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
    inline for (info.field_names, info.field_types, info.field_attrs) |name, FieldType, attrs| {
        if (!attrs.@"comptime") {
            @field(result, name) = any(FieldType);
        }
    }
    return result;
}

test "panic namespace matches std.debug.no_panic and std.debug.simple_panic" {
    const no_panic_decls = @typeInfo(std.debug.no_panic).@"struct".decl_names;
    const simple_panic_decls = @typeInfo(std.debug.simple_panic).@"struct".decl_names;
    const zkani_panic_decls = @typeInfo(panic).@"struct".decl_names;

    inline for (no_panic_decls) |decl_name| {
        try std.testing.expect(@hasDecl(panic, decl_name));
    }
    inline for (simple_panic_decls) |decl_name| {
        try std.testing.expect(@hasDecl(panic, decl_name));
    }
    inline for (zkani_panic_decls) |decl_name| {
        try std.testing.expect(@hasDecl(std.debug.no_panic, decl_name));
    }
    try std.testing.expectEqual(no_panic_decls.len, zkani_panic_decls.len);
}

test "panic namespace method return types are noreturn" {
    const no_arg_methods = .{
        panic.reachedUnreachable,
        panic.unwrapNull,
        panic.castToNull,
        panic.incorrectAlignment,
        panic.invalidErrorCode,
        panic.integerOutOfBounds,
        panic.integerOverflow,
        panic.shlOverflow,
        panic.shrOverflow,
        panic.divideByZero,
        panic.exactDivisionRemainder,
        panic.integerPartOutOfBounds,
        panic.corruptSwitch,
        panic.shiftRhsTooBig,
        panic.invalidEnumValue,
        panic.forLenMismatch,
        panic.copyLenMismatch,
        panic.memcpyAlias,
        panic.noreturnReturned,
        panic.loadUninstantiableType,
    };
    inline for (no_arg_methods) |func| {
        const info = @typeInfo(@TypeOf(func)).@"fn";
        try std.testing.expectEqual(noreturn, info.return_type.?);
        try std.testing.expectEqual(@as(usize, 0), info.param_types.len);
    }

    try std.testing.expectEqual(noreturn, @typeInfo(@TypeOf(panic.call)).@"fn".return_type.?);
    try std.testing.expectEqual(noreturn, @typeInfo(@TypeOf(panic.unwrapError)).@"fn".return_type.?);
    try std.testing.expectEqual(noreturn, @typeInfo(@TypeOf(panic.outOfBounds)).@"fn".return_type.?);
    try std.testing.expectEqual(noreturn, @typeInfo(@TypeOf(panic.startGreaterThanEnd)).@"fn".return_type.?);
    try std.testing.expectEqual(noreturn, @typeInfo(@TypeOf(panic.sliceCastLenRemainder)).@"fn".return_type.?);
    try std.testing.expectEqual(noreturn, @typeInfo(@TypeOf(panic.unexpectedErrorCode)).@"fn".return_type.?);
    try std.testing.expectEqual(noreturn, @typeInfo(@TypeOf(panic.sentinelMismatch)).@"fn".return_type.?);
    try std.testing.expectEqual(noreturn, @typeInfo(@TypeOf(panic.inactiveUnionField)).@"fn".return_type.?);
}

test "any constructs zero-bit primitives, arrays, sentinels, and comptime-field structs" {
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
    try std.testing.expectEqual(void, @typeInfo(@TypeOf(assume)).@"fn".return_type.?);
    try std.testing.expectEqual(void, @typeInfo(@TypeOf(assert)).@"fn".return_type.?);
    try std.testing.expectEqual(void, @typeInfo(@TypeOf(cover)).@"fn".return_type.?);
}
