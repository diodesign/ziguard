//! Example: tagged union verification (`union(ExplicitEnum)` and
//! `union(NonExhaustiveEnum)`) with `ziguard.anyRange` and `ziguard.anySlice`.

const ziguard = @import("ziguard");

pub const panic = ziguard.panic;

pub const CommandKind = enum(u8) {
    nop = 0,
    set_limit = 1,
    transfer = 2,
};

pub const TransferPayload = struct {
    channel: u8,
    bytes: u16,
};

pub const Command = union(CommandKind) {
    nop: void,
    set_limit: u16,
    transfer: TransferPayload,
};

pub const OpenTag = enum(u8) {
    idle = 0,
    active = 1,
    _,
};

pub const OpenEvent = union(OpenTag) {
    idle: void,
    active: u16,
};

const MAX_PACKET_BYTES: usize = 8;

/// Computes a bounded cost metric for `cmd` under `max_quota`.
pub fn commandCost(cmd: Command, max_quota: u16) u16 {
    return switch (cmd) {
        .nop => 0,
        .set_limit => |lim| @min(lim, max_quota),
        .transfer => |tr| @min(tr.bytes, max_quota),
    };
}

/// Computes a loop-free boundary digest over a variable-length slice prefix.
pub fn packetDigest(packet: []const u8) u8 {
    if (packet.len == 0) return 0;
    return packet[0] ^ packet[packet.len - 1];
}

pub export fn proof_tagged_unions_and_helpers() void {
    const max_quota = ziguard.anyRange(u16, 1, 16);
    ziguard.assert(
        max_quota >= 1 and max_quota <= 16,
        "anyRange must respect inclusive bounds",
    );

    const cmd = ziguard.any(Command);
    const cost = commandCost(cmd, max_quota);
    ziguard.assert(cost <= max_quota, "command cost cannot exceed quota");
    if (cmd == .nop) {
        ziguard.assert(cost == 0, "nop command must have zero cost");
    }

    const ev = ziguard.any(OpenEvent);
    const ev_tag: OpenTag = ev;
    ziguard.assert(
        ev_tag == .idle or ev_tag == .active,
        "non-exhaustive tagged union only constructs declared variants",
    );

    var backing: [MAX_PACKET_BYTES]u8 = undefined;
    const packet = ziguard.anySlice(&backing);
    ziguard.assert(
        packet.len <= MAX_PACKET_BYTES,
        "anySlice length must not exceed backing array",
    );
    const digest = packetDigest(packet);
    if (packet.len == 0) {
        ziguard.assert(digest == 0, "empty packet must have zero digest");
    }
    if (packet.len == 1) {
        ziguard.assert(digest == 0, "single-byte packet XORs with itself");
    }

    ziguard.cover(cmd == .nop);
    ziguard.cover(cmd == .set_limit);
    ziguard.cover(cmd == .transfer);
    ziguard.cover(ev == .idle);
    ziguard.cover(ev == .active);
    ziguard.cover(max_quota == 1);
    ziguard.cover(max_quota == 16);
    ziguard.cover(packet.len == 0);
    ziguard.cover(packet.len == MAX_PACKET_BYTES);
}
