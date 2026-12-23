//! Formal self-verification of zkani's anti-drift verdict soundness.
//!
//! Directly imports `src/cli/pipeline.zig` (`--dep pipeline=...`) and proves:
//! 1. `process.termExitedZero` returns `true` iff `term == .exited(0)`.
//! 2. `verdict.classifyVerdict` NEVER returns `.passed` on any verification
//!    failure, `no-body`, tool error, non-zero exit, unsatisfied cover goal,
//!    or disallowed zero-goal cover — with 100% `zkani.cover` reachability.
//! 3. `cbmc.trace.isNoiseLhs` never panics and filters internal CBMC symbols.

const std = @import("std");
const zkani = @import("zkani");
const pipeline = @import("pipeline");

pub const panic = zkani.panic;

const verdict = pipeline.verdict;
const process = pipeline.process;
const trace = pipeline.cbmc.trace;

const MAX_LHS_BUF: usize = 14;

pub export fn proof_term_exited_zero_soundness() void {
    const tag = zkani.any(u2);
    const code = zkani.any(u8);
    const sig = zkani.any(std.posix.SIG);
    const unknown_val = zkani.any(u32);

    const term: std.process.Child.Term = switch (tag) {
        0 => .{ .exited = code },
        1 => .{ .signal = sig },
        2 => .{ .stopped = sig },
        3 => .{ .unknown = unknown_val },
    };

    const is_zero = process.termExitedZero(term);
    const exit_code = process.termExitCode(term);

    zkani.assert(
        is_zero == (tag == 0 and code == 0),
        "termExitedZero holds iff process exited with status 0",
    );
    if (tag == 0) {
        zkani.assert(exit_code != null and exit_code.? == code, "exact code");
    } else {
        zkani.assert(exit_code == null, "signal/stopped/unknown has null code");
        zkani.assert(!is_zero, "crashed/killed process never counts as exit 0");
    }

    zkani.cover(tag == 0 and code == 0);
    zkani.cover(tag == 0 and code != 0);
    zkani.cover(tag == 1);
    zkani.cover(tag == 2);
    zkani.cover(tag == 3);
}

pub export fn proof_verdict_classifier_soundness() void {
    const verify_in = zkani.any(verdict.VerifyStageInput);
    const cover_in = zkani.any(verdict.CoverStageInput);

    const status = verdict.classifyVerdict(verify_in, cover_in);

    // Anti-drift soundness invariants: no silent false passes.
    if (verify_in.has_no_body) {
        zkani.assert(
            status == .no_body_error,
            "no-body failure must always yield no_body_error",
        );
    }
    if (verify_in.has_error_msg or verify_in.exit_code == null or
        verify_in.exit_code.? != 0 or verify_in.prover_status != .success or
        verify_in.failed_count > 0)
    {
        zkani.assert(
            status != .passed,
            "any verify-stage anomaly must block pass verdict",
        );
    }
    if (cover_in.cover_enabled) {
        if (!cover_in.cover_exit_zero or cover_in.cover_has_error) {
            zkani.assert(
                status != .passed,
                "cover tool failure must block pass verdict",
            );
        }
        if (cover_in.total_goals == 0 and !cover_in.allow_no_cover) {
            zkani.assert(
                status != .passed,
                "zero cover goals without --allow-no-cover must fail loudly",
            );
        }
        if (cover_in.covered_goals != cover_in.total_goals or
            cover_in.unsat_count > 0)
        {
            zkani.assert(
                status != .passed,
                "any unsatisfied cover goal must fail loudly",
            );
        }
    }

    // Exact completeness for `.passed`.
    if (status == .passed) {
        zkani.assert(!verify_in.has_no_body, "pass implies no no-body");
        zkani.assert(!verify_in.has_error_msg, "pass implies no verify error");
        zkani.assert(verify_in.exit_code.? == 0, "pass implies exit code 0");
        zkani.assert(
            verify_in.prover_status == .success,
            "pass implies prover success",
        );
        zkani.assert(verify_in.failed_count == 0, "pass implies 0 failures");
        if (cover_in.cover_enabled) {
            zkani.assert(cover_in.cover_exit_zero, "pass implies cover exit 0");
            zkani.assert(!cover_in.cover_has_error, "pass implies no cov err");
            zkani.assert(
                cover_in.total_goals > 0 or cover_in.allow_no_cover,
                "pass implies non-empty or explicitly allowed cover goals",
            );
            zkani.assert(
                cover_in.covered_goals == cover_in.total_goals and
                    cover_in.unsat_count == 0,
                "pass implies 100% satisfied cover goals",
            );
        }
    }

    // Reachability across every pass and fail verdict outcome.
    zkani.cover(
        status == .passed and cover_in.cover_enabled and
            cover_in.total_goals > 0,
    );
    zkani.cover(
        status == .passed and cover_in.cover_enabled and
            cover_in.total_goals == 0 and cover_in.allow_no_cover,
    );
    zkani.cover(status == .passed and !cover_in.cover_enabled);
    zkani.cover(status == .no_body_error);
    zkani.cover(status == .tool_error);
    zkani.cover(status == .failed);
    zkani.cover(status == .cover_failed);
}

pub export fn proof_noise_lhs_filter_safety() void {
    const buf = zkani.any([MAX_LHS_BUF]u8);
    const len = zkani.any(usize);
    zkani.assume(len <= MAX_LHS_BUF);
    const lhs = buf[0..len];

    const noisy = trace.isNoiseLhs(lhs);
    if (std.mem.startsWith(u8, lhs, "__CPROVER_")) {
        zkani.assert(noisy, "__CPROVER_ internals are always filtered");
    }
    if (std.mem.startsWith(u8, lhs, "goto_symex$")) {
        zkani.assert(noisy, "goto_symex$ internals are always filtered");
    }

    zkani.cover(noisy);
    zkani.cover(!noisy and len > 0);
}
