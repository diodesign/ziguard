//! Pure verification and coverage verdict classifier for zkani.
//!
//! Centralizes the anti-drift soundness rules shared by `pipeline.zig` and
//! `pipeline/cover.zig` so `proofs/verdict_soundness_proof.zig` can formally
//! verify the exact production verdict logic with zero duplication.

const std = @import("std");
const cbmc = @import("../cbmc.zig");

pub const CBMC_EXIT_VERIFY_FAIL: u8 = 10;

pub const HarnessStatus = enum {
    passed,
    failed,
    cover_failed,
    no_body_error,
    bloat_error,
    compile_error,
    timeout,
    output_limit,
    tool_error,

    pub fn label(self: HarnessStatus) []const u8 {
        return switch (self) {
            .passed => "pass",
            .failed => "fail",
            .cover_failed => "cover_fail",
            .no_body_error => "no_body_error",
            .bloat_error => "bloat_error",
            .compile_error => "compile_error",
            .timeout => "timeout",
            .output_limit => "output_limit",
            .tool_error => "tool_error",
        };
    }
};

pub const VerifyStageInput = struct {
    exit_code: ?u8,
    prover_status: cbmc.ProverStatus,
    failed_count: usize,
    has_no_body: bool,
    has_error_msg: bool,
};

pub const CoverStageInput = struct {
    cover_enabled: bool,
    allow_no_cover: bool,
    cover_exit_zero: bool,
    cover_has_error: bool,
    total_goals: usize,
    covered_goals: usize,
    unsat_count: usize,
};

/// Classifies the CBMC safety-verification stage without allowing silent
/// false passes on `no-body`, tool errors, non-zero exits, or failed checks.
pub fn classifyVerifyStage(in: VerifyStageInput) HarnessStatus {
    if (in.has_no_body) return .no_body_error;
    if (in.has_error_msg) return .tool_error;
    const code = in.exit_code orelse return .tool_error;
    if (code != 0 and code != CBMC_EXIT_VERIFY_FAIL) return .tool_error;
    if (code == 0 and in.prover_status == .success and in.failed_count == 0) {
        return .passed;
    }
    return .failed;
}

/// Classifies the CBMC `--drop-unused-functions --cover cover` reachability
/// stage, rejecting zero-goal harnesses (unless `--allow-no-cover` is set)
/// and any unsatisfied coverage goal.
pub fn classifyCoverStage(in: CoverStageInput) HarnessStatus {
    if (!in.cover_enabled) return .passed;
    if (!in.cover_exit_zero or in.cover_has_error) return .tool_error;
    if (in.total_goals == 0 and !in.allow_no_cover) return .cover_failed;
    if (in.covered_goals != in.total_goals or in.unsat_count > 0) {
        return .cover_failed;
    }
    return .passed;
}

/// Combines the safety-verification and reachability stages into a final
/// harness verdict. Returns `.passed` only when both stages pass.
pub fn classifyVerdict(
    verify_in: VerifyStageInput,
    cover_in: CoverStageInput,
) HarnessStatus {
    const verify_status = classifyVerifyStage(verify_in);
    if (verify_status != .passed) return verify_status;
    return classifyCoverStage(cover_in);
}

test "classifyVerdict enforces strict verify and cover soundness" {
    const ok_verify: VerifyStageInput = .{
        .exit_code = 0,
        .prover_status = .success,
        .failed_count = 0,
        .has_no_body = false,
        .has_error_msg = false,
    };
    const ok_cover: CoverStageInput = .{
        .cover_enabled = true,
        .allow_no_cover = false,
        .cover_exit_zero = true,
        .cover_has_error = false,
        .total_goals = 3,
        .covered_goals = 3,
        .unsat_count = 0,
    };

    try std.testing.expectEqual(
        HarnessStatus.passed,
        classifyVerdict(ok_verify, ok_cover),
    );

    var no_body = ok_verify;
    no_body.has_no_body = true;
    try std.testing.expectEqual(
        HarnessStatus.no_body_error,
        classifyVerdict(no_body, ok_cover),
    );

    var zero_goals = ok_cover;
    zero_goals.total_goals = 0;
    zero_goals.covered_goals = 0;
    try std.testing.expectEqual(
        HarnessStatus.cover_failed,
        classifyVerdict(ok_verify, zero_goals),
    );
}

test {
    std.testing.refAllDecls(@This());
}
