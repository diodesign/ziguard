//! Core formal verification primitives for ziguard (Zig -> C -> CBMC).
//!
//! Proof harnesses import this module as `@import("ziguard")` and use `any`,
//! `anyRange`, `anySlice`, `assume`, `assert`, `cover`, and `CheckedAllocator`
//! to specify symbolic inputs, preconditions, safety properties, and
//! reachability checks.

const std = @import("std");
const allocator_mod = @import("lib/allocator.zig");

/// Loop-free Zig panic handler namespace for CBMC verification.
pub const panic = @import("lib/panic.zig");
/// Allocation failure injection policy for `CheckedAllocator`.
pub const OomMode = allocator_mod.OomMode;
/// Configuration options for `CheckedAllocator`.
pub const AllocatorOptions = allocator_mod.Options;
/// Ledger-checked, overflow-safe, single-buffer allocator for CBMC proofs.
pub const CheckedAllocator = allocator_mod.CheckedAllocator;

const WIDE_INT_CHUNK_BITS: u16 = 64;
const INLINE_ARRAY_UNROLL_LIMIT: usize = 64;
const ENUM_QUOTA_PER_VARIANT: usize = 4;
const ENUM_QUOTA_BASE: usize = 1000;
const UNION_QUOTA_PER_VARIANT: usize = 16;
const UNION_QUOTA_BASE: usize = 2000;
const MSG_ANY_RANGE = "ziguard.anyRange: min must be <= max";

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
/// - `void`, `bool`, and IEEE-754 `f32`/`f64`
/// - Signed and unsigned integers of any bit width (`i8`..`i256`+, `usize`,
///   `isize`, and arbitrary-width integers such as `u1`, `u3`, `i7`, `u24`)
/// - Enums (exhaustive enums constrained to declared tags; non-exhaustive
///   enums range over their full backing integer)
/// - Arrays `[N]E` (preserving any sentinel; `N > 64` uses a runtime `for`
///   loop and requires `--unwind >= N + 1`)
/// - Structs (regular, `packed`, `extern`; skips `comptime` fields)
/// - Optionals `?E` (`if (any(bool)) any(E) else null`)
/// - Tagged unions (`union(enum)`, `union(enum(Int))`, `union(ExplicitEnum)`,
///   `union(NonExhaustiveEnum)`; recursively populates inhabited payloads,
///   skips `noreturn` fields, and rejects untagged/`extern`/`packed` unions
///   and unions with no inhabited fields at compile time)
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
        .@"union" => |info| anyUnion(T, info),
        .optional => |info| if (any(bool)) any(info.child) else null,
        .pointer => @compileError(
            "ziguard.any: pointer/slice type '" ++ @typeName(T) ++
                "' is not supported because unconstrained addresses or " ++
                "slice lengths are unsound; instead construct a fixed-size " ++
                "backing array with ziguard.any([N]Elem) or " ++
                "ziguard.anySlice(&backing)",
        ),
        else => @compileError(
            "ziguard.any: unsupported type '" ++ @typeName(T) ++
                "' (" ++ @tagName(@typeInfo(T)) ++ ")",
        ),
    };
}

/// Returns a symbolic integer of type `T` in the inclusive range `[min, max]`.
///
/// Both bounds may be compile-time or runtime (symbolic) values. If
/// `min > max`, fails loudly via a CBMC assertion rather than emitting a
/// vacuous assumption. Only integer types are accepted; floats are rejected
/// at compile time because NaN and signed zeros break ordering.
pub fn anyRange(comptime T: type, min: T, max: T) T {
    if (@typeInfo(T) != .int) {
        @compileError(
            "ziguard.anyRange: expected integer type, got '" ++
                @typeName(T) ++ "'",
        );
    }
    if (min > max) violation(MSG_ANY_RANGE);
    const val = any(T);
    assume(val >= min and val <= max);
    return val;
}

/// Populates a caller-owned backing array `backing` (`*[N]T`) in place with
/// symbolic elements and returns a prefix slice `backing[0..len]` with
/// symbolic length `0 <= len <= N`.
///
/// Requiring caller-owned storage guarantees the returned slice never dangles.
/// Arrays with `N == 0` return `backing[0..0]` with no symbolic calls. Arrays
/// with `1 <= N <= 64` populate via `inline for` (zero runtime loops); arrays
/// with `N > 64` use a runtime `for` loop and require `--unwind >= N + 1`
/// when unwinding assertions are active.
pub fn anySlice(backing: anytype) SliceOfBacking(@TypeOf(backing)) {
    const arr_info = @typeInfo(
        @typeInfo(@TypeOf(backing)).pointer.child,
    ).array;
    if (arr_info.len == 0) return backing[0..0];
    if (arr_info.len <= INLINE_ARRAY_UNROLL_LIMIT) {
        inline for (0..arr_info.len) |i| backing[i] = any(arr_info.child);
    } else {
        for (0..arr_info.len) |i| backing[i] = any(arr_info.child);
    }
    const LenInt = std.math.IntFittingRange(0, arr_info.len);
    const raw_len = any(LenInt);
    if (@as(usize, std.math.maxInt(LenInt)) > arr_info.len) {
        assume(raw_len <= arr_info.len);
    }
    const len: usize = raw_len;
    return backing[0..len];
}

// Private helper duplicated between `lib.zig` and `lib/allocator.zig` to keep
// it out of the public API and outside `refAllDecls` during native `zig test`.
fn violation(comptime msg: []const u8) noreturn {
    const Helper = struct {
        noinline fn fail() noreturn {
            @branchHint(.cold);
            @setRuntimeSafety(false);
            assert(false, msg);
            assume(false);
            unreachable;
        }
    };
    Helper.fail();
}

fn SliceOfBacking(comptime PtrType: type) type {
    const err_ptr =
        "ziguard.anySlice: expected mutable pointer to backing array " ++
        "'*[N]T', got '" ++ @typeName(PtrType) ++ "'";
    const ptr_info = switch (@typeInfo(PtrType)) {
        .pointer => |p| p,
        else => @compileError(err_ptr),
    };
    if (ptr_info.size != .one or ptr_info.attrs.@"const" or
        ptr_info.attrs.@"volatile" or ptr_info.attrs.@"allowzero")
    {
        @compileError(err_ptr);
    }
    const arr_info = switch (@typeInfo(ptr_info.child)) {
        .array => |a| a,
        else => @compileError(err_ptr),
    };
    if (arr_info.sentinel() != null) {
        @compileError(
            "ziguard.anySlice: sentinel-terminated backing array '" ++
                @typeName(ptr_info.child) ++
                "' is not supported for variable-length prefix slices",
        );
    }
    if (ptr_info.attrs.@"align") |a| {
        if (a < @alignOf(arr_info.child)) {
            @compileError(
                "ziguard.anySlice: backing pointer alignment is smaller " ++
                    "than element alignment of '" ++
                    @typeName(arr_info.child) ++ "'",
            );
        }
    }
    return []arr_info.child;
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
            if (raw == @as(info.tag_type, val)) valid = true;
        }
        assume(valid);
    }
    return @fromBackingInt(raw);
}

fn anyArray(comptime T: type, comptime info: std.lang.Type.Array) T {
    var result: T = undefined;
    if (info.len <= INLINE_ARRAY_UNROLL_LIMIT) {
        inline for (0..info.len) |i| result[i] = any(info.child);
    } else {
        for (0..info.len) |i| result[i] = any(info.child);
    }
    if (info.sentinel()) |s| result[info.len] = s;
    return result;
}

fn anyStruct(comptime T: type, comptime info: std.lang.Type.Struct) T {
    var result: T = undefined;
    inline for (
        info.field_names,
        info.field_types,
        info.field_attrs,
    ) |name, FieldType, attrs| {
        if (!attrs.@"comptime") @field(result, name) = any(FieldType);
    }
    return result;
}

fn anyUnion(comptime T: type, comptime info: std.lang.Type.Union) T {
    if (info.tag_type == null) {
        @compileError(
            "ziguard.any: untagged union type '" ++ @typeName(T) ++
                "' has no tag discriminator; use a tagged union " ++
                "(union(enum)) or construct a specific variant with " ++
                "@unionInit(T, \"field\", ziguard.any(FieldType))",
        );
    }
    const quota =
        info.field_names.len * UNION_QUOTA_PER_VARIANT + UNION_QUOTA_BASE;
    @setEvalBranchQuota(quota);
    comptime var inhabited: usize = 0;
    inline for (info.field_types) |FT| {
        if (FT != noreturn) inhabited += 1;
    }
    if (inhabited == 0) {
        @compileError(
            "ziguard.any: cannot construct value of tagged union '" ++
                @typeName(T) ++ "' with no inhabited fields",
        );
    }
    const indices = comptime blk: {
        @setEvalBranchQuota(quota);
        var out: [inhabited]usize = undefined;
        var k: usize = 0;
        for (info.field_types, 0..) |FT, i| {
            if (FT != noreturn) {
                out[k] = i;
                k += 1;
            }
        }
        break :blk out;
    };
    if (inhabited == 1) {
        const fi = indices[0];
        return @unionInit(T, info.field_names[fi], any(info.field_types[fi]));
    }
    const last = inhabited - 1;
    const Index = std.math.IntFittingRange(0, last);
    const idx = any(Index);
    if (@as(usize, std.math.maxInt(Index)) > last) assume(idx <= last);
    inline for (indices[0..last], 0..) |fi, active| {
        if (idx == active) {
            return @unionInit(
                T,
                info.field_names[fi],
                any(info.field_types[fi]),
            );
        }
    }
    const fi = indices[last];
    return @unionInit(T, info.field_names[fi], any(info.field_types[fi]));
}

test "any constructs zero-bit primitives, arrays, sentinels, and structs" {
    const eq = std.testing.expectEqual;
    const S = struct {
        comptime magic: u8 = 0x5a,
        unit: void,
        zero: u0,
        small_arr: [4]u0,
        large_arr: [70]u0,
        sentinel_arr: [3:0]u0,
    };
    const s = any(S);
    try eq(@as(u8, 0x5a), s.magic);
    try eq({}, s.unit);
    try eq(@as(u0, 0), s.zero);
    try eq(@as(usize, 4), s.small_arr.len);
    try eq(@as(usize, 70), s.large_arr.len);
    try eq(@as(u0, 0), s.sentinel_arr[3]);
}

test "any constructs single-inhabited and 256-variant tagged unions" {
    const eq = std.testing.expectEqual;
    const Single = union(enum) { a: noreturn, only: void, b: noreturn };
    try eq(Single.only, any(Single));
    const Zero = union(enum) { zero: u0 };
    try eq(@as(u0, 0), any(Zero).zero);

    const Union256 = comptime blk: {
        @setEvalBranchQuota(10_000);
        const n = 256;
        var names: [n][]const u8 = undefined;
        var types: [n]type = undefined;
        const attrs: [n]std.lang.Type.Union.FieldAttributes = @splat(.{});
        var vals: [n]u16 = undefined;
        for (0..n) |i| {
            const d = [4]u8{
                'v',
                '0' + @as(u8, @intCast((i / 100) % 10)),
                '0' + @as(u8, @intCast((i / 10) % 10)),
                '0' + @as(u8, @intCast(i % 10)),
            };
            names[i] = &d;
            types[i] = if (i == 255) u0 else noreturn;
            vals[i] = @intCast(i);
        }
        const Tag = @Enum(u16, .exhaustive, &names, &vals);
        break :blk @Union(.auto, Tag, &names, &types, &attrs);
    };
    try eq(@as(u0, 0), any(Union256).v255);
}

test "anySlice empty array and verification primitive signatures" {
    const eq = std.testing.expectEqual;
    var empty: [0]u32 = .{};
    const slice = anySlice(&empty);
    try eq(@as(usize, 0), slice.len);
    try eq([]u32, @TypeOf(slice));
    try eq([]u8, SliceOfBacking(*align(8) [4]u8));
    try eq(OomMode.capacity_only, (AllocatorOptions{}).oom);
    const alloc_fn = @typeInfo(@TypeOf(CheckedAllocator(4).allocator)).@"fn";
    try eq(std.mem.Allocator, alloc_fn.return_type.?);
    try eq(void, @typeInfo(@TypeOf(assume)).@"fn".return_type.?);
    try eq(void, @typeInfo(@TypeOf(assert)).@"fn".return_type.?);
    try eq(void, @typeInfo(@TypeOf(cover)).@"fn".return_type.?);
}

test {
    std.testing.refAllDecls(@This());
    _ = @import("lib/panic.zig");
    _ = @import("lib/allocator.zig");
}
