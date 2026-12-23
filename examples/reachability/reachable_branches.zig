//! Example: finite state-machine invariants with 100% branch reachability.
//!
//! Verifies safety properties across all symbolic `(State, Event)` pairs and
//! proves via `zkani.cover` that every state and transition outcome is
//! genuinely reachable (non-vacuous).

const zkani = @import("zkani");

pub const panic = zkani.panic;

pub const State = enum(u8) {
    idle,
    active,
    draining,
    faulted,
};

pub const Event = enum(u8) {
    start,
    flush,
    complete,
    fault,
    reset,
};

/// Advances the controller state machine deterministically.
pub fn transition(state: State, event: Event) State {
    return switch (state) {
        .idle => switch (event) {
            .start => .active,
            .fault => .faulted,
            .flush, .complete, .reset => .idle,
        },
        .active => switch (event) {
            .flush => .draining,
            .fault => .faulted,
            .reset => .idle,
            .start, .complete => .active,
        },
        .draining => switch (event) {
            .complete, .reset => .idle,
            .fault => .faulted,
            .start, .flush => .draining,
        },
        .faulted => switch (event) {
            .reset => .idle,
            .start, .flush, .complete, .fault => .faulted,
        },
    };
}

pub export fn proof_reachable_branches() void {
    const state = zkani.any(State);
    const event = zkani.any(Event);
    const next = transition(state, event);

    // Safety invariants:
    // 1. A fault event always transitions to `.faulted`.
    if (event == .fault) {
        zkani.assert(next == .faulted, "fault always enters faulted state");
    }
    // 2. A reset event always recovers to `.idle`.
    if (event == .reset) {
        zkani.assert(next == .idle, "reset always recovers to idle");
    }
    // 3. Faulted state can only leave via `.reset`.
    if (state == .faulted and event != .reset) {
        zkani.assert(next == .faulted, "faulted state stays latched");
    }
    // 4. Draining never jumps directly back to active.
    if (state == .draining) {
        zkani.assert(next != .active, "draining cannot jump to active");
    }

    zkani.cover(next == .idle);
    zkani.cover(next == .active);
    zkani.cover(next == .draining);
    zkani.cover(next == .faulted);
    zkani.cover(state == .faulted and event == .reset);
    zkani.cover(state == .draining and event == .complete);
}
