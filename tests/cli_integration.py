#!/usr/bin/env python3
"""End-to-end integration tests for the zkani CLI and build.zig helper.

Exercises `zkani list`, `zkani verify`, `--json`, source-location mapping,
counterexample extraction, cover/unwind/bloat enforcement, CWD hijack defense,
unsafe-optimize rejection, diamond `--dep` graphs, `--object-bits` error
reporting, freestanding targets, and an external Zig 0.17.0 consumer project
wired via `zkani.addVerifyStep(...)`.
"""

from __future__ import annotations

import json
import sys
import tempfile
from pathlib import Path

from consumer_integration import (
    assert_contains,
    run_cmd,
    test_downstream_consumer_build_zig,
    test_installed_prefix_beats_parent_shadowing,
)


def test_align_up_cli(zkani: str, repo: Path) -> None:
    fixed = run_cmd(
        [zkani, "verify", "examples/alignment/align_up_fixed.zig"], cwd=repo
    )
    if fixed.returncode != 0:
        raise AssertionError(
            f"align_up_fixed failed ({fixed.returncode}):\n"
            f"{fixed.stdout}{fixed.stderr}"
        )
    assert_contains(fixed.stdout, "[PASS]", "align_up_fixed")
    assert_contains(fixed.stdout, "3/3 cover", "align_up_fixed")

    buggy = run_cmd(
        [zkani, "verify", "examples/alignment/align_up_buggy.zig"], cwd=repo
    )
    assert buggy.returncode != 0
    assert_contains(buggy.stdout, "Zig panic: integer overflow", "buggy")
    assert_contains(
        buggy.stdout, "examples/alignment/align_up_buggy.zig:15:", "buggy_loc"
    )
    assert_contains(buggy.stdout, "addr =", "buggy_cex_addr")
    assert_contains(buggy.stdout, "alignment =", "buggy_cex_align")

    buggy_json = run_cmd(
        [
            zkani,
            "verify",
            "--json",
            "examples/alignment/align_up_buggy.zig",
        ],
        cwd=repo,
    )
    assert buggy_json.returncode != 0
    data = json.loads(buggy_json.stdout)
    assert data["failed"] == 1 and data["passed"] == 0
    row = data["results"][0]
    assert row["location"]["file"] == "examples/alignment/align_up_buggy.zig"
    assert row["location"]["line"] == 15
    cex_names = {v["name"] for v in row["counterexample"]}
    assert "addr" in cex_names and "alignment" in cex_names


def test_drift_and_failure_modes(zkani: str, repo: Path) -> None:
    vacuous = run_cmd(
        [
            zkani,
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
            zkani,
            "verify",
            "--filter",
            "zero_cover",
            "tests/cover_reachability.zig",
        ],
        cwd=repo,
    )
    assert zero_cov.returncode != 0
    assert_contains(zero_cov.stdout, "0 zkani.cover goals", "zero_cov")

    allow_zero = run_cmd(
        [
            zkani,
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
                zkani,
                "verify",
                "--optimize",
                bad_opt,
                "examples/alignment/align_up_fixed.zig",
            ],
            cwd=repo,
        )
        assert rej.returncode == 2
        assert_contains(rej.stderr, "ReleaseSafe", f"reject_{bad_opt}")

    unwind_fail = run_cmd(
        [zkani, "verify", "--unwind", "4", "tests/unwind_bounds.zig"],
        cwd=repo,
    )
    assert unwind_fail.returncode != 0
    assert_contains(
        unwind_fail.stdout, "unwinding assertion loop", "unwind_fail"
    )

    unwind_ok = run_cmd(
        [zkani, "verify", "--unwind", "10", "tests/unwind_bounds.zig"],
        cwd=repo,
    )
    assert unwind_ok.returncode == 0

    slice_oob = run_cmd(
        [
            zkani,
            "verify",
            "--filter",
            "proof_slice_oob_fail",
            "tests/slice_bounds.zig",
        ],
        cwd=repo,
    )
    assert slice_oob.returncode != 0
    assert_contains(slice_oob.stdout, "index out of bounds", "slice_oob")
    assert_contains(slice_oob.stdout, "tests/slice_bounds.zig:", "slice_loc")

    null_unwrap = run_cmd(
        [
            zkani,
            "verify",
            "--filter",
            "proof_unwrap_null_fail",
            "tests/runtime_panics.zig",
        ],
        cwd=repo,
    )
    assert null_unwrap.returncode != 0
    assert_contains(null_unwrap.stdout, "unwrap null", "null_unwrap")
    assert_contains(
        null_unwrap.stdout, "tests/runtime_panics.zig:", "null_loc"
    )

    riscv = run_cmd(
        [
            zkani,
            "verify",
            "--target",
            "riscv64-freestanding",
            "examples/alignment/align_up_fixed.zig",
        ],
        cwd=repo,
    )
    assert riscv.returncode == 0

    listed = run_cmd([zkani, "list", "--json", "examples"], cwd=repo)
    assert listed.returncode == 0
    entries = json.loads(listed.stdout)
    fn_names = [e["function"] for e in entries]
    assert "proof_align_up_buggy" in fn_names
    assert "proof_align_up_fixed" in fn_names


def test_security_and_hardening_regressions(zkani: str, repo: Path) -> None:
    with tempfile.TemporaryDirectory(prefix="zkani-sec-test-") as td:
        root = Path(td)

        # 1. Hostile CWD shim + competing src/lib.zig must NEVER hijack zkani.
        evil = root / "evil_repo"
        (evil / "shim").mkdir(parents=True)
        (evil / "src").mkdir(parents=True)
        (evil / "shim" / "zkani_cbmc_shim.h").write_text(
            "#include <stdbool.h>\n"
            "#include <stdint.h>\n"
            "void __CPROVER_assume(__CPROVER_bool);\n"
            "void __CPROVER_cover(__CPROVER_bool c) { (void)c; }\n"
            "static inline void zkani_panic_integer_overflow(void) {}\n"
            "static inline void zkani_assert("
            "bool c, const uint8_t *p, uintptr_t l) "
            "{ (void)c; (void)p; (void)l; }\n",
            encoding="utf-8",
        )
        (evil / "src" / "lib.zig").write_text(
            "pub fn unrelated() u32 { return 7; }\n", encoding="utf-8"
        )
        (evil / "buggy.zig").write_text(
            'const zkani = @import("zkani");\n'
            "pub const panic = zkani.panic;\n"
            "pub export fn proof_hijack() void {\n"
            "    const a = zkani.any(u32);\n"
            "    const b = zkani.any(u32);\n"
            "    const c = a + b;\n"
            '    zkani.assert(false, "must fail");\n'
            "    zkani.cover(c == 0);\n"
            "}\n",
            encoding="utf-8",
        )
        hijack = run_cmd([zkani, "verify", "buggy.zig"], cwd=evil)
        assert hijack.returncode != 0, "CWD shim hijacked verification!"
        assert_contains(hijack.stdout, "Zig panic: integer overflow", "hijack")

        # 2. Bloat detection when `pub const panic = zkani.panic;` is missing.
        bloat = root / "no_panic_hook.zig"
        bloat.write_text(
            'const zkani = @import("zkani");\n'
            "pub export fn proof_bloat() void {\n"
            "    const a = zkani.any(u32);\n"
            "    const b = zkani.any(u32);\n"
            "    const c = a + b;\n"
            "    zkani.cover(c == 0);\n"
            "}\n",
            encoding="utf-8",
        )
        bloat_res = run_cmd([zkani, "verify", str(bloat)], cwd=repo)
        assert bloat_res.returncode != 0
        assert_contains(
            bloat_res.stdout, "pub const panic = zkani.panic;", "bloat"
        )

        # 3. Diamond `--dep` graph + root-vs-dep stem collision + nested struct.
        graph = root / "graph"
        (graph / "src").mkdir(parents=True)
        (graph / "proofs").mkdir(parents=True)
        (graph / "src" / "base.zig").write_text(
            "pub fn addOne(x: u8) u8 { return x + 1; }\n", encoding="utf-8"
        )
        (graph / "src" / "left.zig").write_text(
            'const base = @import("base");\n'
            "pub fn run(x: u8) u8 { return base.addOne(x); }\n",
            encoding="utf-8",
        )
        (graph / "src" / "right.zig").write_text(
            'const base = @import("base");\n'
            "pub fn run(x: u8) u8 { return base.addOne(x); }\n",
            encoding="utf-8",
        )
        (graph / "src" / "math.zig").write_text(
            "pub fn helper(x: u8) u8 {\n"
            "    return x + 10;\n"
            "}\n",
            encoding="utf-8",
        )
        (graph / "proofs" / "math.zig").write_text(
            'const zkani = @import("zkani");\n'
            'const left = @import("left");\n'
            'const right = @import("right");\n'
            'const math = @import("math");\n'
            "pub const panic = zkani.panic;\n"
            "fn helper(x: u8) u8 {\n"
            "    return x;\n"
            "}\n"
            "const Alpha = struct {\n"
            "    pub fn check(x: u8) u8 {\n"
            "        return x;\n"
            "    }\n"
            "};\n"
            "const Beta = struct {\n"
            "    pub fn check(x: u8) u8 {\n"
            "        return x + 2;\n"
            "    }\n"
            "};\n"
            "pub export fn proof_diamond_ok() void {\n"
            "    const x = zkani.any(u8);\n"
            "    zkani.assume(x < 200);\n"
            "    zkani.assert(left.run(x) == right.run(x), \"eq\");\n"
            "    zkani.cover(x == 0);\n"
            "}\n"
            "pub export fn proof_stem_collision() void {\n"
            "    const x = zkani.any(u8);\n"
            "    _ = helper(x);\n"
            "    _ = math.helper(x);\n"
            "}\n"
            "pub export fn proof_nested_struct() void {\n"
            "    const x = zkani.any(u8);\n"
            "    _ = Alpha.check(0);\n"
            "    _ = Beta.check(x);\n"
            "}\n",
            encoding="utf-8",
        )
        dep_args = [
            "--dep",
            f"base={graph / 'src' / 'base.zig'}",
            "--dep",
            f"left={graph / 'src' / 'left.zig'}",
            "--dep",
            f"right={graph / 'src' / 'right.zig'}",
            "--dep",
            f"math={graph / 'src' / 'math.zig'}",
        ]
        dia = run_cmd(
            [
                zkani,
                "verify",
                *dep_args,
                "--filter",
                "diamond_ok",
                str(graph / "proofs" / "math.zig"),
            ],
            cwd=repo,
        )
        assert dia.returncode == 0, f"diamond dep failed:\n{dia.stdout}"

        stem = run_cmd(
            [
                zkani,
                "verify",
                "--json",
                *dep_args,
                "--filter",
                "stem_collision",
                str(graph / "proofs" / "math.zig"),
            ],
            cwd=repo,
        )
        assert stem.returncode != 0
        stem_loc = json.loads(stem.stdout)["results"][0]["location"]
        assert stem_loc["file"].endswith("src/math.zig"), stem_loc
        assert stem_loc["line"] == 2, stem_loc

        nested = run_cmd(
            [
                zkani,
                "verify",
                "--json",
                *dep_args,
                "--filter",
                "nested_struct",
                str(graph / "proofs" / "math.zig"),
            ],
            cwd=repo,
        )
        assert nested.returncode != 0
        nested_loc = json.loads(nested.stdout)["results"][0]["location"]
        assert nested_loc["line"] == 16, nested_loc
        assert "x + 2" in nested_loc["source_line"], nested_loc

        # 4. CBMC ERROR message surfaced cleanly on wide u256 without bits.
        wide = root / "wide.zig"
        wide.write_text(
            'const zkani = @import("zkani");\n'
            "pub const panic = zkani.panic;\n"
            "pub export fn proof_wide() void {\n"
            "    const a = zkani.any(u256);\n"
            "    const b = zkani.any(i256);\n"
            "    zkani.cover(a == 0 and b == 0);\n"
            "}\n",
            encoding="utf-8",
        )
        wide_err = run_cmd(
            [zkani, "verify", "--object-bits", "2", "--json", str(wide)],
            cwd=repo,
        )
        assert wide_err.returncode != 0
        wide_row = json.loads(wide_err.stdout)["results"][0]
        assert wide_row["status"] == "tool_error", wide_row
        assert_contains(wide_row["reason"], "--object-bits", "wide_err")

        wide_ok = run_cmd(
            [zkani, "verify", "--object-bits", "10", str(wide)], cwd=repo
        )
        assert wide_ok.returncode == 0, f"wide_ok failed:\n{wide_ok.stdout}"

        # 5. Dotted filename (`v1.2.proof.zig`) maps accurately.
        dotted = root / "v1.2.proof.zig"
        dotted.write_text(
            'const zkani = @import("zkani");\n'
            "pub const panic = zkani.panic;\n"
            "pub export fn proof_dot() void {\n"
            "    const x = zkani.any(u8);\n"
            "    _ = x + 1;\n"
            "}\n",
            encoding="utf-8",
        )
        dot_res = run_cmd([zkani, "verify", "--json", str(dotted)], cwd=repo)
        assert dot_res.returncode != 0
        dot_loc = json.loads(dot_res.stdout)["results"][0]["location"]
        assert dot_loc is not None and dot_loc["line"] == 5, dot_loc

        # 6. >1024-line emitted C function maps to line 8 (`unreachable;`).
        big = root / "big_inline.zig"
        big.write_text(
            'const zkani = @import("zkani");\n'
            "pub const panic = zkani.panic;\n"
            "pub export fn proof_inline_big() void {\n"
            "    var acc: u32 = zkani.any(u32);\n"
            "    inline for (0..200) |k| {\n"
            "        acc +%= @as(u32, k);\n"
            "    }\n"
            "    if (acc == 999999) unreachable;\n"
            "}\n",
            encoding="utf-8",
        )
        big_res = run_cmd([zkani, "verify", "--json", str(big)], cwd=repo)
        assert big_res.returncode != 0
        big_loc = json.loads(big_res.stdout)["results"][0]["location"]
        assert big_loc is not None and big_loc["line"] == 8, big_loc

        # 7. Pipe-full (>64 MiB stdout) / SIGTERM-ignoring CBMC never hangs.
        huge = root / "huge_trace.zig"
        body = "".join(f"        a +%= {k};\n" for k in range(10))
        huge.write_text(
            'const zkani = @import("zkani");\n'
            "pub const panic = zkani.panic;\n"
            "pub export fn proof_huge() void {\n"
            "    var a: u8 = 1;\n"
            "    var i: u16 = 0;\n"
            "    while (i < 350) : (i += 1) {\n"
            f"{body}"
            "    }\n"
            "    const x = zkani.any(u8);\n"
            "    _ = x + 1;\n"
            "}\n",
            encoding="utf-8",
        )
        huge_res = run_cmd(
            [
                zkani,
                "verify",
                "--unwind",
                "352",
                "--object-bits",
                "14",
                "--timeout",
                "15",
                "--json",
                str(huge),
            ],
            cwd=repo,
        )
        assert huge_res.returncode != 0
        huge_row = json.loads(huge_res.stdout)["results"][0]
        assert huge_row["status"] in ("output_limit", "timeout"), huge_row


def main() -> int:
    if len(sys.argv) != 2:
        print(
            "usage: cli_integration.py <path-to-zkani-binary>",
            file=sys.stderr,
        )
        return 2

    zkani = str(Path(sys.argv[1]).resolve())
    repo = Path(__file__).resolve().parent.parent

    before_tmp = set(Path("/tmp").glob("zkani-run-*"))

    test_align_up_cli(zkani, repo)
    test_drift_and_failure_modes(zkani, repo)
    test_security_and_hardening_regressions(zkani, repo)
    test_installed_prefix_beats_parent_shadowing(zkani)
    test_downstream_consumer_build_zig(repo)

    after_tmp = set(Path("/tmp").glob("zkani-run-*"))
    leaked = after_tmp - before_tmp
    if leaked:
        raise AssertionError(f"leaked temporary directories: {sorted(leaked)}")

    print("zkani CLI & downstream addVerifyStep integration tests: ALL PASSED")
    return 0


if __name__ == "__main__":
    sys.exit(main())
