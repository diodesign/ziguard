#!/usr/bin/env python3
"""Release-readiness and CLI edge-case regression tests for ziguard.

Imported by `tests/cli.py` to cover `$TMPDIR` empty/missing handling, UTF-8
JSON serialization safety, missing-tool diagnostics, strict `list` flag
validation, per-file syntax diagnostics, file-as-struct `Dwarf.zig`, and
interior path normalization.
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import tempfile
from pathlib import Path

from consumer import assert_contains, run_cmd


def test_release_regressions(ziguard: str, repo: Path) -> None:
    with tempfile.TemporaryDirectory(prefix="ziguard-rel-test-") as td:
        root = Path(td)
        _check_tmpdir_edge_cases(ziguard, repo, root)
        _check_utf8_and_assert_json_safety(ziguard, repo, root)
        _check_missing_tool_diagnostics(ziguard, repo, root)
        _check_cli_json_errors_and_paths(ziguard, repo, root)


def _run_with_env(
    cmd: list[str], cwd: Path, env: dict[str, str]
) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        cmd, cwd=cwd, env=env, capture_output=True, text=True, timeout=120
    )


def _check_tmpdir_edge_cases(ziguard: str, repo: Path, root: Path) -> None:
    # 1. Empty TMPDIR="" falls back to /tmp AND overrides child env TMPDIR.
    env_empty = dict(os.environ)
    env_empty["TMPDIR"] = ""
    res_empty = _run_with_env(
        [ziguard, "verify", "examples/alignment/fixed.zig"],
        cwd=repo,
        env=env_empty,
    )
    assert res_empty.returncode == 0, res_empty.stdout + res_empty.stderr

    # 2. Non-existent absolute & relative TMPDIR fail cleanly without creating
    #    any missing parent directories.
    missing_abs = root / "no_such_parent" / "sub"
    env_abs = dict(os.environ)
    env_abs["TMPDIR"] = str(missing_abs)
    res_abs = _run_with_env(
        [ziguard, "verify", "--json", "examples/alignment/fixed.zig"],
        cwd=repo,
        env=env_abs,
    )
    assert res_abs.returncode == 1, res_abs.stdout + res_abs.stderr
    assert not (root / "no_such_parent").exists(), "leaked missing parent dir!"
    abs_err = json.loads(res_abs.stdout)
    assert_contains(abs_err["error"], "TMPDIR", "missing_abs_tmpdir")

    env_rel = dict(os.environ)
    env_rel["TMPDIR"] = "rel_missing_parent/sub"
    fixed_zig = str(repo / "examples/alignment/fixed.zig")
    res_rel = _run_with_env(
        [ziguard, "verify", "--json", fixed_zig],
        cwd=root,
        env=env_rel,
    )
    assert res_rel.returncode == 1
    assert not (root / "rel_missing_parent").exists(), "leaked rel parent dir!"
    assert isinstance(json.loads(res_rel.stdout)["error"], str)


def _check_utf8_and_assert_json_safety(
    ziguard: str, repo: Path, root: Path
) -> None:
    # 3. 256-byte mid-UTF-8 assert, raw \xff assert, offset sub-slice assert,
    #    control escapes, and >512-byte mid-UTF-8 @compileError must ALL emit
    #    JSON strings (never integer arrays).
    pad255 = "a" * 255
    utf8_file = root / "utf8_cases.zig"
    utf8_file.write_text(
        'const ziguard = @import("ziguard");\n'
        "pub const panic = ziguard.panic;\n"
        "pub export fn proof_trunc_utf8() void {\n"
        "    const x = ziguard.any(u8);\n"
        f'    ziguard.assert(x < 10, "{pad255}é");\n'
        "    ziguard.cover(true);\n"
        "}\n"
        "pub export fn proof_raw_ff() void {\n"
        "    const x = ziguard.any(u8);\n"
        '    ziguard.assert(x < 10, "\\xff");\n'
        "    ziguard.cover(true);\n"
        "}\n"
        "pub export fn proof_subslice_offset() void {\n"
        "    const x = ziguard.any(u8);\n"
        '    const full = "prefix_actual_tail";\n'
        "    ziguard.assert(x < 10, full[7..13]);\n"
        "    ziguard.cover(true);\n"
        "}\n"
        "pub export fn proof_ctrl_escapes() void {\n"
        "    const x = ziguard.any(u8);\n"
        '    ziguard.assert(x < 10, "ok\\x07\\x08\\x0c\\x0bend");\n'
        "    ziguard.cover(true);\n"
        "}\n",
        encoding="utf-8",
    )
    res = run_cmd([ziguard, "verify", "--json", str(utf8_file)], cwd=repo)
    assert res.returncode == 1
    rows = {r["function"]: r for r in json.loads(res.stdout)["results"]}
    for name, row in rows.items():
        assert isinstance(row["reason"], str), (name, row["reason"])
    assert rows["proof_trunc_utf8"]["reason"] == (
        f"ziguard.assert failed: {pad255}"
    )
    assert rows["proof_raw_ff"]["reason"] == "ziguard.assert failed"
    assert rows["proof_subslice_offset"]["reason"] == "ziguard.assert failed"
    assert rows["proof_ctrl_escapes"]["reason"] == (
        "ziguard.assert failed: okend"
    )

    pad500 = "é" * 260
    comp_utf8 = root / "compile_utf8.zig"
    comp_utf8.write_text(
        f'comptime {{ @compileError("{pad500}"); }}\n'
        "pub export fn proof_never() void {}\n",
        encoding="utf-8",
    )
    comp_res = run_cmd([ziguard, "verify", "--json", str(comp_utf8)], cwd=repo)
    assert comp_res.returncode == 1
    comp_row = json.loads(comp_res.stdout)["results"][0]
    assert isinstance(comp_row["reason"], str), comp_row["reason"]
    assert comp_row["status"] == "compile_error"


def _check_missing_tool_diagnostics(
    ziguard: str, repo: Path, root: Path
) -> None:
    # 4. Missing zig / goto-cc / cbmc must emit actionable tool_error + JSON.
    tools = {name: shutil.which(name) for name in ("zig", "goto-cc", "cbmc")}
    if any(p is None for p in tools.values()):
        return

    for missing in ("zig", "goto-cc", "cbmc"):
        bin_dir = root / f"bin_no_{missing}"
        bin_dir.mkdir()
        for name, target_path in tools.items():
            if name != missing and target_path is not None:
                (bin_dir / name).symlink_to(target_path)
        # Keep system utilities (gcc/cc/as) available for goto-cc preprocessor
        # when testing missing cbmc only; for zig/goto-cc keep minimal PATH.
        path_val = str(bin_dir)
        if missing == "cbmc":
            for sys_tool in ("gcc", "cc", "clang"):
                sys_path = shutil.which(sys_tool)
                if sys_path is not None:
                    (bin_dir / sys_tool).symlink_to(sys_path)
        env = dict(os.environ)
        env["PATH"] = path_val
        res = _run_with_env(
            [ziguard, "verify", "--json", "examples/alignment/fixed.zig"],
            cwd=repo,
            env=env,
        )
        assert res.returncode == 1, (missing, res.stdout, res.stderr)
        row = json.loads(res.stdout)["results"][0]
        assert row["status"] == "tool_error", (missing, row)
        assert_contains(
            row["reason"],
            f"required tool '{missing}' not found in PATH",
            f"missing_{missing}",
        )


def _check_cli_json_errors_and_paths(
    ziguard: str, repo: Path, root: Path
) -> None:
    # 5. `list` rejects verify-only flags with exit 2 and valid JSON on --json.
    bad_list = run_cmd(
        [ziguard, "list", "--unwind", "4", "examples/alignment/fixed.zig"],
        cwd=repo,
    )
    assert bad_list.returncode == 2
    assert_contains(bad_list.stderr, "only valid for 'verify'", "list_flag")

    bad_list_json = run_cmd(
        [
            ziguard,
            "list",
            "--json",
            "--unwind",
            "4",
            "examples/alignment/fixed.zig",
        ],
        cwd=repo,
    )
    assert bad_list_json.returncode == 2
    assert isinstance(json.loads(bad_list_json.stdout)["error"], str)

    # 6. Syntax error & zero harnesses emit structured JSON naming the file.
    bad_zig = root / "broken_syntax.zig"
    bad_zig.write_text("pub export fn proof_bad( { }\n", encoding="utf-8")
    syn = run_cmd([ziguard, "verify", "--json", str(bad_zig)], cwd=repo)
    assert syn.returncode == 1
    syn_json = json.loads(syn.stdout)
    assert_contains(syn_json["error"], "broken_syntax.zig", "syntax_file")

    empty_zig = root / "no_proofs.zig"
    empty_zig.write_text(
        "pub fn helper() u32 { return 1; }\n", encoding="utf-8"
    )
    zero = run_cmd([ziguard, "verify", "--json", str(empty_zig)], cwd=repo)
    assert zero.returncode == 1
    assert_contains(json.loads(zero.stdout)["error"], "proof_*", "zero_json")

    # 7. File-as-struct `Dwarf.zig` passes without bloat_error, and interior
    #    `/./` and `//` paths deduplicate cleanly.
    sub = root / "sub"
    sub.mkdir()
    dwarf_fs = sub / "Dwarf.zig"
    dwarf_fs.write_text(
        'const ziguard = @import("ziguard");\n'
        "pub const panic = ziguard.panic;\n"
        "x: u32,\n"
        "pub export fn proof_file_struct_dwarf() void {\n"
        "    const d = ziguard.any(@This());\n"
        '    ziguard.assert(d.x == d.x, "reflexive");\n'
        "    ziguard.cover(d.x == 0);\n"
        "}\n",
        encoding="utf-8",
    )
    dedup = run_cmd(
        [ziguard, "verify", "--json", "sub/./Dwarf.zig", "sub//Dwarf.zig"],
        cwd=root,
    )
    assert dedup.returncode == 0, dedup.stdout + dedup.stderr
    dedup_data = json.loads(dedup.stdout)
    assert dedup_data["total"] == 1 and dedup_data["passed"] == 1, dedup_data
