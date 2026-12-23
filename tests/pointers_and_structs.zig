//! Self-test harnesses for pointers, slices into backing arrays, and
//! regular/`packed`/`extern` structs, optionals, and enums (including a
//! >=1000-variant exhaustive enum exercising `anyEnum`'s branch quota and
//! `@fromBackingInt`).

const ziguard = @import("ziguard");

pub const panic = ziguard.panic;

const Mode = enum(u8) {
    idle = 1,
    active = 4,
    fault = 9,
};

const OpenTag = enum(u8) {
    none = 0,
    _,
};

const Flags = packed struct(u16) {
    readable: bool,
    writable: bool,
    level: u6,
    reserved: u8,
};

const Header = extern struct {
    magic: u32,
    count: u16,
    flags: u16,
};

const Descriptor = struct {
    comptime version: u8 = 2,
    mode: Mode,
    tag: OpenTag,
    flags: Flags,
    header: Header,
    limit: ?u16,
};

const LargeEnum = blk: {
    @setEvalBranchQuota(20_000);
    const count = 1024;
    var names: [count][]const u8 = undefined;
    var values: [count]u16 = undefined;
    for (0..count) |i| {
        const digits = [5]u8{
            'e',
            '0' + @as(u8, @intCast((i / 1000) % 10)),
            '0' + @as(u8, @intCast((i / 100) % 10)),
            '0' + @as(u8, @intCast((i / 10) % 10)),
            '0' + @as(u8, @intCast(i % 10)),
        };
        names[i] = &digits;
        values[i] = @intCast(i);
    }
    break :blk @Enum(u16, .exhaustive, &names, &values);
};

fn updateViaPointer(ptr: *u32, delta: u32) void {
    ptr.* += delta;
}

/// Must-pass: pointer/slice operations over a fixed backing array plus
/// regular, `packed`, `extern`, optional, and enum invariants.
pub export fn proof_struct_and_pointer_invariants_pass() void {
    var backing = ziguard.any([6]u32);
    const slice: []u32 = backing[0..];
    const idx = ziguard.any(usize);
    ziguard.assume(idx < slice.len);
    ziguard.assume(slice[idx] <= 1000);

    const before = slice[idx];
    const elem_ptr: *u32 = &slice[idx];
    updateViaPointer(elem_ptr, 5);
    ziguard.assert(
        backing[idx] == before + 5,
        "pointer write must update backing array element",
    );

    const desc = ziguard.any(Descriptor);
    ziguard.assume(desc.header.count <= 6);
    ziguard.assume(desc.flags.reserved == 0);

    // Exhaustive enum must only take declared tags (1, 4, or 9).
    const mode_raw = @backingInt(desc.mode);
    ziguard.assert(
        mode_raw == 1 or mode_raw == 4 or mode_raw == 9,
        "exhaustive enum must match declared variants",
    );

    // Packed struct bit layout invariant: reserved high byte is zero.
    const raw_flags: u16 = @bitCast(desc.flags);
    ziguard.assert(
        (raw_flags >> 8) == 0,
        "packed struct reserved high byte must be zero",
    );

    // Comptime field preserved.
    ziguard.assert(desc.version == 2, "comptime field must keep default value");

    // Extern struct + optional derived remaining-capacity invariant.
    if (desc.limit) |lim| {
        if (desc.header.count <= lim) {
            const remaining = lim - desc.header.count;
            ziguard.assert(
                remaining + desc.header.count == lim,
                "remaining plus count must reconstruct optional limit",
            );
            ziguard.assert(
                remaining <= lim,
                "remaining capacity must not exceed optional limit",
            );
        }
    }

    ziguard.cover(desc.mode == .idle);
    ziguard.cover(desc.mode == .fault);
    ziguard.cover(desc.limit == null);
    ziguard.cover(desc.limit != null);
    ziguard.cover(desc.flags.readable and !desc.flags.writable);
}

/// Must-pass: >=1000-variant exhaustive enum compiles without caller
/// `@setEvalBranchQuota` and stays within its valid tag range.
pub export fn proof_large_enum_pass() void {
    const e = ziguard.any(LargeEnum);
    const raw = @backingInt(e);
    ziguard.assert(raw < 1024, "large exhaustive enum tag must be < 1024");
    ziguard.cover(raw == 0);
    ziguard.cover(raw == 1023);
}

/// Must-fail: intentionally broken struct invariant caught by `ziguard.assert`.
pub export fn proof_broken_struct_invariant_fail() void {
    const desc = ziguard.any(Descriptor);
    ziguard.assume(desc.flags.readable);
    // Bug: `writable` is unconstrained, so `readable` does not imply it.
    ziguard.assert(
        desc.flags.writable,
        "readable implies writable (intentional bug)",
    );
}

/// Must-fail: writing through a slice derived from a backing array with an
/// unchecked index triggers `outOfBounds`.
pub export fn proof_pointer_slice_oob_fail() void {
    var backing = ziguard.any([6]u32);
    const slice: []u32 = backing[0..];
    const idx = ziguard.any(usize);
    ziguard.assume(idx <= slice.len);
    const elem_ptr: *u32 = &slice[idx];
    elem_ptr.* = 0;
}

/// Must-fail: dereferencing a nullable C pointer without checking for null
/// is caught by CBMC `--pointer-check`.
pub export fn proof_null_c_ptr_fail() void {
    const flag = ziguard.any(bool);
    var val: u32 = 42;
    const ptr: [*c]u32 = if (flag) &val else null;
    const loaded = ptr[0];
    _ = loaded;
}

/// Must-pass: checking a C pointer for null before dereferencing is safe.
pub export fn proof_null_c_ptr_guarded_pass() void {
    const flag = ziguard.any(bool);
    var val = ziguard.any(u32);
    const ptr: [*c]u32 = if (flag) &val else null;
    if (ptr != null) {
        ziguard.assert(ptr[0] == val, "non-null C pointer reads val");
    }
    ziguard.cover(ptr == null);
    ziguard.cover(ptr != null);
}

/// Must-fail: converting a potentially zero address to a non-null pointer via
/// `@ptrFromInt` triggers `ziguard.panic.castToNull`.
pub export fn proof_cast_to_null_fail() void {
    const addr = ziguard.any(usize);
    ziguard.assume(addr <= 4096);
    const aligned = addr & ~@as(usize, 3);
    const ptr: *u32 = @ptrFromInt(aligned);
    _ = ptr;
}

/// Must-pass: rejecting address 0 before `@ptrFromInt` avoids `castToNull`.
pub export fn proof_cast_to_null_guarded_pass() void {
    const addr = ziguard.any(usize);
    ziguard.assume(addr >= 4 and addr <= 4096);
    const aligned = addr & ~@as(usize, 3);
    const ptr: *u32 = @ptrFromInt(aligned);
    ziguard.assert(@intFromPtr(ptr) == aligned, "non-null round-trip");
    ziguard.cover(aligned == 4);
    ziguard.cover(aligned == 4096);
}

noinline fn escapeStackSlot(out: *?*u32) void {
    var local: u32 = 123;
    out.* = &local;
}

/// Must-fail: dereferencing an escaped pointer to an expired stack frame is
/// caught by CBMC `--pointer-check` (`dereference failure: dead object`).
pub export fn proof_dangling_ptr_fail() void {
    var slot: ?*u32 = null;
    escapeStackSlot(&slot);
    const loaded = slot.?.*;
    _ = loaded;
}

noinline fn bindLiveSlot(target: *u32, out: *?*u32) void {
    target.* = 123;
    out.* = target;
}

/// Must-pass: dereferencing a pointer bound to caller-owned live storage
/// succeeds and preserves the written value.
pub export fn proof_live_ptr_pass() void {
    var backing = ziguard.any(u32);
    var slot: ?*u32 = null;
    bindLiveSlot(&backing, &slot);
    const loaded = slot.?.*;
    ziguard.assert(loaded == 123 and backing == 123, "live storage matches");
    ziguard.cover(slot != null);
}
