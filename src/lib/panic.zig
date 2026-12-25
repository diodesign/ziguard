//! Loop-free Zig 0.17.0 panic handler namespace for CBMC verification.
//!
//! Proof harness root files should declare `pub const panic = ziguard.panic;`.
//! On hosted targets (such as `x86_64-linux`), `std.debug.defaultPanic` pulls
//! in ELF/DWARF unwinding, `std.Io.Threaded`, `std.Io.Writer` formatting
//! loops, and allocator machinery on every Zig runtime safety check, which
//! bloats emitted C and causes CBMC timeouts or memory blowups. Setting
//! `pub const panic = ziguard.panic;` routes every Zig 0.17.0 runtime safety
//! check directly to a specific CBMC `__CPROVER_assert(0, "Zig panic: ...")`
//! plus `__CPROVER_assume(0)` helper with zero formatting loops on both
//! hosted and freestanding targets.

const std = @import("std");

// Dedicated CBMC panic helpers (defined in shim/cbmc.h).
extern fn ziguard_panic_call() void;
extern fn ziguard_panic_sentinel_mismatch() void;
extern fn ziguard_panic_unwrap_error() void;
extern fn ziguard_panic_out_of_bounds() void;
extern fn ziguard_panic_start_greater_than_end() void;
extern fn ziguard_panic_inactive_union_field() void;
extern fn ziguard_panic_slice_cast_len_remainder() void;
extern fn ziguard_panic_reached_unreachable() void;
extern fn ziguard_panic_unwrap_null() void;
extern fn ziguard_panic_cast_to_null() void;
extern fn ziguard_panic_incorrect_alignment() void;
extern fn ziguard_panic_invalid_error_code() void;
extern fn ziguard_panic_unexpected_error_code() void;
extern fn ziguard_panic_integer_out_of_bounds() void;
extern fn ziguard_panic_integer_overflow() void;
extern fn ziguard_panic_shl_overflow() void;
extern fn ziguard_panic_shr_overflow() void;
extern fn ziguard_panic_divide_by_zero() void;
extern fn ziguard_panic_exact_division_remainder() void;
extern fn ziguard_panic_integer_part_out_of_bounds() void;
extern fn ziguard_panic_corrupt_switch() void;
extern fn ziguard_panic_shift_rhs_too_big() void;
extern fn ziguard_panic_invalid_enum_value() void;
extern fn ziguard_panic_for_len_mismatch() void;
extern fn ziguard_panic_copy_len_mismatch() void;
extern fn ziguard_panic_memcpy_alias() void;
extern fn ziguard_panic_noreturn_returned() void;
extern fn ziguard_panic_load_uninstantiable_type() void;

pub fn call(_: []const u8, _: ?usize) noreturn {
    @branchHint(.cold);
    @setRuntimeSafety(false);
    ziguard_panic_call();
    unreachable;
}

pub fn sentinelMismatch(_: anytype, _: anytype) noreturn {
    @branchHint(.cold);
    @setRuntimeSafety(false);
    ziguard_panic_sentinel_mismatch();
    unreachable;
}

pub fn unwrapError(_: anyerror) noreturn {
    @branchHint(.cold);
    @setRuntimeSafety(false);
    ziguard_panic_unwrap_error();
    unreachable;
}

pub fn outOfBounds(_: usize, _: usize) noreturn {
    @branchHint(.cold);
    @setRuntimeSafety(false);
    ziguard_panic_out_of_bounds();
    unreachable;
}

pub fn startGreaterThanEnd(_: usize, _: usize) noreturn {
    @branchHint(.cold);
    @setRuntimeSafety(false);
    ziguard_panic_start_greater_than_end();
    unreachable;
}

pub fn inactiveUnionField(_: anytype, _: anytype) noreturn {
    @branchHint(.cold);
    @setRuntimeSafety(false);
    ziguard_panic_inactive_union_field();
    unreachable;
}

pub fn sliceCastLenRemainder(_: usize) noreturn {
    @branchHint(.cold);
    @setRuntimeSafety(false);
    ziguard_panic_slice_cast_len_remainder();
    unreachable;
}

pub fn reachedUnreachable() noreturn {
    @branchHint(.cold);
    @setRuntimeSafety(false);
    ziguard_panic_reached_unreachable();
    unreachable;
}

pub fn unwrapNull() noreturn {
    @branchHint(.cold);
    @setRuntimeSafety(false);
    ziguard_panic_unwrap_null();
    unreachable;
}

pub fn castToNull() noreturn {
    @branchHint(.cold);
    @setRuntimeSafety(false);
    ziguard_panic_cast_to_null();
    unreachable;
}

pub fn incorrectAlignment() noreturn {
    @branchHint(.cold);
    @setRuntimeSafety(false);
    ziguard_panic_incorrect_alignment();
    unreachable;
}

pub fn invalidErrorCode() noreturn {
    @branchHint(.cold);
    @setRuntimeSafety(false);
    ziguard_panic_invalid_error_code();
    unreachable;
}

pub fn unexpectedErrorCode(_: anyerror) noreturn {
    @branchHint(.cold);
    @setRuntimeSafety(false);
    ziguard_panic_unexpected_error_code();
    unreachable;
}

pub fn integerOutOfBounds() noreturn {
    @branchHint(.cold);
    @setRuntimeSafety(false);
    ziguard_panic_integer_out_of_bounds();
    unreachable;
}

pub fn integerOverflow() noreturn {
    @branchHint(.cold);
    @setRuntimeSafety(false);
    ziguard_panic_integer_overflow();
    unreachable;
}

pub fn shlOverflow() noreturn {
    @branchHint(.cold);
    @setRuntimeSafety(false);
    ziguard_panic_shl_overflow();
    unreachable;
}

pub fn shrOverflow() noreturn {
    @branchHint(.cold);
    @setRuntimeSafety(false);
    ziguard_panic_shr_overflow();
    unreachable;
}

pub fn divideByZero() noreturn {
    @branchHint(.cold);
    @setRuntimeSafety(false);
    ziguard_panic_divide_by_zero();
    unreachable;
}

pub fn exactDivisionRemainder() noreturn {
    @branchHint(.cold);
    @setRuntimeSafety(false);
    ziguard_panic_exact_division_remainder();
    unreachable;
}

pub fn integerPartOutOfBounds() noreturn {
    @branchHint(.cold);
    @setRuntimeSafety(false);
    ziguard_panic_integer_part_out_of_bounds();
    unreachable;
}

pub fn corruptSwitch() noreturn {
    @branchHint(.cold);
    @setRuntimeSafety(false);
    ziguard_panic_corrupt_switch();
    unreachable;
}

pub fn shiftRhsTooBig() noreturn {
    @branchHint(.cold);
    @setRuntimeSafety(false);
    ziguard_panic_shift_rhs_too_big();
    unreachable;
}

pub fn invalidEnumValue() noreturn {
    @branchHint(.cold);
    @setRuntimeSafety(false);
    ziguard_panic_invalid_enum_value();
    unreachable;
}

pub fn forLenMismatch() noreturn {
    @branchHint(.cold);
    @setRuntimeSafety(false);
    ziguard_panic_for_len_mismatch();
    unreachable;
}

pub fn copyLenMismatch() noreturn {
    @branchHint(.cold);
    @setRuntimeSafety(false);
    ziguard_panic_copy_len_mismatch();
    unreachable;
}

pub fn memcpyAlias() noreturn {
    @branchHint(.cold);
    @setRuntimeSafety(false);
    ziguard_panic_memcpy_alias();
    unreachable;
}

pub fn noreturnReturned() noreturn {
    @branchHint(.cold);
    @setRuntimeSafety(false);
    ziguard_panic_noreturn_returned();
    unreachable;
}

pub fn loadUninstantiableType() noreturn {
    @branchHint(.cold);
    @setRuntimeSafety(false);
    ziguard_panic_load_uninstantiable_type();
    unreachable;
}

test "panic namespace matches std.debug panic interfaces" {
    const Self = @This();
    const no_panic_decls = @typeInfo(std.debug.no_panic).@"struct".decl_names;
    const simple_decls =
        @typeInfo(std.debug.simple_panic).@"struct".decl_names;
    const ziguard_decls = @typeInfo(Self).@"struct".decl_names;

    inline for (no_panic_decls) |decl_name| {
        try std.testing.expect(@hasDecl(Self, decl_name));
    }
    inline for (simple_decls) |decl_name| {
        try std.testing.expect(@hasDecl(Self, decl_name));
    }
    inline for (ziguard_decls) |decl_name| {
        try std.testing.expect(@hasDecl(std.debug.no_panic, decl_name));
    }
    try std.testing.expectEqual(no_panic_decls.len, ziguard_decls.len);
}

test "panic namespace methods return noreturn" {
    const no_arg_methods = .{
        reachedUnreachable,
        unwrapNull,
        castToNull,
        incorrectAlignment,
        invalidErrorCode,
        integerOutOfBounds,
        integerOverflow,
        shlOverflow,
        shrOverflow,
        divideByZero,
        exactDivisionRemainder,
        integerPartOutOfBounds,
        corruptSwitch,
        shiftRhsTooBig,
        invalidEnumValue,
        forLenMismatch,
        copyLenMismatch,
        memcpyAlias,
        noreturnReturned,
        loadUninstantiableType,
    };
    inline for (no_arg_methods) |func| {
        const info = @typeInfo(@TypeOf(func)).@"fn";
        try std.testing.expectEqual(noreturn, info.return_type.?);
        try std.testing.expectEqual(@as(usize, 0), info.param_types.len);
    }

    try std.testing.expectEqual(
        noreturn,
        @typeInfo(@TypeOf(call)).@"fn".return_type.?,
    );
    try std.testing.expectEqual(
        noreturn,
        @typeInfo(@TypeOf(unwrapError)).@"fn".return_type.?,
    );
    try std.testing.expectEqual(
        noreturn,
        @typeInfo(@TypeOf(outOfBounds)).@"fn".return_type.?,
    );
    try std.testing.expectEqual(
        noreturn,
        @typeInfo(@TypeOf(startGreaterThanEnd)).@"fn".return_type.?,
    );
    try std.testing.expectEqual(
        noreturn,
        @typeInfo(@TypeOf(sliceCastLenRemainder)).@"fn".return_type.?,
    );
    try std.testing.expectEqual(
        noreturn,
        @typeInfo(@TypeOf(unexpectedErrorCode)).@"fn".return_type.?,
    );
    try std.testing.expectEqual(
        noreturn,
        @typeInfo(@TypeOf(sentinelMismatch)).@"fn".return_type.?,
    );
    try std.testing.expectEqual(
        noreturn,
        @typeInfo(@TypeOf(inactiveUnionField)).@"fn".return_type.?,
    );
}

// Note: `std.testing.refAllDecls(@This())` is intentionally omitted here
// because referencing all 28 panic functions forces the native `zig test`
// linker to resolve `extern fn ziguard_panic_*()` symbols provided only by
// `shim/cbmc.h`. Both tests above already verify every declaration via
// comptime reflection.
