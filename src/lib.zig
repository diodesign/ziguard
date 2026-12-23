//! Core formal verification primitives for zkani (Zig -> C -> CBMC).
//!
//! Proof harnesses import this module as `@import("zkani")` and use `any`,
//! `assume`, `assert`, and `cover` to specify symbolic inputs, preconditions,
//! safety properties, and reachability checks.

const std = @import("std");

/// Loop-free panic handler namespace suitable for CBMC verification.
///
/// All proof harness root files should declare `pub const panic = zkani.panic;`.
/// On default hosted targets (such as `x86_64-linux`), `std.debug.defaultPanic`
/// pulls in ELF/DWARF unwinding, `std.Io.Threaded`, and allocator machinery on
/// every Zig runtime safety check (not only formatted panics such as slice
/// bounds checks), which bloats emitted C and causes CBMC timeouts or memory
/// blowups. Setting `pub const panic = zkani.panic;` routes every Zig runtime
/// safety check directly to `@trap()` (`zig_trap()`) with zero loops on both
/// hosted and freestanding targets.
pub const panic = std.debug.no_panic;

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
        var valid = false;
        inline for (info.field_values) |val| {
            if (raw == @as(info.tag_type, val)) {
                valid = true;
            }
        }
        assume(valid);
    }
    return @enumFromInt(raw);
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
