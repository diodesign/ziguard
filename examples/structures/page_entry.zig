//! Example: rich Zig types — `packed struct(u64)`, `extern struct`, exhaustive
//! and non-exhaustive enums, backing-array slices, and NaN-safe IEEE-754 math.

const std = @import("std");
const ziguard = @import("ziguard");

pub const panic = ziguard.panic;

pub const CacheMode = enum(u2) {
    uncached = 0,
    write_combining = 1,
    write_through = 2,
    write_back = 3,
};

/// Generic 64-bit hardware page-table descriptor laid out with `packed struct`.
pub const PageEntry = packed struct(u64) {
    present: bool,
    writable: bool,
    user: bool,
    cache_mode: CacheMode,
    reserved: u5,
    pfn: u40,
    software_flags: u14,

    pub fn fromRaw(raw: u64) PageEntry {
        return @bitCast(raw);
    }

    pub fn toRaw(self: PageEntry) u64 {
        return @bitCast(self);
    }

    pub fn isUserWritable(self: PageEntry) bool {
        return self.present and self.user and self.writable;
    }
};

/// Non-exhaustive wire packet tag allowing unknown future protocol codes.
pub const PacketKind = enum(u8) {
    ping = 1,
    data = 2,
    ack = 3,
    _,
};

/// C-ABI `extern struct` wire header.
pub const FrameHeader = extern struct {
    magic: u16,
    version: u8,
    kind: PacketKind,
    payload_len: u16,
    checksum: u16,
};

pub const FRAME_MAGIC: u16 = 0x5a4b;
const MAX_PAYLOAD_LEN: usize = 8;

/// Computes a fast frame tag over `buf[0..hdr.payload_len]` by XORing the
/// packet kind with the first and last payload bytes when present.
pub fn frameChecksum(hdr: FrameHeader, buf: []const u8) ?u8 {
    if (hdr.magic != FRAME_MAGIC) return null;
    const len: usize = hdr.payload_len;
    if (len > buf.len) return null;
    const payload = buf[0..len];
    const kind_byte: u8 = @backingInt(hdr.kind);
    if (payload.len == 0) return kind_byte;
    return kind_byte ^ payload[0] ^ payload[payload.len - 1];
}

/// Maps `PacketKind` (including unknown values) to a priority class.
pub fn packetClass(kind: PacketKind) u8 {
    return switch (kind) {
        .ping => 1,
        .data => 2,
        .ack => 3,
        _ => 0,
    };
}

/// Clamps an IEEE-754 `f32` into `[0.0, 1.0]`, replacing NaN with `0.0`.
pub fn clampUnitF32(x: f32) f32 {
    if (std.math.isNan(x) or x < 0.0) return 0.0;
    if (x > 1.0) return 1.0;
    return x;
}

/// Clamps an IEEE-754 `f64` into `[lo, hi]`, replacing NaN with `lo`.
pub fn clampRangeF64(x: f64, lo: f64, hi: f64) f64 {
    if (std.math.isNan(x) or x < lo) return lo;
    if (x > hi) return hi;
    return x;
}

pub export fn proof_page_entry_and_wire_types() void {
    const entry = ziguard.any(PageEntry);
    const raw = entry.toRaw();
    const roundtrip = PageEntry.fromRaw(raw);

    ziguard.assert(
        roundtrip.pfn == entry.pfn,
        "pfn survives bitcast roundtrip",
    );
    ziguard.assert(
        roundtrip.cache_mode == entry.cache_mode,
        "cache_mode survives bitcast roundtrip",
    );
    if (entry.isUserWritable()) {
        ziguard.assert(
            (raw & 0x7) == 0x7,
            "present, writable, and user bits set low 3 bits",
        );
    }

    const hdr = ziguard.any(FrameHeader);
    const payload = ziguard.any([MAX_PAYLOAD_LEN]u8);
    const csum = frameChecksum(hdr, &payload);
    const cls = packetClass(hdr.kind);
    ziguard.assert(cls <= 3, "packet class is always in 0..3");
    if (csum != null) {
        ziguard.assert(
            hdr.magic == FRAME_MAGIC,
            "checksum requires valid magic",
        );
        ziguard.assert(
            hdr.payload_len <= MAX_PAYLOAD_LEN,
            "checksum bounds payload length",
        );
    }

    const sample_f32 = ziguard.any(f32);
    const unit = clampUnitF32(sample_f32);
    ziguard.assert(!std.math.isNan(unit), "clampUnitF32 never emits NaN");
    ziguard.assert(unit >= 0.0 and unit <= 1.0, "unit stays inside [0, 1]");

    const sample_f64 = ziguard.any(f64);
    const scaled = clampRangeF64(sample_f64, -10.0, 10.0);
    ziguard.assert(!std.math.isNan(scaled), "clampRangeF64 never emits NaN");
    ziguard.assert(
        scaled >= -10.0 and scaled <= 10.0,
        "scaled stays inside [-10, 10]",
    );

    ziguard.cover(entry.isUserWritable());
    ziguard.cover(!entry.present);
    ziguard.cover(csum != null and cls == 0);
    ziguard.cover(csum != null and cls == 2);
    ziguard.cover(csum == null);
    ziguard.cover(std.math.isNan(sample_f32));
    ziguard.cover(unit > 0.0 and unit < 1.0);
    ziguard.cover(std.math.isNan(sample_f64));
}
