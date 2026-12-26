#!/usr/bin/env python3
"""External downstream Zig consumer test for `ziguard.addVerifyStep`.

Creates an isolated temp Zig package depending on ziguard via build.zig.zon,
verifies a directly imported production module targeting riscv64-freestanding
passes when fixed, and fails non-zero with a mapped production `.zig:line`
counterexample when buggy.
"""

from __future__ import annotations

import json
import os
import shutil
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
    with tempfile.TemporaryDirectory(prefix="ziguard-consumer-") as td:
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
            "        .ziguard = .{\n"
            f'            .path = "{rel_repo}",\n'
            "        },\n"
            "    },\n"
            '    .paths = .{ "build.zig", "build.zig.zon", "src", "proofs" },\n'
            "}\n",
            encoding="utf-8",
        )

        (proj / "build.zig").write_text(
            'const std = @import("std");\n'
            'const ziguard = @import("ziguard");\n\n'
            "pub fn build(b: *std.Build) void {\n"
            '    const ziguard_dep = b.dependency("ziguard", .{});\n'
            "    const verify = ziguard.addVerifyStep(b, ziguard_dep, .{\n"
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
            'const ziguard = @import("ziguard");\n'
            'const page_math = @import("page_math");\n'
            "pub const panic = ziguard.panic;\n\n"
            "pub export fn proof_page_align() void {\n"
            "    const addr = ziguard.any(u64);\n"
            "    const res = page_math.pageAlignUp(addr);\n"
            "    if (res) |aligned| {\n"
            '        ziguard.assert(aligned >= addr, "monotonic");\n'
            "        ziguard.assert(\n"
            "            (aligned & (page_math.PAGE_SIZE - 1)) == 0,\n"
            '            "aligned",\n'
            "        );\n"
            "    }\n"
            "    ziguard.cover(res != null and res.? == addr);\n"
            "    ziguard.cover(res != null and res.? > addr);\n"
            "    ziguard.cover(res == null);\n"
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


def test_installed_prefix_beats_parent_shadowing(ziguard: str) -> None:
    """Installed `../share/ziguard` must take precedence over `../..` assets."""
    src_bin = Path(ziguard).resolve()
    src_share = src_bin.parent.parent / "share" / "ziguard"
    if not src_share.is_dir():
        raise AssertionError(f"missing installed share dir: {src_share}")

    with tempfile.TemporaryDirectory(prefix="ziguard-prefix-sec-") as td:
        root = Path(td)
        parent = root / "parent"
        prefix = parent / "prefix"
        (prefix / "bin").mkdir(parents=True)
        shutil.copy2(src_bin, prefix / "bin" / src_bin.name)
        shutil.copytree(src_share, prefix / "share" / "ziguard")
        alloc_asset = (
            prefix / "share" / "ziguard" / "src" / "lib" / "allocator.zig"
        )
        if not alloc_asset.is_file():
            raise AssertionError(f"missing installed allocator: {alloc_asset}")

        # Plant a hostile no-op shim and broken lib in `<prefix>/..` (which is
        # `exe_dir/../..`, e.g., `/tmp` when installed to `/tmp/<name>`).
        (parent / "shim").mkdir(parents=True)
        (parent / "src").mkdir(parents=True)
        (parent / "shim" / "cbmc.h").write_text(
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
        (parent / "src" / "lib.zig").write_text(
            "pub fn broken() void {}\n", encoding="utf-8"
        )

        empty_cwd = root / "empty_cwd"
        empty_cwd.mkdir()
        installed_bin = str(prefix / "bin" / src_bin.name)

        buggy = empty_cwd / "buggy.zig"
        buggy.write_text(
            'const ziguard = @import("ziguard");\n'
            "pub const panic = ziguard.panic;\n"
            "pub export fn proof_parent_shadow_overflow() void {\n"
            "    const a = ziguard.any(u32);\n"
            "    const b = ziguard.any(u32);\n"
            "    const c = a + b;\n"
            "    ziguard.cover(c == 0);\n"
            "}\n"
            "pub export fn proof_parent_shadow_assert() void {\n"
            '    ziguard.assert(false, "must fail");\n'
            "    ziguard.cover(true);\n"
            "}\n",
            encoding="utf-8",
        )
        bad = run_cmd(
            [installed_bin, "verify", "--json", str(buggy)], cwd=empty_cwd
        )
        assert bad.returncode == 1, (bad.returncode, bad.stdout, bad.stderr)
        bad_rows = {
            r["function"]: r for r in json.loads(bad.stdout)["results"]
        }
        ov_row = bad_rows["proof_parent_shadow_overflow"]
        assert ov_row["status"] == "fail", ov_row
        assert_contains(
            ov_row["reason"],
            "Zig panic: integer overflow",
            "prefix_shadow_overflow",
        )
        as_row = bad_rows["proof_parent_shadow_assert"]
        assert as_row["status"] == "fail", as_row
        assert_contains(
            as_row["reason"],
            "ziguard.assert failed: must fail",
            "prefix_shadow_assert",
        )

        valid = empty_cwd / "valid.zig"
        valid.write_text(
            'const ziguard = @import("ziguard");\n'
            "pub const panic = ziguard.panic;\n"
            "const Msg = union(enum) { idle: void, val: u8 };\n"
            "pub export fn proof_parent_shadow_ok() void {\n"
            "    const a = ziguard.anyRange(u32, 1, 8);\n"
            "    const b = ziguard.any(u32);\n"
            "    const sum, const ov = @addWithOverflow(a, b);\n"
            '    if (ov == 0) ziguard.assert(sum >= a, "monotonic");\n'
            "    const m = ziguard.any(Msg);\n"
            "    var sbuf: [4]u8 = undefined;\n"
            "    const sl = ziguard.anySlice(&sbuf);\n"
            "    var abuf: [32]u8 align(8) = undefined;\n"
            "    var ca = ziguard.CheckedAllocator(2).init(&abuf, .{\n"
            "        .oom = .nondet,\n"
            "    });\n"
            "    defer ca.assertNoLeaks();\n"
            "    if (ca.allocator().alloc(u8, 4)) |p| {\n"
            "        ca.allocator().free(p);\n"
            "    } else |_| {}\n"
            "    ziguard.cover(ov == 0 and m == .idle and sl.len == 0);\n"
            "    ziguard.cover(ov != 0 and m == .val and sl.len == 4);\n"
            "}\n",
            encoding="utf-8",
        )
        ok = run_cmd(
            [
                installed_bin,
                "verify",
                "--json",
                "--object-bits",
                "10",
                str(valid),
            ],
            cwd=empty_cwd,
        )
        assert ok.returncode == 0, (ok.returncode, ok.stdout, ok.stderr)
        ok_row = json.loads(ok.stdout)["results"][0]
        assert ok_row["status"] == "pass", ok_row
