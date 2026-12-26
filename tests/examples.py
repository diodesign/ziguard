#!/usr/bin/env python3
"""End-to-end integration tests covering every example in `examples/`.

Verifies:
- `ziguard list --json examples` discovers every tour and showcase harness.
- Every must-pass tour example passes (exit 0, 100% cover, valid `--json`).
- Every must-fail tour example fails loudly (exit 1) with its exact expected
  reason, mapped `.zig:line:col`, and concrete counterexample where applicable.
- `examples/loops/ring_buffer.zig` passes with `--unwind 10` and fails on
  `unwinding assertion loop` with `--unwind 3`.
- Standalone `examples/showcase/` builds, runs, passes `zig build test`, and
  passes `zig build verify` (both host and `riscv64-freestanding`) using an
  ephemeral cache/prefix so the repository tree stays clean, and
  `examples/showcase/proofs/buggy_demo.zig` fails with a mapped
  counterexample.
- Zero `/tmp/ziguard-run-*` temporary directories leak.
"""

from __future__ import annotations

import json
import os
import sys
import tempfile
from pathlib import Path

from consumer import assert_contains, run_cmd

EXPECTED_HARNESSES = {
    "proof_align_up_buggy",
    "proof_align_up_fixed",
    "proof_bounds_and_panics",
    "proof_bounds_buggy",
    "proof_ring_buffer",
    "proof_vacuous_buggy",
    "proof_reachable_branches",
    "proof_page_entry_and_wire_types",
    "proof_fixed_buffer_allocator",
    "proof_checked_allocator_oom_and_leaks",
    "proof_allocator_leak_on_oom",
    "proof_tagged_unions_and_helpers",
    "proof_inactive_union_field_buggy",
    "proof_align_up_contract",
    "proof_split_and_overlap_invariants",
    "proof_bounds_helpers_contract",
    "proof_buggy_overlap_demo",
}


def assert_verify_pass_json(
    ziguard: str,
    repo: Path,
    extra_args: list[str],
    expected_cover: int,
    ctx: str,
) -> None:
    res = run_cmd([ziguard, "verify", "--json", *extra_args], cwd=repo)
    if res.returncode != 0:
        raise AssertionError(
            f"[{ctx}] expected exit 0, got {res.returncode}:\n"
            f"{res.stdout}{res.stderr}"
        )
    data = json.loads(res.stdout)
    assert data["failed"] == 0 and data["passed"] >= 1, (ctx, data)
    for row in data["results"]:
        assert row["status"] == "pass", (ctx, row)
        cov = row["cover"]
        assert cov["checked"] is True, (ctx, row)
        assert cov["total"] >= expected_cover, (ctx, row)
        assert cov["covered"] == cov["total"], (ctx, row)


def test_list_all_examples(ziguard: str, repo: Path) -> None:
    listed = run_cmd([ziguard, "list", "--json", "examples"], cwd=repo)
    if listed.returncode != 0:
        raise AssertionError(
            f"ziguard list examples failed:\n{listed.stdout}{listed.stderr}"
        )
    entries = json.loads(listed.stdout)
    discovered = {e["function"] for e in entries}
    missing = EXPECTED_HARNESSES - discovered
    if missing:
        raise AssertionError(
            f"missing discovered example harnesses: {sorted(missing)}"
        )


def test_must_pass_examples(ziguard: str, repo: Path) -> None:
    assert_verify_pass_json(
        ziguard,
        repo,
        ["examples/alignment/fixed.zig"],
        3,
        "align_up_fixed",
    )
    assert_verify_pass_json(
        ziguard,
        repo,
        ["examples/safety/checked.zig"],
        6,
        "bounds_and_panics",
    )
    assert_verify_pass_json(
        ziguard,
        repo,
        ["--unwind", "10", "examples/loops/ring_buffer.zig"],
        4,
        "ring_buffer_unwind_10",
    )
    assert_verify_pass_json(
        ziguard,
        repo,
        ["examples/reachability/branches.zig"],
        6,
        "reachable_branches",
    )
    assert_verify_pass_json(
        ziguard,
        repo,
        ["examples/structures/page_entry.zig"],
        8,
        "page_entry_host",
    )
    assert_verify_pass_json(
        ziguard,
        repo,
        [
            "--target",
            "riscv64-freestanding",
            "examples/structures/page_entry.zig",
        ],
        8,
        "page_entry_riscv64",
    )
    assert_verify_pass_json(
        ziguard,
        repo,
        ["--object-bits", "10", "examples/allocators/checked.zig"],
        4,
        "allocators_checked_host",
    )
    assert_verify_pass_json(
        ziguard,
        repo,
        [
            "--object-bits",
            "10",
            "--target",
            "riscv64-freestanding",
            "examples/allocators/checked.zig",
        ],
        4,
        "allocators_checked_riscv64",
    )
    assert_verify_pass_json(
        ziguard,
        repo,
        ["examples/unions/commands.zig"],
        9,
        "unions_commands_host",
    )
    assert_verify_pass_json(
        ziguard,
        repo,
        [
            "--target",
            "riscv64-freestanding",
            "examples/unions/commands.zig",
        ],
        9,
        "unions_commands_riscv64",
    )


def test_must_fail_examples(ziguard: str, repo: Path) -> None:
    # 1. Integer overflow with concrete addr/alignment counterexample.
    ov = run_cmd(
        [ziguard, "verify", "--json", "examples/alignment/buggy.zig"],
        cwd=repo,
    )
    assert ov.returncode == 1
    ov_row = json.loads(ov.stdout)["results"][0]
    assert ov_row["status"] == "fail", ov_row
    assert_contains(
        ov_row["reason"], "Zig panic: integer overflow", "align_up_buggy"
    )
    assert ov_row["location"]["file"] == "examples/alignment/buggy.zig"
    assert ov_row["location"]["line"] == 15
    ov_vars = {v["name"] for v in ov_row["counterexample"]}
    assert "addr" in ov_vars and "alignment" in ov_vars, ov_vars

    # 2. Off-by-one slice bounds panic caught by ziguard.panic.outOfBounds.
    oob = run_cmd(
        [ziguard, "verify", "--json", "examples/safety/buggy.zig"],
        cwd=repo,
    )
    assert oob.returncode == 1
    oob_row = json.loads(oob.stdout)["results"][0]
    assert oob_row["status"] == "fail", oob_row
    assert_contains(
        oob_row["reason"], "Zig panic: index out of bounds", "bounds_buggy"
    )
    assert oob_row["location"]["file"] == "examples/safety/buggy.zig"
    assert oob_row["location"]["line"] == 15
    oob_vars = {v["name"] for v in oob_row["counterexample"]}
    assert "used" in oob_vars, oob_vars

    # 3. Insufficient loop unwind bound triggers CBMC unwinding assertion.
    unw = run_cmd(
        [
            ziguard,
            "verify",
            "--json",
            "--unwind",
            "3",
            "examples/loops/ring_buffer.zig",
        ],
        cwd=repo,
    )
    assert unw.returncode == 1
    unw_row = json.loads(unw.stdout)["results"][0]
    assert unw_row["status"] == "fail", unw_row
    assert_contains(
        unw_row["reason"], "unwinding assertion loop", "ring_buffer_unwind_3"
    )
    assert unw_row["location"]["file"] == "examples/loops/ring_buffer.zig"

    # 4. Contradictory assume caught loudly as unreachable cover goals.
    vac = run_cmd(
        [
            ziguard,
            "verify",
            "--json",
            "examples/reachability/vacuous.zig",
        ],
        cwd=repo,
    )
    assert vac.returncode == 1
    vac_row = json.loads(vac.stdout)["results"][0]
    assert vac_row["status"] == "cover_fail", vac_row
    assert_contains(
        vac_row["reason"], "unreachable cover goals", "vacuous_buggy"
    )
    assert any(
        "examples/reachability/vacuous.zig:20:" in g
        for g in vac_row["cover"]["unsatisfied"]
    ), vac_row

    # 5. Allocator leak on OOM caught loudly by `defer ca.assertNoLeaks()`.
    leak = run_cmd(
        [ziguard, "verify", "--json", "examples/allocators/buggy.zig"],
        cwd=repo,
    )
    assert leak.returncode == 1
    leak_row = json.loads(leak.stdout)["results"][0]
    assert leak_row["status"] == "fail", leak_row
    assert_contains(
        leak_row["reason"],
        "ziguard.assert failed: "
        "ziguard.CheckedAllocator: memory leak detected",
        "allocators_buggy",
    )
    assert leak_row["location"]["file"] == "examples/allocators/buggy.zig"
    assert leak_row["location"]["line"] == 28

    # 6. Inactive tagged union field read caught by `inactiveUnionField`.
    inact = run_cmd(
        [ziguard, "verify", "--json", "examples/unions/buggy.zig"],
        cwd=repo,
    )
    assert inact.returncode == 1
    inact_row = json.loads(inact.stdout)["results"][0]
    assert inact_row["status"] == "fail", inact_row
    assert_contains(
        inact_row["reason"],
        "Zig panic: access of inactive union field",
        "unions_buggy",
    )
    assert inact_row["location"]["file"] == "examples/unions/buggy.zig"
    assert inact_row["location"]["line"] == 17


def test_standalone_showcase(ziguard: str, repo: Path) -> None:
    showcase_dir = repo / "examples" / "showcase"
    with tempfile.TemporaryDirectory(prefix="ziguard-showcase-e2e-") as td:
        tmp = Path(td)
        cache_args = [
            "--cache-dir",
            str(tmp / "zig-cache"),
            "--prefix",
            str(tmp / "zig-out"),
        ]

        for step in ([], ["test"], ["verify"]):
            res = run_cmd(
                ["zig", "build", *step, *cache_args], cwd=showcase_dir
            )
            if res.returncode != 0:
                raise AssertionError(
                    f"showcase zig build {step} failed ({res.returncode}):\n"
                    f"{res.stdout}{res.stderr}"
                )

        run_res = run_cmd(
            ["zig", "build", "run", *cache_args], cwd=showcase_dir
        )
        if run_res.returncode != 0:
            raise AssertionError(
                f"showcase zig build run failed ({run_res.returncode}):\n"
                f"{run_res.stdout}{run_res.stderr}"
            )
        assert_contains(run_res.stdout, "aligned=0x2000", "showcase_run")
        assert_contains(run_res.stdout, "overlap=false", "showcase_run")

    buggy_demo = run_cmd(
        [
            ziguard,
            "verify",
            "--json",
            "--dep",
            "range_alloc=examples/showcase/src/range_alloc.zig",
            "examples/showcase/proofs/buggy_demo.zig",
        ],
        cwd=repo,
    )
    assert buggy_demo.returncode == 1
    row = json.loads(buggy_demo.stdout)["results"][0]
    assert row["status"] == "fail", row
    assert_contains(
        row["reason"],
        "ziguard.assert failed: adjacent split ranges must not overlap",
        "showcase_buggy",
    )
    assert (
        row["location"]["file"]
        == "examples/showcase/proofs/buggy_demo.zig"
    )
    assert row["location"]["line"] == 26
    cex_vars = {v["name"] for v in row["counterexample"]}
    assert (
        "region.base" in cex_vars
        and "region.len" in cex_vars
        and "offset" in cex_vars
    ), cex_vars
    assert all("!0@" not in v["value"] for v in row["counterexample"]), row
    assert all("$pad" not in v["name"] for v in row["counterexample"]), row


def test_bloat_lexer_bypass_regression(ziguard: str, repo: Path) -> None:
    """Quotes inside emitted C comments/chars must never hide panic bloat."""
    with tempfile.TemporaryDirectory(prefix="ziguard-bloat-lex-") as td:
        src = Path(td) / "quoted_ident_bloat.zig"
        src.write_text(
            'const ziguard = @import("ziguard");\n'
            'pub const @"weird\\"Type" = struct { x: u32 };\n'
            "pub export fn proof_quote_bloat() void {\n"
            '    const s: @"weird\\"Type" = .{ .x = ziguard.any(u32) };\n'
            "    const y = s.x + 1;\n"
            "    ziguard.cover(y == 1);\n"
            "}\n",
            encoding="utf-8",
        )
        res = run_cmd(
            [ziguard, "verify", "--json", "--timeout", "15", str(src)],
            cwd=repo,
        )
        assert res.returncode == 1, (res.returncode, res.stdout, res.stderr)
        row = json.loads(res.stdout)["results"][0]
        assert row["status"] == "bloat_error", row
        assert_contains(
            row["reason"], "pub const panic = ziguard.panic;", "bloat_lexer"
        )


def main() -> int:
    if len(sys.argv) != 2:
        print(
            "usage: examples.py <path-to-ziguard-binary>",
            file=sys.stderr,
        )
        return 2

    ziguard = str(Path(sys.argv[1]).resolve())
    repo = Path(__file__).resolve().parent.parent

    with tempfile.TemporaryDirectory(prefix="ziguard-ex-tmp-") as iso_tmp:
        prev_tmpdir = os.environ.get("TMPDIR")
        os.environ["TMPDIR"] = iso_tmp
        try:
            test_list_all_examples(ziguard, repo)
            test_must_pass_examples(ziguard, repo)
            test_must_fail_examples(ziguard, repo)
            test_standalone_showcase(ziguard, repo)
            test_bloat_lexer_bypass_regression(ziguard, repo)
        finally:
            if prev_tmpdir is None:
                os.environ.pop("TMPDIR", None)
            else:
                os.environ["TMPDIR"] = prev_tmpdir

        leaked = sorted(Path(iso_tmp).glob("ziguard-run-*"))
        if leaked:
            raise AssertionError(f"leaked temporary directories: {leaked}")

    print(
        "ziguard examples & standalone showcase integration tests: ALL PASSED"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
