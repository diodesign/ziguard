//! Formal self-verification of ziguard's anti-drift verdict soundness.
//!
//! Directly imports `src/cli/pipeline.zig` (`--dep pipeline=...`) and proves:
//! 1. `process.termExitedZero` returns `true` iff `term == .exited(0)`.
//! 2. `verdict.classifyVerdict` NEVER returns `.passed` on any verification
//!    failure, `no-body`, tool error, non-zero exit, unsatisfied cover goal,
//!    or disallowed zero-goal cover — with 100% `ziguard.cover` reachability.
//! 3. `cbmc.trace.isNoiseLhs` never panics and filters internal CBMC symbols.
//! 4. `target.classifyLayout` and `target.checkHostCompat` reject every
//!    pointer-width, C-data-model, and byte-order mismatch loudly.

const std = @import("std");
const ziguard = @import("ziguard");
const pipeline = @import("pipeline");

pub const panic = ziguard.panic;

const verdict = pipeline.verdict;
const process = pipeline.process;
const target = pipeline.target;
const trace = pipeline.cbmc.trace;

const MAX_LHS_BUF: usize = 14;

pub export fn proof_term_exited_zero_soundness() void {
    const tag = ziguard.any(u2);
    const code = ziguard.any(u8);
    const sig = ziguard.any(std.posix.SIG);
    const unknown_val = ziguard.any(u32);

    const term: std.process.Child.Term = switch (tag) {
        0 => .{ .exited = code },
        1 => .{ .signal = sig },
        2 => .{ .stopped = sig },
        3 => .{ .unknown = unknown_val },
    };

    const is_zero = process.termExitedZero(term);
    const exit_code = process.termExitCode(term);

    ziguard.assert(
        is_zero == (tag == 0 and code == 0),
        "termExitedZero holds iff process exited with status 0",
    );
    if (tag == 0) {
        ziguard.assert(exit_code != null and exit_code.? == code, "exact code");
    } else {
        ziguard.assert(
            exit_code == null,
            "signal/stopped/unknown has null code",
        );
        ziguard.assert(
            !is_zero,
            "crashed/killed process never counts as exit 0",
        );
    }

    ziguard.cover(tag == 0 and code == 0);
    ziguard.cover(tag == 0 and code != 0);
    ziguard.cover(tag == 1);
    ziguard.cover(tag == 2);
    ziguard.cover(tag == 3);
}

pub export fn proof_verdict_classifier_soundness() void {
    const verify_in = ziguard.any(verdict.VerifyStageInput);
    const cover_in = ziguard.any(verdict.CoverStageInput);

    const status = verdict.classifyVerdict(verify_in, cover_in);

    // Anti-drift soundness invariants: no silent false passes.
    if (verify_in.has_no_body) {
        ziguard.assert(
            status == .no_body_error,
            "no-body failure must always yield no_body_error",
        );
    }
    if (verify_in.has_error_msg or verify_in.exit_code == null or
        verify_in.exit_code.? != 0 or verify_in.prover_status != .success or
        verify_in.failed_count > 0)
    {
        ziguard.assert(
            status != .passed,
            "any verify-stage anomaly must block pass verdict",
        );
    }
    if (cover_in.cover_enabled) {
        if (!cover_in.cover_exit_zero or cover_in.cover_has_error) {
            ziguard.assert(
                status != .passed,
                "cover tool failure must block pass verdict",
            );
        }
        if (cover_in.total_goals == 0 and !cover_in.allow_no_cover) {
            ziguard.assert(
                status != .passed,
                "zero cover goals without --allow-no-cover must fail loudly",
            );
        }
        if (cover_in.covered_goals != cover_in.total_goals or
            cover_in.unsat_count > 0)
        {
            ziguard.assert(
                status != .passed,
                "any unsatisfied cover goal must fail loudly",
            );
        }
    }

    // Exact completeness for `.passed`.
    if (status == .passed) {
        ziguard.assert(!verify_in.has_no_body, "pass implies no no-body");
        ziguard.assert(
            !verify_in.has_error_msg,
            "pass implies no verify error",
        );
        ziguard.assert(verify_in.exit_code.? == 0, "pass implies exit code 0");
        ziguard.assert(
            verify_in.prover_status == .success,
            "pass implies prover success",
        );
        ziguard.assert(verify_in.failed_count == 0, "pass implies 0 failures");
        if (cover_in.cover_enabled) {
            ziguard.assert(
                cover_in.cover_exit_zero,
                "pass implies cover exit 0",
            );
            ziguard.assert(
                !cover_in.cover_has_error,
                "pass implies no cov err",
            );
            ziguard.assert(
                cover_in.total_goals > 0 or cover_in.allow_no_cover,
                "pass implies non-empty or explicitly allowed cover goals",
            );
            ziguard.assert(
                cover_in.covered_goals == cover_in.total_goals and
                    cover_in.unsat_count == 0,
                "pass implies 100% satisfied cover goals",
            );
        }
    }

    // Reachability across every pass and fail verdict outcome.
    ziguard.cover(
        status == .passed and cover_in.cover_enabled and
            cover_in.total_goals > 0,
    );
    ziguard.cover(
        status == .passed and cover_in.cover_enabled and
            cover_in.total_goals == 0 and cover_in.allow_no_cover,
    );
    ziguard.cover(status == .passed and !cover_in.cover_enabled);
    ziguard.cover(status == .no_body_error);
    ziguard.cover(status == .tool_error);
    ziguard.cover(status == .failed);
    ziguard.cover(status == .cover_failed);
}

pub export fn proof_noise_lhs_filter_safety() void {
    const buf = ziguard.any([MAX_LHS_BUF]u8);
    const len = ziguard.any(usize);
    ziguard.assume(len <= MAX_LHS_BUF);
    const lhs = buf[0..len];

    const noisy = trace.isNoiseLhs(lhs);
    if (std.mem.startsWith(u8, lhs, "__CPROVER_")) {
        ziguard.assert(noisy, "__CPROVER_ internals are always filtered");
    }
    if (std.mem.startsWith(u8, lhs, "goto_symex$")) {
        ziguard.assert(noisy, "goto_symex$ internals are always filtered");
    }

    ziguard.cover(noisy);
    ziguard.cover(!noisy and len > 0);
}

pub export fn proof_target_layout_soundness() void {
    const ptr_bits = ziguard.any(u16);
    const long_bits = ziguard.any(u16);
    const int_bits = ziguard.any(u16);
    const is_big = ziguard.any(bool);

    const layout = target.classifyLayout(ptr_bits, long_bits, int_bits, is_big);
    if (layout) |lay| {
        ziguard.assert(int_bits == 32, "supported models have 32-bit C int");
        ziguard.assert(
            lay.data_model.ptrBits() == ptr_bits,
            "classified model preserves exact pointer bit width",
        );
        ziguard.assert(
            lay.data_model.longBits() == long_bits,
            "classified model preserves exact C long bit width",
        );
        ziguard.assert(
            (lay.endian == .big) == is_big,
            "classified layout preserves exact byte order",
        );
    } else {
        const supported = int_bits == 32 and
            ((ptr_bits == 64 and (long_bits == 64 or long_bits == 32)) or
                (ptr_bits == 32 and long_bits == 32));
        ziguard.assert(
            !supported,
            "every LP64/LLP64/ILP32 triple is classified",
        );
    }

    const req = ziguard.any(target.TargetLayout);
    const host = ziguard.any(target.TargetLayout);
    const compat = target.checkHostCompat(req, host);
    const exact_match = req.data_model == host.data_model and
        req.endian == host.endian;
    ziguard.assert(
        (compat == .ok) == exact_match,
        "checkHostCompat passes iff data model and endianness match exactly",
    );
    if (req.data_model.ptrBits() != host.data_model.ptrBits()) {
        ziguard.assert(
            compat == .ptr_width_mismatch,
            "pointer width divergence is classified accurately",
        );
    }

    ziguard.cover(layout != null and layout.?.data_model == .lp64);
    ziguard.cover(layout != null and layout.?.data_model == .llp64);
    ziguard.cover(layout != null and layout.?.data_model == .ilp32);
    ziguard.cover(layout == null);
    ziguard.cover(compat == .ok);
    ziguard.cover(compat == .ptr_width_mismatch);
    ziguard.cover(compat == .data_model_mismatch);
    ziguard.cover(compat == .endian_mismatch);
}
