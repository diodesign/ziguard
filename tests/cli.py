#!/usr/bin/env python3
"""End-to-end integration tests for the ziguard CLI and build.zig helper.

Exercises `ziguard list`, `ziguard verify`, `--json`, source-location mapping,
counterexample extraction, null/dangling pointer & `@intCast` failures,
cover/unwind/bloat enforcement, target layout checks, security hardening
(`hardening.py`), and an external Zig consumer project (`consumer.py`).
"""

from __future__ import annotations

import json
import os
import sys
import tempfile
from pathlib import Path

from consumer import (
    assert_contains,
    run_cmd,
    test_downstream_consumer_build_zig,
    test_installed_prefix_beats_parent_shadowing,
)
from hardening import test_security_and_hardening_regressions
from release_checks import test_release_regressions


def test_align_up_cli(ziguard: str, repo: Path) -> None:
    fixed = run_cmd(
        [ziguard, "verify", "examples/alignment/fixed.zig"], cwd=repo
    )
    if fixed.returncode != 0:
        raise AssertionError(
            f"align_up_fixed failed ({fixed.returncode}):\n"
            f"{fixed.stdout}{fixed.stderr}"
        )
    assert_contains(fixed.stdout, "[PASS]", "align_up_fixed")
    assert_contains(fixed.stdout, "3/3 cover", "align_up_fixed")

    buggy = run_cmd(
        [ziguard, "verify", "examples/alignment/buggy.zig"], cwd=repo
    )
    assert buggy.returncode != 0
    assert_contains(buggy.stdout, "Zig panic: integer overflow", "buggy")
    assert_contains(
        buggy.stdout, "examples/alignment/buggy.zig:15:", "buggy_loc"
    )
    assert_contains(buggy.stdout, "addr =", "buggy_cex_addr")
    assert_contains(buggy.stdout, "alignment =", "buggy_cex_align")

    buggy_json = run_cmd(
        [
            ziguard,
            "verify",
            "--json",
            "examples/alignment/buggy.zig",
        ],
        cwd=repo,
    )
    assert buggy_json.returncode != 0
    data = json.loads(buggy_json.stdout)
    assert data["failed"] == 1 and data["passed"] == 0
    row = data["results"][0]
    assert row["location"]["file"] == "examples/alignment/buggy.zig"
    assert row["location"]["line"] == 15
    cex_names = {v["name"] for v in row["counterexample"]}
    assert "addr" in cex_names and "alignment" in cex_names


def test_drift_and_failure_modes(ziguard: str, repo: Path) -> None:
    vacuous = run_cmd(
        [
            ziguard,
            "verify",
            "--filter",
            "vacuous",
            "tests/cover_reachability.zig",
        ],
        cwd=repo,
    )
    assert vacuous.returncode != 0
    assert_contains(vacuous.stdout, "unreachable cover goals", "vacuous")
    assert_contains(
        vacuous.stdout, "tests/cover_reachability.zig:25:", "vacuous_loc"
    )

    zero_cov = run_cmd(
        [
            ziguard,
            "verify",
            "--filter",
            "zero_cover",
            "tests/cover_reachability.zig",
        ],
        cwd=repo,
    )
    assert zero_cov.returncode != 0
    assert_contains(zero_cov.stdout, "0 ziguard.cover goals", "zero_cov")

    allow_zero = run_cmd(
        [
            ziguard,
            "verify",
            "--allow-no-cover",
            "--filter",
            "zero_cover",
            "tests/cover_reachability.zig",
        ],
        cwd=repo,
    )
    assert allow_zero.returncode == 0

    for bad_opt in ("ReleaseFast", "ReleaseSmall"):
        rej = run_cmd(
            [
                ziguard,
                "verify",
                "--optimize",
                bad_opt,
                "examples/alignment/fixed.zig",
            ],
            cwd=repo,
        )
        assert rej.returncode == 2
        assert_contains(rej.stderr, "ReleaseSafe", f"reject_{bad_opt}")

    unwind_fail = run_cmd(
        [ziguard, "verify", "--unwind", "4", "tests/unwind_bounds.zig"],
        cwd=repo,
    )
    assert unwind_fail.returncode != 0
    assert_contains(
        unwind_fail.stdout, "unwinding assertion loop", "unwind_fail"
    )

    unwind_ok = run_cmd(
        [ziguard, "verify", "--unwind", "10", "tests/unwind_bounds.zig"],
        cwd=repo,
    )
    assert unwind_ok.returncode == 0

    _check_mapped_fail_json(
        ziguard,
        repo,
        "tests/slice_bounds.zig",
        "proof_slice_oob_fail",
        "index out of bounds",
        {"idx"},
    )
    _check_mapped_fail_json(
        ziguard,
        repo,
        "tests/runtime_panics.zig",
        "proof_unwrap_null_fail",
        "unwrap null",
        set(),
    )
    _check_mapped_fail_json(
        ziguard,
        repo,
        "tests/runtime_panics.zig",
        "proof_intcast_fail",
        "integer out of bounds",
        {"x"},
    )
    _check_mapped_fail_json(
        ziguard,
        repo,
        "tests/pointers_and_structs.zig",
        "proof_null_c_ptr_fail",
        "dereference failure: pointer NULL",
        {"flag"},
    )
    _check_mapped_fail_json(
        ziguard,
        repo,
        "tests/pointers_and_structs.zig",
        "proof_cast_to_null_fail",
        "cast causes pointer to be null",
        {"addr"},
    )
    _check_mapped_fail_json(
        ziguard,
        repo,
        "tests/pointers_and_structs.zig",
        "proof_dangling_ptr_fail",
        "dereference failure: dead object",
        {"slot"},
    )

    riscv = run_cmd(
        [
            ziguard,
            "verify",
            "--target",
            "riscv64-freestanding",
            "examples/alignment/fixed.zig",
        ],
        cwd=repo,
    )
    assert riscv.returncode == 0

    listed = run_cmd([ziguard, "list", "--json", "examples"], cwd=repo)
    assert listed.returncode == 0
    entries = json.loads(listed.stdout)
    fn_names = [e["function"] for e in entries]
    assert "proof_align_up_buggy" in fn_names
    assert "proof_align_up_fixed" in fn_names


def _check_mapped_fail_json(
    ziguard: str,
    repo: Path,
    zig_file: str,
    func_filter: str,
    expected_reason: str,
    required_vars: set[str],
    extra_args: tuple[str, ...] = (),
) -> None:
    res = run_cmd(
        [
            ziguard,
            "verify",
            "--json",
            *extra_args,
            "--filter",
            func_filter,
            zig_file,
        ],
        cwd=repo,
    )
    assert res.returncode == 1, (func_filter, res.stdout, res.stderr)
    row = json.loads(res.stdout)["results"][0]
    assert row["status"] == "fail", (func_filter, row)
    assert_contains(row["reason"], expected_reason, func_filter)
    assert row["location"] is not None, (func_filter, row)
    assert row["location"]["file"] == zig_file, (func_filter, row)
    assert row["location"]["line"] > 0, (func_filter, row)
    found_vars = {v["name"] for v in row["counterexample"]}
    missing = required_vars - found_vars
    if missing:
        raise AssertionError(
            f"[{func_filter}] missing counterexample vars {sorted(missing)}; "
            f"got {row['counterexample']}"
        )


def test_allocator_and_union_messages(ziguard: str, repo: Path) -> None:
    ca_pfx = "ziguard.assert failed: ziguard.CheckedAllocator: "
    alloc_cases = (
        ("proof_checked_leak_on_oom_fail", "memory leak detected"),
        (
            "proof_checked_double_free_aba_fail",
            "double free or invalid pointer",
        ),
        ("proof_checked_foreign_free_fail", "free of unowned pointer"),
        ("proof_checked_wrong_len_free_fail", "free with wrong length"),
        ("proof_checked_wrong_align_free_fail", "free with wrong alignment"),
        ("proof_checked_max_live_fail", "max_live exceeded"),
        (
            "proof_checked_resize_freed_fail",
            "resize of freed or invalid pointer",
        ),
        ("proof_checked_raw_alloc_zero_fail", "alloc with zero length"),
        (
            "proof_checked_raw_resize_zero_fail",
            "resize or remap to zero length",
        ),
    )
    for func, tail in alloc_cases:
        _check_mapped_fail_json(
            ziguard,
            repo,
            "tests/allocators.zig",
            func,
            ca_pfx + tail,
            set(),
            extra_args=("--object-bits", "10"),
        )

    rng_msg = "ziguard.assert failed: ziguard.anyRange: min must be <= max"
    inact_msg = "Zig panic: access of inactive union field"
    union_cases = (
        ("proof_any_range_const_invalid_fail", rng_msg),
        ("proof_any_range_runtime_invalid_fail", rng_msg),
        ("proof_inactive_union_field_fail", inact_msg),
    )
    for func, msg in union_cases:
        _check_mapped_fail_json(
            ziguard, repo, "tests/tagged_unions.zig", func, msg, set()
        )


def test_compile_error_rejections(ziguard: str, repo: Path) -> None:
    no_tag = "has no tag discriminator"
    no_inh = "with no inhabited fields"
    bad_ptr = "expected mutable pointer to backing array"
    bad_ml = "max_live must be in 1..64"
    sent_err = "sentinel-terminated backing array"
    cases = (
        (
            "bare_union",
            "const U = union { a: u8, b: u16 }; _ = ziguard.any(U);",
            no_tag,
        ),
        (
            "extern_union",
            "const U = extern union { a: u8, b: u16 }; _ = ziguard.any(U);",
            no_tag,
        ),
        (
            "packed_union",
            "const U = packed union { a: u8, b: u8 }; _ = ziguard.any(U);",
            no_tag,
        ),
        (
            "empty_union",
            "const U = union(enum) {}; _ = ziguard.any(U);",
            no_inh,
        ),
        (
            "all_noreturn",
            "const U = union(enum) { a: noreturn, b: noreturn }; "
            "_ = ziguard.any(U);",
            no_inh,
        ),
        (
            "any_range_f32",
            "_ = ziguard.anyRange(f32, 0.0, 1.0);",
            "expected integer type",
        ),
        (
            "slice_val",
            "const b: [4]u8 = undefined; _ = ziguard.anySlice(b);",
            bad_ptr,
        ),
        (
            "slice_const",
            "const b: [4]u8 = @splat(0); _ = ziguard.anySlice(&b);",
            bad_ptr,
        ),
        (
            "slice_sent",
            "var b: [4:0]u8 = undefined; _ = ziguard.anySlice(&b);",
            sent_err,
        ),
        ("ca_zero", "_ = ziguard.CheckedAllocator(0);", bad_ml),
        ("ca_65", "_ = ziguard.CheckedAllocator(65);", bad_ml),
    )
    with tempfile.TemporaryDirectory(prefix="ziguard-comptime-") as td:
        for name, body, needle in cases:
            src = Path(td) / f"{name}.zig"
            src.write_text(
                'const ziguard = @import("ziguard");\n'
                "pub const panic = ziguard.panic;\n"
                f"pub export fn proof_bad() void {{\n{body}\n}}\n",
                encoding="utf-8",
            )
            res = run_cmd([ziguard, "verify", "--json", str(src)], cwd=repo)
            assert res.returncode == 1, (name, res.stdout, res.stderr)
            row = json.loads(res.stdout)["results"][0]
            assert row["status"] == "compile_error", (name, row)
            assert_contains(row["reason"], needle, name)


def main() -> int:
    if len(sys.argv) != 2:
        print(
            "usage: cli.py <path-to-ziguard-binary>",
            file=sys.stderr,
        )
        return 2

    ziguard = str(Path(sys.argv[1]).resolve())
    repo = Path(__file__).resolve().parent.parent

    with tempfile.TemporaryDirectory(prefix="ziguard-cli-tmp-") as iso_tmp:
        prev_tmpdir = os.environ.get("TMPDIR")
        os.environ["TMPDIR"] = iso_tmp
        try:
            test_align_up_cli(ziguard, repo)
            test_drift_and_failure_modes(ziguard, repo)
            test_allocator_and_union_messages(ziguard, repo)
            test_compile_error_rejections(ziguard, repo)
            test_security_and_hardening_regressions(ziguard, repo)
            test_release_regressions(ziguard, repo)
            test_installed_prefix_beats_parent_shadowing(ziguard)
            test_downstream_consumer_build_zig(repo)
        finally:
            if prev_tmpdir is None:
                os.environ.pop("TMPDIR", None)
            else:
                os.environ["TMPDIR"] = prev_tmpdir

        leaked = sorted(Path(iso_tmp).glob("ziguard-run-*"))
        if leaked:
            raise AssertionError(f"leaked temporary directories: {leaked}")

    print(
        "ziguard CLI & downstream addVerifyStep integration tests: ALL PASSED"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
