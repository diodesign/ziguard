#!/usr/bin/env python3
"""External downstream Zig 0.17.0 consumer test for `zkani.addVerifyStep`.

Creates an isolated temporary Zig package depending on zkani via build.zig.zon,
verifies a directly imported production module targeting riscv64-freestanding
passes when fixed, and fails non-zero with a mapped production `.zig:line`
counterexample when buggy.
"""

from __future__ import annotations

import os
import subprocess
import tempfile
from pathlib import Path

CMD_TIMEOUT_SECS = 120


def run_cmd(
    argv: list[str], cwd: Path | None = None
) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        argv,
        cwd=str(cwd) if cwd else None,
        capture_output=True,
        text=True,
        timeout=CMD_TIMEOUT_SECS,
    )


def assert_contains(haystack: str, needle: str, ctx: str) -> None:
    if needle not in haystack:
        raise AssertionError(
            f"[{ctx}] expected {needle!r} in output:\n{haystack}"
        )


def test_downstream_consumer_build_zig(repo: Path) -> None:
    with tempfile.TemporaryDirectory(prefix="zkani-consumer-") as td:
        proj = Path(td)
        (proj / "src").mkdir()
        (proj / "proofs").mkdir()

        rel_repo = os.path.relpath(repo, proj)
        (proj / "build.zig.zon").write_text(
            ".{\n"
            "    .name = .demo_consumer,\n"
            '    .version = "0.1.0",\n'
            "    .fingerprint = 0x72f10f7966d858bf,\n"
            '    .minimum_zig_version = "0.17.0",\n'
            "    .dependencies = .{\n"
            "        .zkani = .{\n"
            f'            .path = "{rel_repo}",\n'
            "        },\n"
            "    },\n"
            '    .paths = .{ "build.zig", "build.zig.zon", "src", "proofs" },\n'
            "}\n",
            encoding="utf-8",
        )

        (proj / "build.zig").write_text(
            'const std = @import("std");\n'
            'const zkani = @import("zkani");\n\n'
            "pub fn build(b: *std.Build) void {\n"
            '    const zkani_dep = b.dependency("zkani", .{});\n'
            "    const verify = zkani.addVerifyStep(b, zkani_dep, .{\n"
            '        .root_source_file = b.path("proofs/page_proof.zig"),\n'
            "        .imports = &.{\n"
            "            .{\n"
            '                .name = "page_math",\n'
            '                .source_file = b.path("src/page_math.zig"),\n'
            "            },\n"
            "        },\n"
            '        .target = "riscv64-freestanding",\n'
            "    });\n"
            '    const step = b.step("verify", "Run formal proofs");\n'
            "    step.dependOn(verify);\n"
            "}\n",
            encoding="utf-8",
        )

        fixed_math = (
            "pub const PAGE_SIZE: u64 = 4096;\n"
            "pub fn pageAlignUp(addr: u64) ?u64 {\n"
            "    const mask = PAGE_SIZE - 1;\n"
            "    const sum, const ov = @addWithOverflow(addr, mask);\n"
            "    if (ov != 0) return null;\n"
            "    return sum & ~mask;\n"
            "}\n"
        )
        (proj / "src" / "page_math.zig").write_text(
            fixed_math, encoding="utf-8"
        )

        (proj / "proofs" / "page_proof.zig").write_text(
            'const zkani = @import("zkani");\n'
            'const page_math = @import("page_math");\n'
            "pub const panic = zkani.panic;\n\n"
            "pub export fn proof_page_align() void {\n"
            "    const addr = zkani.any(u64);\n"
            "    const res = page_math.pageAlignUp(addr);\n"
            "    if (res) |aligned| {\n"
            '        zkani.assert(aligned >= addr, "monotonic");\n'
            "        zkani.assert(\n"
            "            (aligned & (page_math.PAGE_SIZE - 1)) == 0,\n"
            '            "aligned",\n'
            "        );\n"
            "    }\n"
            "    zkani.cover(res != null and res.? == addr);\n"
            "    zkani.cover(res != null and res.? > addr);\n"
            "    zkani.cover(res == null);\n"
            "}\n",
            encoding="utf-8",
        )

        ok = run_cmd(["zig", "build", "verify"], cwd=proj)
        if ok.returncode != 0:
            raise AssertionError(
                f"downstream fixed verify failed ({ok.returncode}):\n"
                f"{ok.stdout}{ok.stderr}"
            )

        buggy_math = (
            "pub const PAGE_SIZE: u64 = 4096;\n"
            "pub fn pageAlignUp(addr: u64) ?u64 {\n"
            "    const mask = PAGE_SIZE - 1;\n"
            "    return (addr + mask) & ~mask;\n"
            "}\n"
        )
        (proj / "src" / "page_math.zig").write_text(
            buggy_math, encoding="utf-8"
        )

        bad = run_cmd(["zig", "build", "verify"], cwd=proj)
        assert bad.returncode != 0
        combined = bad.stdout + bad.stderr
        assert_contains(combined, "Zig panic: integer overflow", "downstream")
        assert_contains(combined, "page_math.zig:4:", "downstream_loc")
        assert_contains(combined, "addr =", "downstream_cex")
