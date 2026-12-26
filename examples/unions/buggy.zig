//! Example: reading an inactive tagged union field without checking its tag.
//!
//! `readPayloadUnchecked` accesses `msg.ready` directly even when `msg` holds
//! `.idle`, triggering `ziguard.panic.inactiveUnionField`.

const ziguard = @import("ziguard");

pub const panic = ziguard.panic;

pub const Message = union(enum) {
    idle: void,
    ready: u32,
};

/// BUG: reads `.ready` without checking whether the active tag is `.ready`.
pub fn readPayloadUnchecked(msg: Message) u32 {
    return msg.ready;
}

pub export fn proof_inactive_union_field_buggy() void {
    const msg = ziguard.any(Message);
    const val = readPayloadUnchecked(msg);
    ziguard.cover(val == 0);
}
