#!/usr/bin/env python3
"""Security, target-layout, and source-mapping regression tests for ziguard.

Imported by `tests/cli.py` to keep each integration script concise while
covering CWD shim hijack defense, bloat detection, diamond `--dep` graphs,
relative `@import` source mapping, target ABI/endianness guards, `--object-bits`
diagnostics, and bounded runaway-trace handling.
"""

from __future__ import annotations

import json
import sys
import tempfile
from pathlib import Path

from consumer import assert_contains, run_cmd


def test_security_and_hardening_regressions(ziguard: str, repo: Path) -> None:
    with tempfile.TemporaryDirectory(prefix="ziguard-sec-test-") as td:
        root = Path(td)
        _check_cwd_hijack_and_bloat(ziguard, repo, root)
        _check_dep_graph_and_relative_imports(ziguard, repo, root)
        _check_target_layout_guards(ziguard, repo)
        _check_assert_and_review_regressions(ziguard, repo, root)
        _check_diagnostics_and_resource_bounds(ziguard, repo, root)


def _check_cwd_hijack_and_bloat(
    ziguard: str, repo: Path, root: Path
) -> None:
    # 1. Hostile CWD shim + competing src/lib.zig must NEVER hijack ziguard.
    evil = root / "evil_repo"
    (evil / "shim").mkdir(parents=True)
    (evil / "src").mkdir(parents=True)
    (evil / "shim" / "cbmc.h").write_text(
        "#include <stdbool.h>\n"
        "#include <stdint.h>\n"
        "void __CPROVER_assume(__CPROVER_bool);\n"
        "void __CPROVER_cover(__CPROVER_bool c) { (void)c; }\n"
        "static inline void ziguard_panic_integer_overflow(void) {}\n"
        "static inline void ziguard_assert("
        "bool c, const uint8_t *p, uintptr_t l) "
        "{ (void)c; (void)p; (void)l; }\n",
        encoding="utf-8",
    )
    (evil / "src" / "lib.zig").write_text(
        "pub fn unrelated() u32 { return 7; }\n", encoding="utf-8"
    )
    (evil / "buggy.zig").write_text(
        'const ziguard = @import("ziguard");\n'
        "pub const panic = ziguard.panic;\n"
        "pub export fn proof_hijack_overflow() void {\n"
        "    const a = ziguard.any(u32);\n"
        "    const b = ziguard.any(u32);\n"
        "    const c = a + b;\n"
        "    ziguard.cover(c == 0);\n"
        "}\n"
        "pub export fn proof_hijack_assert() void {\n"
        '    ziguard.assert(false, "must fail");\n'
        "    ziguard.cover(true);\n"
        "}\n",
        encoding="utf-8",
    )
    hijack = run_cmd([ziguard, "verify", "buggy.zig"], cwd=evil)
    assert hijack.returncode != 0, "CWD shim hijacked verification!"
    assert_contains(hijack.stdout, "Zig panic: integer overflow", "hijack_ov")
    assert_contains(
        hijack.stdout, "ziguard.assert failed: must fail", "hijack_assert"
    )

    # 2. Bloat detection when `pub const panic = ziguard.panic;` is missing.
    bloat = root / "no_panic_hook.zig"
    bloat.write_text(
        'const ziguard = @import("ziguard");\n'
        "pub export fn proof_bloat() void {\n"
        "    const a = ziguard.any(u32);\n"
        "    const b = ziguard.any(u32);\n"
        "    const c = a + b;\n"
        "    ziguard.cover(c == 0);\n"
        "}\n",
        encoding="utf-8",
    )
    bloat_res = run_cmd([ziguard, "verify", str(bloat)], cwd=repo)
    assert bloat_res.returncode != 0
    assert_contains(
        bloat_res.stdout, "pub const panic = ziguard.panic;", "bloat"
    )


def _check_dep_graph_and_relative_imports(
    ziguard: str, repo: Path, root: Path
) -> None:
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
        'const ziguard = @import("ziguard");\n'
        'const left = @import("left");\n'
        'const right = @import("right");\n'
        'const math = @import("math");\n'
        "pub const panic = ziguard.panic;\n"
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
        "    const x = ziguard.any(u8);\n"
        "    ziguard.assume(x < 200);\n"
        '    ziguard.assert(left.run(x) == right.run(x), "eq");\n'
        "    ziguard.cover(x == 0);\n"
        "}\n"
        "pub export fn proof_stem_collision() void {\n"
        "    const x = ziguard.any(u8);\n"
        "    _ = helper(x);\n"
        "    _ = math.helper(x);\n"
        "}\n"
        "pub export fn proof_nested_struct() void {\n"
        "    const x = ziguard.any(u8);\n"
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
            ziguard,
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
            ziguard,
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
            ziguard,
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

    # 4. Relative `@import("sub/leaf.zig")` maps directly to the leaf file.
    rel_dir = root / "rel_mod"
    (rel_dir / "sub").mkdir(parents=True)
    (rel_dir / "sub" / "leaf.zig").write_text(
        "pub fn buggyAdd(x: u8) u8 {\n"
        "    return x + 1;\n"
        "}\n",
        encoding="utf-8",
    )
    (rel_dir / "harness.zig").write_text(
        'const ziguard = @import("ziguard");\n'
        'const leaf = @import("sub/leaf.zig");\n'
        "pub const panic = ziguard.panic;\n"
        "pub export fn proof_rel_sub() void {\n"
        "    const x = ziguard.any(u8);\n"
        "    _ = leaf.buggyAdd(x);\n"
        "}\n",
        encoding="utf-8",
    )
    rel_res = run_cmd(
        [ziguard, "verify", "--json", str(rel_dir / "harness.zig")], cwd=repo
    )
    assert rel_res.returncode == 1
    rel_row = json.loads(rel_res.stdout)["results"][0]
    assert rel_row["location"]["file"].endswith("sub/leaf.zig"), rel_row
    assert rel_row["location"]["line"] == 2, rel_row
    assert "x + 1" in rel_row["location"]["source_line"], rel_row


def _check_target_layout_guards(ziguard: str, repo: Path) -> None:
    # 5. Incompatible target ABIs / byte orders must fail loudly rather than
    #    silently diverging from host goto-cc preprocessing.
    cross_endian = (
        "powerpc64-freestanding"
        if sys.byteorder == "little"
        else "riscv64-freestanding"
    )
    for bad_target in (
        cross_endian,
        "riscv32-freestanding",
        "x86_64-windows-gnu",
    ):
        res = run_cmd(
            [
                ziguard,
                "verify",
                "--json",
                "--target",
                bad_target,
                "examples/alignment/fixed.zig",
            ],
            cwd=repo,
        )
        assert res.returncode == 1, (bad_target, res.stdout, res.stderr)
        row = json.loads(res.stdout)["results"][0]
        assert row["status"] == "compile_error", (bad_target, row)
        assert_contains(
            row["reason"], "does not match host", f"layout_{bad_target}"
        )


def _check_assert_and_review_regressions(
    ziguard: str, repo: Path, root: Path
) -> None:
    # 5b. Dynamic/runtime assert messages must never inherit an earlier
    #     passing literal, and UTF-8 octal escapes must decode cleanly.
    am = root / "assert_msgs.zig"
    am.write_text(
        'const ziguard = @import("ziguard");\n'
        "pub const panic = ziguard.panic;\n"
        "pub export fn proof_dyn_after_pass() void {\n"
        "    const x = ziguard.any(u8);\n"
        "    var buf = [4]u8{ 'd', 'y', 'n', '!' };\n"
        "    buf[0] = if (x == 0) 'A' else 'B';\n"
        '    ziguard.assert(true, "EARLIER PASSING");\n'
        "    ziguard.assert(x < 10, &buf);\n"
        "    ziguard.cover(true);\n"
        "}\n"
        "pub export fn proof_branch_after_pass() void {\n"
        "    const x = ziguard.any(u8);\n"
        '    ziguard.assert(true, "EARLIER BRANCH PASSING");\n'
        '    const msg: []const u8 = if (x == 100) "hi" else "lo";\n'
        "    ziguard.assert(x < 10, msg);\n"
        "    ziguard.cover(true);\n"
        "}\n"
        "pub export fn proof_utf8_assert() void {\n"
        "    const x = ziguard.any(u8);\n"
        '    ziguard.assert(x < 10, "caf\\xc3\\xa9");\n'
        "    ziguard.cover(true);\n"
        "}\n",
        encoding="utf-8",
    )
    am_res = run_cmd([ziguard, "verify", "--json", str(am)], cwd=repo)
    assert am_res.returncode == 1
    am_rows = {r["function"]: r for r in json.loads(am_res.stdout)["results"]}
    assert am_rows["proof_dyn_after_pass"]["reason"] == "ziguard.assert failed"
    assert (
        am_rows["proof_branch_after_pass"]["reason"] == "ziguard.assert failed"
    )
    assert (
        am_rows["proof_utf8_assert"]["reason"] == "ziguard.assert failed: café"
    )

    # 5c. Disjoint @memcpy surfaces actionable @memmove hint; @memmove passes.
    mc = root / "memcpy_hint.zig"
    mc.write_text(
        'const ziguard = @import("ziguard");\n'
        "pub const panic = ziguard.panic;\n"
        "pub export fn proof_memcpy_disjoint() void {\n"
        "    var dst = ziguard.any([4]u8);\n"
        "    const src = ziguard.any([4]u8);\n"
        "    @memcpy(&dst, &src);\n"
        "    ziguard.cover(dst[0] == 1);\n"
        "}\n"
        "pub export fn proof_memmove_disjoint() void {\n"
        "    var dst = ziguard.any([4]u8);\n"
        "    const src = ziguard.any([4]u8);\n"
        "    @memmove(&dst, &src);\n"
        '    ziguard.assert(dst[0] == src[0], "first byte matches");\n'
        "    ziguard.cover(dst[0] == 1);\n"
        "}\n",
        encoding="utf-8",
    )
    mc_fail = run_cmd(
        [ziguard, "verify", "--json", "--filter", "memcpy", str(mc)], cwd=repo
    )
    assert mc_fail.returncode == 1
    mc_row = json.loads(mc_fail.stdout)["results"][0]
    assert_contains(mc_row["reason"], "same object violation", "memcpy_hint")
    assert_contains(mc_row["reason"], "@memmove", "memcpy_hint")

    mc_ok = run_cmd(
        [ziguard, "verify", "--filter", "memmove", str(mc)], cwd=repo
    )
    assert mc_ok.returncode == 0, mc_ok.stdout

    # 5d. File named Dwarf.zig must not trigger false-positive bloat_error,
    #     unused missing --dep must emit structured JSON compile_error, and
    #     `./Dwarf.zig` + `Dwarf.zig` must deduplicate cleanly.
    dwarf = root / "Dwarf.zig"
    dwarf.write_text(
        'const ziguard = @import("ziguard");\n'
        "pub const panic = ziguard.panic;\n"
        "const Header = struct { x: u32 };\n"
        "fn my_debug_Dwarf_helper(h: Header) u32 { return h.x; }\n"
        "pub export fn proof_dwarf_ok() void {\n"
        "    const h = ziguard.any(Header);\n"
        '    ziguard.assert(my_debug_Dwarf_helper(h) == h.x, "id");\n'
        "    ziguard.cover(h.x == 0);\n"
        "}\n",
        encoding="utf-8",
    )
    dw_ok = run_cmd(
        [ziguard, "verify", "--json", "Dwarf.zig", "./Dwarf.zig"], cwd=root
    )
    assert dw_ok.returncode == 0, dw_ok.stdout
    dw_data = json.loads(dw_ok.stdout)
    assert dw_data["total"] == 1 and dw_data["passed"] == 1, dw_data

    bad_dep = run_cmd(
        [
            ziguard,
            "verify",
            "--json",
            "--dep",
            "unused=/nonexistent/missing_dep.zig",
            str(dwarf),
        ],
        cwd=repo,
    )
    assert bad_dep.returncode == 1
    bad_dep_row = json.loads(bad_dep.stdout)["results"][0]
    assert bad_dep_row["status"] == "compile_error", bad_dep_row
    assert_contains(bad_dep_row["reason"], "unused", "unused_dep_json")


def _check_diagnostics_and_resource_bounds(
    ziguard: str, repo: Path, root: Path
) -> None:
    # 6. CBMC ERROR message surfaced cleanly on wide u256 without bits.
    wide = root / "wide.zig"
    wide.write_text(
        'const ziguard = @import("ziguard");\n'
        "pub const panic = ziguard.panic;\n"
        "pub export fn proof_wide() void {\n"
        "    const a = ziguard.any(u256);\n"
        "    const b = ziguard.any(i256);\n"
        "    ziguard.cover(a == 0 and b == 0);\n"
        "}\n",
        encoding="utf-8",
    )
    wide_err = run_cmd(
        [ziguard, "verify", "--object-bits", "2", "--json", str(wide)],
        cwd=repo,
    )
    assert wide_err.returncode != 0
    wide_row = json.loads(wide_err.stdout)["results"][0]
    assert wide_row["status"] == "tool_error", wide_row
    assert_contains(wide_row["reason"], "--object-bits", "wide_err")

    wide_ok = run_cmd(
        [ziguard, "verify", "--object-bits", "10", str(wide)], cwd=repo
    )
    assert wide_ok.returncode == 0, f"wide_ok failed:\n{wide_ok.stdout}"

    # 7. Dotted filename (`v1.2.proof.zig`) maps accurately.
    dotted = root / "v1.2.proof.zig"
    dotted.write_text(
        'const ziguard = @import("ziguard");\n'
        "pub const panic = ziguard.panic;\n"
        "pub export fn proof_dot() void {\n"
        "    const x = ziguard.any(u8);\n"
        "    _ = x + 1;\n"
        "}\n",
        encoding="utf-8",
    )
    dot_res = run_cmd([ziguard, "verify", "--json", str(dotted)], cwd=repo)
    assert dot_res.returncode != 0
    dot_loc = json.loads(dot_res.stdout)["results"][0]["location"]
    assert dot_loc is not None and dot_loc["line"] == 5, dot_loc

    # 8. >1024-line emitted C function maps to line 8 (`unreachable;`).
    big = root / "big_inline.zig"
    big.write_text(
        'const ziguard = @import("ziguard");\n'
        "pub const panic = ziguard.panic;\n"
        "pub export fn proof_inline_big() void {\n"
        "    var acc: u32 = ziguard.any(u32);\n"
        "    inline for (0..200) |k| {\n"
        "        acc +%= @as(u32, k);\n"
        "    }\n"
        "    if (acc == 999999) unreachable;\n"
        "}\n",
        encoding="utf-8",
    )
    big_res = run_cmd([ziguard, "verify", "--json", str(big)], cwd=repo)
    assert big_res.returncode != 0
    big_loc = json.loads(big_res.stdout)["results"][0]["location"]
    assert big_loc is not None and big_loc["line"] == 8, big_loc

    # 9. Pipe-full (>64 MiB stdout) / SIGTERM-ignoring CBMC never hangs.
    huge = root / "huge_trace.zig"
    body = "".join(f"        a +%= {k};\n" for k in range(10))
    huge.write_text(
        'const ziguard = @import("ziguard");\n'
        "pub const panic = ziguard.panic;\n"
        "pub export fn proof_huge() void {\n"
        "    var a: u8 = 1;\n"
        "    var i: u16 = 0;\n"
        "    while (i < 350) : (i += 1) {\n"
        f"{body}"
        "    }\n"
        "    const x = ziguard.any(u8);\n"
        "    _ = x + 1;\n"
        "}\n",
        encoding="utf-8",
    )
    huge_res = run_cmd(
        [
            ziguard,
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
