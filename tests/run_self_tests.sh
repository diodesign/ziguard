#!/usr/bin/env bash
# zkani Batch 2 Drift-Prevention Self-Test Runner
#
# Compiles every self-test harness and Batch 1 example via:
#   zig build-obj -ofmt=c -> goto-cc -Wall -Wextra -> timeout 60 cbmc --json-ui
#
# Enforces strict anti-drift rules:
# - Zero warnings from `goto-cc -Wall -Wextra` on `shim/zkani_cbmc_shim.h` + emitted C.
# - Zero hosted panic bloat (`defaultPanic` / `Io_Threaded`) in emitted C.
# - Every must-pass harness passes ALL CBMC properties AND 100% of `zkani.cover`
#   goals (with `totalGoals > 0`), using `--drop-unused-functions` so sibling
#   proofs in multi-harness files do not cause false failures while helper
#   functions called by the target proof remain enforced.
# - Every must-fail verification harness exits 10 (never timeout/compile/no-body)
#   AND fails specifically on its expected CBMC assertion/panic/unwinding reason.
# - Every must-fail reachability harness fails loudly on unsatisfied `cover`
#   goals (even though CBMC exits 0 on `--cover cover`).

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"

for tool in zig goto-cc cbmc python3 timeout; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "ERROR: required tool '$tool' not found in PATH" >&2
        exit 1
    fi
done

TMP_DIR="$(mktemp -d /tmp/zkani-batch2-selftest-XXXXXX)"
cleanup() {
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT

exec python3 - "$REPO_ROOT" "$TMP_DIR" << 'PYEOF'
import json
import os
import re
import subprocess
import sys
from pathlib import Path

repo_root = Path(sys.argv[1])
tmp_dir = Path(sys.argv[2])
shim_path = repo_root / "shim" / "zkani_cbmc_shim.h"
lib_path = repo_root / "src" / "lib.zig"

CBMC_TIMEOUT_SECS = 60

# Discover Zig stdlib/zig.h include dir dynamically via `zig env`.
zig_env_out = subprocess.check_output(["zig", "env"], text=True)
m = re.search(r'\.lib_dir\s*=\s*"([^"]+)"', zig_env_out)
if not m:
    print("ERROR: failed to parse .lib_dir from `zig env`", file=sys.stderr)
    sys.exit(1)
zig_lib_dir = m.group(1)

compiled_cache: dict[tuple[str, str | None], Path] = {}
results: list[tuple[str, str, bool, str]] = []


def compile_zig_to_goto(rel_zig: str, target: str | None = None) -> Path:
    key = (rel_zig, target)
    if key in compiled_cache:
        return compiled_cache[key]

    tag = target or "host"
    safe_name = f"{rel_zig.replace('/', '__').replace('.zig', '')}__{tag}"
    out_c = tmp_dir / f"{safe_name}.c"
    out_goto = tmp_dir / f"{safe_name}.goto"

    zig_cmd = [
        "zig",
        "build-obj",
        "-ofmt=c",
        "--dep",
        "zkani",
        f"-Mroot={repo_root / rel_zig}",
        f"-Mzkani={lib_path}",
        f"-femit-bin={out_c}",
    ]
    if target is not None:
        zig_cmd.extend(["-target", target])

    zig_proc = subprocess.run(zig_cmd, capture_output=True, text=True)
    if zig_proc.returncode != 0:
        raise RuntimeError(
            f"zig build-obj failed for {rel_zig} ({tag}):\n{zig_proc.stdout}{zig_proc.stderr}"
        )

    # Anti-bloat guard: ensure hosted defaultPanic / Io.Threaded / DWARF was never pulled in.
    c_text = out_c.read_text(encoding="utf-8", errors="replace")
    for forbidden in ("debug_defaultPanic", "Io_Threaded", "Dwarf_"):
        if forbidden in c_text:
            raise RuntimeError(
                f"anti-bloat failure: generated C for {rel_zig} ({tag}) contains '{forbidden}'"
            )

    goto_cmd = [
        "goto-cc",
        "-Wall",
        "-Wextra",
        f"-I{zig_lib_dir}",
        "-include",
        str(shim_path),
        str(out_c),
        "-o",
        str(out_goto),
    ]
    goto_proc = subprocess.run(goto_cmd, capture_output=True, text=True)
    if goto_proc.returncode != 0:
        raise RuntimeError(
            f"goto-cc failed for {rel_zig} ({tag}):\n{goto_proc.stdout}{goto_proc.stderr}"
        )
    combined_warnings = (goto_proc.stdout + goto_proc.stderr).strip()
    if combined_warnings:
        raise RuntimeError(
            f"goto-cc -Wall -Wextra emitted warnings for {rel_zig} ({tag}):\n{combined_warnings}"
        )

    compiled_cache[key] = out_goto
    return out_goto


def run_cbmc_json(args: list[str]) -> tuple[int, list[dict]]:
    cmd = ["timeout", str(CBMC_TIMEOUT_SECS), "cbmc", "--json-ui", *args]
    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode == 124:
        raise RuntimeError(f"CBMC timed out after {CBMC_TIMEOUT_SECS}s: {' '.join(cmd)}")
    try:
        payload = json.loads(proc.stdout)
    except json.JSONDecodeError as exc:
        raise RuntimeError(
            f"CBMC did not emit valid JSON (exit={proc.returncode}): {exc}\n"
            f"STDOUT:\n{proc.stdout[:1000]}\nSTDERR:\n{proc.stderr[:1000]}"
        )
    if not isinstance(payload, list):
        raise RuntimeError(f"Unexpected CBMC JSON payload type: {type(payload)}")
    return proc.returncode, payload


def extract_verify_status(payload: list[dict]) -> tuple[str | None, list[dict]]:
    status = None
    prop_results: list[dict] = []
    for item in payload:
        if "cProverStatus" in item:
            status = item["cProverStatus"]
        if "result" in item and isinstance(item["result"], list):
            prop_results.extend(item["result"])
    return status, prop_results


def extract_cover_summary(payload: list[dict]) -> tuple[int, int, list[dict]]:
    for item in payload:
        if "goals" in item and "totalGoals" in item and "goalsCovered" in item:
            return int(item["goalsCovered"]), int(item["totalGoals"]), item["goals"]
    raise RuntimeError("CBMC --cover cover JSON output missing goals summary")


def check_verify_pass(
    label: str,
    rel_zig: str,
    func: str,
    *,
    unwind: int | None = None,
    check_cover: bool = True,
    target: str | None = None,
) -> None:
    try:
        goto_file = compile_zig_to_goto(rel_zig, target=target)
        args = [
            "--function",
            func,
            "--pointer-check",
            "--bounds-check",
            "--div-by-zero-check",
            "--unwinding-assertions",
        ]
        if unwind is not None:
            args.extend(["--unwind", str(unwind)])
        args.append(str(goto_file))

        rc, payload = run_cbmc_json(args)
        status, props = extract_verify_status(payload)
        failed = [p for p in props if p.get("status") != "SUCCESS"]
        if rc != 0 or status != "success" or failed:
            fail_desc = "; ".join(
                f"{p.get('property')}: {p.get('description')} ({p.get('status')})"
                for p in failed[:5]
            )
            raise RuntimeError(
                f"expected PASS but got rc={rc}, status={status}, failed=[{fail_desc}]"
            )

        detail = f"verify OK ({len(props)} properties)"
        if check_cover:
            cover_args = [
                "--drop-unused-functions",
                "--cover",
                "cover",
                "--function",
                func,
            ]
            if unwind is not None:
                cover_args.extend(["--unwind", str(unwind)])
            cover_args.append(str(goto_file))
            cov_rc, cov_payload = run_cbmc_json(cover_args)
            if cov_rc != 0:
                raise RuntimeError(f"cbmc --cover cover exited {cov_rc}")
            covered, total, goals = extract_cover_summary(cov_payload)
            unsat = [g for g in goals if g.get("status") != "satisfied"]
            if total == 0:
                raise RuntimeError(
                    "cover enforcement failure: 0 coverage goals were instrumented"
                )
            if covered != total or unsat:
                unsat_desc = "; ".join(
                    f"{g.get('goal')} ({g.get('description')})" for g in unsat[:5]
                )
                raise RuntimeError(
                    f"cover enforcement failure: {covered}/{total} satisfied; unsatisfied=[{unsat_desc}]"
                )
            detail += f", cover OK ({covered}/{total} goals)"

        results.append((label, "MUST-PASS", True, detail))
    except Exception as exc:
        results.append((label, "MUST-PASS", False, str(exc)))


def check_verify_fail(
    label: str,
    rel_zig: str,
    func: str,
    expected_reason: str,
    *,
    unwind: int | None = None,
    target: str | None = None,
) -> None:
    try:
        goto_file = compile_zig_to_goto(rel_zig, target=target)
        args = [
            "--function",
            func,
            "--pointer-check",
            "--bounds-check",
            "--div-by-zero-check",
            "--unwinding-assertions",
        ]
        if unwind is not None:
            args.extend(["--unwind", str(unwind)])
        args.append(str(goto_file))

        rc, payload = run_cbmc_json(args)
        status, props = extract_verify_status(payload)
        failed = [p for p in props if p.get("status") == "FAILURE"]

        if rc != 10 or status != "failure" or not failed:
            raise RuntimeError(
                f"expected verification FAILURE (rc=10) with '{expected_reason}', "
                f"got rc={rc}, status={status}, failed_count={len(failed)}"
            )

        # Anti-drift: NEVER allow a `no-body` failure to satisfy a must-fail test.
        no_body = [
            p
            for p in failed
            if "no-body" in (p.get("property") or "")
            or "no-body" in (p.get("description") or "")
        ]
        if no_body:
            raise RuntimeError(
                f"unexpected no-body failure: {no_body[0].get('property')}: {no_body[0].get('description')}"
            )

        matched = [
            p
            for p in failed
            if expected_reason in (p.get("description") or "")
            or expected_reason in (p.get("property") or "")
        ]
        unexpected = [
            p
            for p in failed
            if expected_reason not in (p.get("description") or "")
            and expected_reason not in (p.get("property") or "")
        ]
        if not matched or unexpected:
            actual = "; ".join(
                f"{p.get('property')}: {p.get('description')}" for p in failed[:5]
            )
            raise RuntimeError(
                f"failed for WRONG/EXTRA reason: expected only '{expected_reason}', actual=[{actual}]"
            )

        hit = matched[0]
        detail = f"caught [{hit.get('property')}] '{hit.get('description')}'"
        results.append((label, "MUST-FAIL", True, detail))
    except Exception as exc:
        results.append((label, "MUST-FAIL", False, str(exc)))


def check_cover_fail(
    label: str,
    rel_zig: str,
    func: str,
    *,
    expect_zero_goals: bool = False,
    unwind: int | None = None,
    target: str | None = None,
) -> None:
    try:
        goto_file = compile_zig_to_goto(rel_zig, target=target)
        cover_args = [
            "--drop-unused-functions",
            "--cover",
            "cover",
            "--function",
            func,
        ]
        if unwind is not None:
            cover_args.extend(["--unwind", str(unwind)])
        cover_args.append(str(goto_file))

        cov_rc, cov_payload = run_cbmc_json(cover_args)
        if cov_rc != 0:
            raise RuntimeError(f"cbmc --cover cover unexpectedly exited {cov_rc}")
        covered, total, goals = extract_cover_summary(cov_payload)
        if expect_zero_goals:
            if total != 0:
                raise RuntimeError(f"expected 0 cover goals, found {total}")
            detail = "caught 0 instrumented cover goals (rejected CBMC's 0/0 100.0%)"
            results.append((label, "MUST-FAIL-COVER", True, detail))
            return

        unsat = [g for g in goals if g.get("status") == "failed"]
        if total == 0:
            raise RuntimeError("expected >=1 cover goals, found 0")
        if not unsat or covered >= total:
            raise RuntimeError(
                f"expected unsatisfied cover goal, but {covered}/{total} were satisfied"
            )
        unsat_ids = ", ".join(g.get("goal", "?") for g in unsat)
        detail = f"caught unreachable cover ({covered}/{total} satisfied; failed: {unsat_ids})"
        results.append((label, "MUST-FAIL-COVER", True, detail))
    except Exception as exc:
        results.append((label, "MUST-FAIL-COVER", False, str(exc)))


# ---------------------------------------------------------------------------
# 1. Integer overflow (host)
# ---------------------------------------------------------------------------
check_verify_fail(
    "integer_overflow::unsigned_overflow",
    "tests/integer_overflow.zig",
    "proof_unsigned_overflow_fail",
    "Zig panic: integer overflow",
)
check_verify_fail(
    "integer_overflow::signed_overflow",
    "tests/integer_overflow.zig",
    "proof_signed_overflow_fail",
    "Zig panic: integer overflow",
)
check_verify_pass(
    "integer_overflow::overflow_safe",
    "tests/integer_overflow.zig",
    "proof_overflow_safe_pass",
)

# ---------------------------------------------------------------------------
# 2. Slice bounds (host)
# ---------------------------------------------------------------------------
check_verify_fail(
    "slice_bounds::oob_index",
    "tests/slice_bounds.zig",
    "proof_slice_oob_fail",
    "Zig panic: index out of bounds",
)
check_verify_fail(
    "slice_bounds::start_gt_end",
    "tests/slice_bounds.zig",
    "proof_slice_start_gt_end_fail",
    "Zig panic: start index is larger than end index",
)
check_verify_pass(
    "slice_bounds::checked_slice",
    "tests/slice_bounds.zig",
    "proof_slice_checked_pass",
)

# ---------------------------------------------------------------------------
# 3. Runtime panics: unwrap null, unreachable, div-by-zero, @panic, debug.assert
# ---------------------------------------------------------------------------
check_verify_fail(
    "runtime_panics::unwrap_null",
    "tests/runtime_panics.zig",
    "proof_unwrap_null_fail",
    "Zig panic: unwrap null",
)
check_verify_pass(
    "runtime_panics::unwrap_null_guarded",
    "tests/runtime_panics.zig",
    "proof_unwrap_null_guarded_pass",
)
check_verify_fail(
    "runtime_panics::unreachable",
    "tests/runtime_panics.zig",
    "proof_unreachable_fail",
    "Zig panic: reached unreachable",
)
check_verify_pass(
    "runtime_panics::unreachable_guarded",
    "tests/runtime_panics.zig",
    "proof_unreachable_guarded_pass",
)
check_verify_fail(
    "runtime_panics::div_by_zero",
    "tests/runtime_panics.zig",
    "proof_div_by_zero_fail",
    "Zig panic: division by zero",
)
check_verify_pass(
    "runtime_panics::div_by_zero_guarded",
    "tests/runtime_panics.zig",
    "proof_div_by_zero_guarded_pass",
)
check_verify_fail(
    "runtime_panics::at_panic",
    "tests/runtime_panics.zig",
    "proof_at_panic_fail",
    "Zig panic: @panic",
)
check_verify_pass(
    "runtime_panics::at_panic_guarded",
    "tests/runtime_panics.zig",
    "proof_at_panic_guarded_pass",
)
check_verify_fail(
    "runtime_panics::std_debug_assert",
    "tests/runtime_panics.zig",
    "proof_std_debug_assert_fail",
    "Zig panic: reached unreachable",
)
check_verify_pass(
    "runtime_panics::std_debug_assert_guarded",
    "tests/runtime_panics.zig",
    "proof_std_debug_assert_pass",
)

# ---------------------------------------------------------------------------
# 4. Vacuous assume & unreachable code caught by zkani.cover
# ---------------------------------------------------------------------------
check_cover_fail(
    "cover_reachability::vacuous_assume",
    "tests/cover_reachability.zig",
    "proof_vacuous_assume_fail",
)
check_cover_fail(
    "cover_reachability::cover_false",
    "tests/cover_reachability.zig",
    "proof_cover_false_fail",
)
check_cover_fail(
    "cover_reachability::unreachable_branch",
    "tests/cover_reachability.zig",
    "proof_unreachable_branch_fail",
)
check_verify_pass(
    "cover_reachability::reachable_branches_with_helper",
    "tests/cover_reachability.zig",
    "proof_reachable_branches_pass",
)
check_cover_fail(
    "cover_reachability::helper_cover_unreachable",
    "tests/cover_reachability.zig",
    "proof_helper_cover_unreachable_fail",
)
check_cover_fail(
    "cover_reachability::zero_cover_goals_rejected",
    "tests/cover_reachability.zig",
    "proof_zero_cover_goals_fail",
    expect_zero_goals=True,
)

# ---------------------------------------------------------------------------
# 5. Insufficient --unwind caught by --unwinding-assertions
# ---------------------------------------------------------------------------
check_verify_fail(
    "unwind_bounds::insufficient_unwind_4",
    "tests/unwind_bounds.zig",
    "proof_bounded_loop",
    "unwinding assertion loop",
    unwind=4,
)
check_verify_pass(
    "unwind_bounds::sufficient_unwind_10",
    "tests/unwind_bounds.zig",
    "proof_bounded_loop",
    unwind=10,
)

# ---------------------------------------------------------------------------
# 6. Pointer & struct invariants (backing arrays, packed/extern/opt/enums)
# ---------------------------------------------------------------------------
check_verify_pass(
    "pointers_and_structs::invariants_pass",
    "tests/pointers_and_structs.zig",
    "proof_struct_and_pointer_invariants_pass",
)
check_verify_pass(
    "pointers_and_structs::large_enum_1024_pass",
    "tests/pointers_and_structs.zig",
    "proof_large_enum_pass",
)
check_verify_fail(
    "pointers_and_structs::broken_struct_invariant",
    "tests/pointers_and_structs.zig",
    "proof_broken_struct_invariant_fail",
    "zkani.assert failed",
)
check_verify_fail(
    "pointers_and_structs::pointer_slice_oob",
    "tests/pointers_and_structs.zig",
    "proof_pointer_slice_oob_fail",
    "Zig panic: index out of bounds",
)

# ---------------------------------------------------------------------------
# 7. Batch 1 example regressions (host + x86_64-freestanding spot-checks)
# ---------------------------------------------------------------------------
check_verify_fail(
    "examples::align_up_buggy[host]",
    "examples/align_up_buggy.zig",
    "proof_align_up_buggy",
    "Zig panic: integer overflow",
)
check_verify_pass(
    "examples::align_up_fixed[host]",
    "examples/align_up_fixed.zig",
    "proof_align_up_fixed",
)
check_verify_fail(
    "examples::align_up_buggy[x86_64-freestanding]",
    "examples/align_up_buggy.zig",
    "proof_align_up_buggy",
    "Zig panic: integer overflow",
    target="x86_64-freestanding",
)
check_verify_pass(
    "examples::align_up_fixed[x86_64-freestanding]",
    "examples/align_up_fixed.zig",
    "proof_align_up_fixed",
    target="x86_64-freestanding",
)
check_verify_fail(
    "runtime_panics::div_by_zero[x86_64-freestanding]",
    "tests/runtime_panics.zig",
    "proof_div_by_zero_fail",
    "Zig panic: division by zero",
    target="x86_64-freestanding",
)
check_verify_fail(
    "slice_bounds::oob_index[x86_64-freestanding]",
    "tests/slice_bounds.zig",
    "proof_slice_oob_fail",
    "Zig panic: index out of bounds",
    target="x86_64-freestanding",
)

# ---------------------------------------------------------------------------
# Report summary
# ---------------------------------------------------------------------------
passed = sum(1 for _, _, ok, _ in results if ok)
failed = len(results) - passed

print(f"zkani self-test suite ({len(results)} cases, zig lib_dir={zig_lib_dir}):")
for label, kind, ok, detail in results:
    status_str = "PASS" if ok else "FAIL"
    print(f"  [{status_str}] ({kind:<15}) {label:<50} -> {detail}")

print(f"\nSummary: {passed}/{len(results)} passed, {failed} failed (goto-cc -Wall -Wextra: 0 warnings)")
sys.exit(0 if failed == 0 else 1)
PYEOF
