#!/usr/bin/env python3
"""ziguard drift-prevention self-test runner.

Reads declarative test cases from tests/cases.json, compiles each harness via
`zig build-obj -ofmt=c` -> `goto-cc -Wall -Wextra`, and runs `timeout 60 cbmc`
inside an ephemeral temporary directory that is always deleted on exit.
"""

from __future__ import annotations

import ctypes
import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any

CBMC_TIMEOUT_SECS = 60
COMPILE_TIMEOUT_SECS = 120
ERROR_SNIPPET_LIMIT = 1000
FORBIDDEN_BLOAT_SYMBOLS = (
    "debug_defaultPanic",
    "Io_Threaded",
    "debug_Dwarf_",
)
DEFAULT_VERIFY_FLAGS = (
    "--pointer-check",
    "--bounds-check",
    "--signed-overflow-check",
    "--div-by-zero-check",
    "--unwinding-assertions",
)


class SelfTestRunner:
    """Executes declarative ziguard self-tests inside an isolated temp dir."""

    def __init__(self, repo_root: Path, tmp_dir: Path) -> None:
        self.repo_root = repo_root
        self.tmp_dir = tmp_dir
        self.shim_path = repo_root / "shim" / "cbmc.h"
        self.lib_path = repo_root / "src" / "lib.zig"
        self.cache_dir = tmp_dir / "zig-cache"
        self.zig_lib_dir = discover_zig_lib_dir()
        self.goto_layout_flags, self.cbmc_layout_flags = host_layout_flags()
        self.compiled_cache: dict[tuple[str, str | None], Path] = {}
        self.results: list[tuple[str, str, bool, str]] = []

    def compile_zig_to_goto(
        self, rel_zig: str, target: str | None = None
    ) -> Path:
        key = (rel_zig, target)
        if key in self.compiled_cache:
            return self.compiled_cache[key]

        tag = target or "host"
        stem = rel_zig.replace("/", "__").replace(".zig", "")
        safe_name = re.sub(r"[^A-Za-z0-9._-]", "_", f"{stem}__{tag}")
        out_c = self.tmp_dir / f"{safe_name}.c"
        out_goto = self.tmp_dir / f"{safe_name}.goto"

        zig_cmd = [
            "zig",
            "build-obj",
            "-ofmt=c",
            "-fno-valgrind",
            "--cache-dir",
            str(self.cache_dir),
            "--dep",
            "ziguard",
            f"-Mroot={self.repo_root / rel_zig}",
            f"-Mziguard={self.lib_path}",
            f"-femit-bin={out_c}",
        ]
        if target is not None:
            zig_cmd.extend(["-target", target])

        zig_proc = subprocess.run(
            zig_cmd,
            capture_output=True,
            text=True,
            timeout=COMPILE_TIMEOUT_SECS,
        )
        if zig_proc.returncode != 0:
            msg = f"{zig_proc.stdout}{zig_proc.stderr}"
            raise RuntimeError(f"zig failed for {rel_zig} ({tag}):\n{msg}")

        c_text = out_c.read_text(encoding="utf-8", errors="replace")
        for forbidden in FORBIDDEN_BLOAT_SYMBOLS:
            if forbidden in c_text:
                raise RuntimeError(
                    f"anti-bloat failure in {rel_zig} ({tag}): '{forbidden}'"
                )

        goto_cmd = [
            "goto-cc",
            "-Wall",
            "-Wextra",
            *self.goto_layout_flags,
            f"-I{self.zig_lib_dir}",
            "-include",
            str(self.shim_path),
            str(out_c),
            "-o",
            str(out_goto),
        ]
        goto_proc = subprocess.run(
            goto_cmd,
            capture_output=True,
            text=True,
            timeout=COMPILE_TIMEOUT_SECS,
        )
        if goto_proc.returncode != 0:
            msg = f"{goto_proc.stdout}{goto_proc.stderr}"
            raise RuntimeError(f"goto-cc failed for {rel_zig} ({tag}):\n{msg}")
        warnings = (goto_proc.stdout + goto_proc.stderr).strip()
        if warnings:
            raise RuntimeError(
                f"goto-cc warnings in {rel_zig} ({tag}):\n{warnings}"
            )

        self.compiled_cache[key] = out_goto
        return out_goto

    def check_verify_pass(self, case: dict[str, Any]) -> None:
        label = case["label"]
        rel_zig = case["file"]
        func = case["func"]
        unwind = case.get("unwind")
        object_bits = case.get("object_bits")
        check_cover = case.get("check_cover", True)
        target = case.get("target")

        try:
            goto_file = self.compile_zig_to_goto(rel_zig, target=target)
            args = [
                *self.cbmc_layout_flags,
                "--function",
                func,
                *DEFAULT_VERIFY_FLAGS,
            ]
            extend_cbmc_opts(args, unwind, object_bits)
            args.append(str(goto_file))

            rc, payload = run_cbmc_json(args)
            status, props = extract_verify_status(payload)
            failed = [p for p in props if p.get("status") != "SUCCESS"]
            if rc != 0 or status != "success" or failed:
                fail_desc = "; ".join(
                    f"{p.get('property')}: {p.get('description')} "
                    f"({p.get('status')})"
                    for p in failed[:5]
                )
                raise RuntimeError(
                    f"expected PASS but got rc={rc}, status={status}, "
                    f"failed=[{fail_desc}]"
                )

            detail = f"verify OK ({len(props)} properties)"
            if check_cover:
                covered, total = run_cover_check(
                    goto_file, func, unwind, self.cbmc_layout_flags, object_bits
                )
                detail += f", cover OK ({covered}/{total} goals)"

            self.results.append((label, "MUST-PASS", True, detail))
        except Exception as exc:
            self.results.append((label, "MUST-PASS", False, str(exc)))

    def check_verify_fail(self, case: dict[str, Any]) -> None:
        label = case["label"]
        rel_zig = case["file"]
        func = case["func"]
        expected = case["expected_reason"]
        unwind = case.get("unwind")
        object_bits = case.get("object_bits")
        target = case.get("target")

        try:
            goto_file = self.compile_zig_to_goto(rel_zig, target=target)
            args = [
                *self.cbmc_layout_flags,
                "--function",
                func,
                *DEFAULT_VERIFY_FLAGS,
            ]
            extend_cbmc_opts(args, unwind, object_bits)
            args.append(str(goto_file))

            rc, payload = run_cbmc_json(args)
            status, props = extract_verify_status(payload)
            failed = [p for p in props if p.get("status") != "SUCCESS"]

            if rc != 10 or status != "failure" or not failed:
                raise RuntimeError(
                    f"expected FAILURE (rc=10) with '{expected}', got "
                    f"rc={rc}, status={status}, failed_count={len(failed)}"
                )

            no_body = [
                p
                for p in failed
                if "no-body" in (p.get("property") or "")
                or "no-body" in (p.get("description") or "")
            ]
            if no_body:
                prop = no_body[0]
                raise RuntimeError(
                    f"unexpected no-body failure: {prop.get('property')}: "
                    f"{prop.get('description')}"
                )

            allowed_extra = case.get("allowed_extra_reason")
            matched = [
                p
                for p in failed
                if expected in (p.get("description") or "")
                or expected in (p.get("property") or "")
            ]
            unexpected = [
                p
                for p in failed
                if expected not in (p.get("description") or "")
                and expected not in (p.get("property") or "")
                and not (
                    allowed_extra
                    and allowed_extra in (p.get("description") or "")
                )
            ]
            if not matched or unexpected:
                actual = "; ".join(
                    f"{p.get('property')}: {p.get('description')}"
                    for p in failed[:5]
                )
                raise RuntimeError(
                    f"failed for WRONG/EXTRA reason: expected only "
                    f"'{expected}', actual=[{actual}]"
                )

            hit = matched[0]
            trace = hit.get("trace")
            if not isinstance(trace, list) or len(trace) == 0:
                raise RuntimeError(
                    f"missing concrete counterexample trace for "
                    f"[{hit.get('property')}]"
                )
            detail = (
                f"caught [{hit.get('property')}] '{hit.get('description')}' "
                f"({len(trace)} trace steps)"
            )
            self.results.append((label, "MUST-FAIL", True, detail))
        except Exception as exc:
            self.results.append((label, "MUST-FAIL", False, str(exc)))

    def check_cover_fail(self, case: dict[str, Any]) -> None:
        label = case["label"]
        rel_zig = case["file"]
        func = case["func"]
        expect_zero = bool(case.get("expect_zero_goals", False))
        unwind = case.get("unwind")
        object_bits = case.get("object_bits")
        target = case.get("target")

        try:
            goto_file = self.compile_zig_to_goto(rel_zig, target=target)
            cover_args = [
                *self.cbmc_layout_flags,
                "--drop-unused-functions",
                "--cover",
                "cover",
                "--function",
                func,
            ]
            extend_cbmc_opts(cover_args, unwind, object_bits)
            cover_args.append(str(goto_file))

            cov_rc, cov_payload = run_cbmc_json(cover_args)
            if cov_rc != 0:
                raise RuntimeError(
                    f"cbmc --cover cover unexpectedly exited {cov_rc}"
                )
            covered, total, goals = extract_cover_summary(cov_payload)
            if expect_zero:
                if total != 0:
                    raise RuntimeError(
                        f"expected 0 cover goals, found {total}"
                    )
                detail = (
                    "caught 0 instrumented cover goals "
                    "(rejected CBMC's 0/0 100.0%)"
                )
                self.results.append((label, "MUST-FAIL-COVER", True, detail))
                return

            unsat = [g for g in goals if g.get("status") != "satisfied"]
            if total == 0:
                raise RuntimeError("expected >=1 cover goals, found 0")
            if not unsat or covered >= total:
                raise RuntimeError(
                    f"expected unsatisfied cover goal, but "
                    f"{covered}/{total} were satisfied"
                )
            unsat_ids = ", ".join(g.get("goal", "?") for g in unsat)
            detail = (
                f"caught unreachable cover ({covered}/{total} satisfied; "
                f"failed: {unsat_ids})"
            )
            self.results.append((label, "MUST-FAIL-COVER", True, detail))
        except Exception as exc:
            self.results.append((label, "MUST-FAIL-COVER", False, str(exc)))

    def run_case(self, case: dict[str, Any]) -> None:
        handlers = {
            "verify_pass": self.check_verify_pass,
            "verify_fail": self.check_verify_fail,
            "cover_fail": self.check_cover_fail,
        }
        handler = handlers.get(case["kind"])
        if handler is None:
            raise RuntimeError(f"unknown self-test case kind: {case['kind']}")
        handler(case)


def host_layout_flags() -> tuple[list[str], list[str]]:
    ptr_bits = ctypes.sizeof(ctypes.c_void_p) * 8
    long_bits = ctypes.sizeof(ctypes.c_long) * 8
    is_big = sys.byteorder == "big"
    width_flag = "--64" if ptr_bits == 64 else "--32"
    if ptr_bits == 64 and long_bits == 64:
        model_flag = "--LP64"
    elif ptr_bits == 64 and long_bits == 32:
        model_flag = "--LLP64"
    elif ptr_bits == 32 and long_bits == 32:
        model_flag = "--ILP32"
    else:
        raise RuntimeError(
            f"unsupported host ABI: ptr={ptr_bits}, long={long_bits}"
        )
    endian_flag = "--big-endian" if is_big else "--little-endian"
    big_val = 1 if is_big else 0
    goto_flags = [
        width_flag,
        endian_flag,
        f"-DZIGUARD_EXPECT_PTR_BITS={ptr_bits}",
        f"-DZIGUARD_EXPECT_LONG_BITS={long_bits}",
        f"-DZIGUARD_EXPECT_BIG_ENDIAN={big_val}",
    ]
    cbmc_flags = [width_flag, model_flag, endian_flag]
    return goto_flags, cbmc_flags


def discover_zig_lib_dir() -> str:
    env_out = subprocess.check_output(
        ["zig", "env"], text=True, timeout=COMPILE_TIMEOUT_SECS
    )
    match = re.search(r'\.lib_dir\s*=\s*"([^"]+)"', env_out)
    if not match:
        raise RuntimeError("failed to parse .lib_dir from `zig env`")
    return match.group(1)


def run_cbmc_json(args: list[str]) -> tuple[int, list[dict[str, Any]]]:
    cmd = ["timeout", str(CBMC_TIMEOUT_SECS), "cbmc", "--json-ui", *args]
    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode == 124:
        raise RuntimeError(
            f"CBMC timed out after {CBMC_TIMEOUT_SECS}s: {' '.join(cmd)}"
        )
    try:
        payload = json.loads(proc.stdout)
    except json.JSONDecodeError as exc:
        out_snip = proc.stdout[:ERROR_SNIPPET_LIMIT]
        err_snip = proc.stderr[:ERROR_SNIPPET_LIMIT]
        raise RuntimeError(
            f"CBMC did not emit valid JSON (exit={proc.returncode}): {exc}\n"
            f"STDOUT:\n{out_snip}\nSTDERR:\n{err_snip}"
        ) from exc
    if not isinstance(payload, list):
        raise RuntimeError(
            f"Unexpected CBMC JSON payload type: {type(payload)}"
        )
    return proc.returncode, payload


def extract_verify_status(
    payload: list[dict[str, Any]],
) -> tuple[str | None, list[dict[str, Any]]]:
    status = None
    prop_results: list[dict[str, Any]] = []
    for item in payload:
        if "cProverStatus" in item:
            status = item["cProverStatus"]
        if "result" in item and isinstance(item["result"], list):
            prop_results.extend(item["result"])
    return status, prop_results


def extract_cover_summary(
    payload: list[dict[str, Any]],
) -> tuple[int, int, list[dict[str, Any]]]:
    for item in payload:
        if "goals" in item and "totalGoals" in item and "goalsCovered" in item:
            return (
                int(item["goalsCovered"]),
                int(item["totalGoals"]),
                item["goals"],
            )
    raise RuntimeError("CBMC --cover cover JSON output missing goals summary")


def extend_cbmc_opts(
    args: list[str], unwind: int | None, object_bits: int | None
) -> None:
    if unwind is not None:
        args.extend(["--unwind", str(unwind)])
    if object_bits is not None:
        args.extend(["--object-bits", str(object_bits)])


def run_cover_check(
    goto_file: Path,
    func: str,
    unwind: int | None,
    layout_flags: list[str],
    object_bits: int | None = None,
) -> tuple[int, int]:
    cover_args = [
        *layout_flags,
        "--drop-unused-functions",
        "--cover",
        "cover",
        "--function",
        func,
    ]
    extend_cbmc_opts(cover_args, unwind, object_bits)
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
            f"cover enforcement failure: {covered}/{total} satisfied; "
            f"unsatisfied=[{unsat_desc}]"
        )
    return covered, total


def main() -> int:
    repo_root = Path(__file__).resolve().parent.parent
    cases_path = repo_root / "tests" / "cases.json"
    cases = json.loads(cases_path.read_text(encoding="utf-8"))

    with tempfile.TemporaryDirectory(prefix="ziguard-selftest-") as tmp_str:
        runner = SelfTestRunner(repo_root, Path(tmp_str))
        for case in cases:
            runner.run_case(case)

        passed = sum(1 for _, _, ok, _ in runner.results if ok)
        failed = len(runner.results) - passed

        print(
            f"ziguard self-test suite ({len(runner.results)} cases, "
            f"zig lib_dir={runner.zig_lib_dir}):"
        )
        for label, kind, ok, detail in runner.results:
            status_str = "PASS" if ok else "FAIL"
            print(f"  [{status_str}] ({kind:<15}) {label:<50} -> {detail}")

        print(
            f"\nSummary: {passed}/{len(runner.results)} passed, "
            f"{failed} failed (goto-cc -Wall -Wextra: 0 warnings)"
        )
        return 0 if failed == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
