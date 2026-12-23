# zkani

A standalone Bounded Model Checker (BMC) for Zig `0.17.0` powered by
`zig build-obj -ofmt=c` and the C Bounded Model Checker (CBMC).

## Overview

zkani verifies Zig functions symbolically across all reachable inputs rather
than sampling test cases. Proof harnesses import `@import("zkani")`, declare
`pub const panic = zkani.panic;`, and verify safety properties directly
against production Zig modules with zero manual C translation.

Core anti-drift guarantees enabled by default:

- **Zig runtime safety hooks**: `zkani.panic` routes all 28 Zig `0.17.0`
  runtime safety checks (integer overflow, slice bounds, null unwrap, division
  by zero, `unreachable`, `@panic`) directly to CBMC assertions without
  pulling in hosted formatting or DWARF unwinding bloat.
- **Loud reachability checks**: `zkani verify` enforces CBMC `--cover cover`
  with `--drop-unused-functions` by default and fails if zero `zkani.cover`
  goals exist or any goal is unreachable.
- **Strict safety flags**: Every verification run passes `--bounds-check`,
  `--pointer-check`, `--signed-overflow-check`, `--div-by-zero-check`, and
  `--unwinding-assertions`, and rejects `no-body` failures loudly.
- **Zig source mapping**: Failure reports and counterexample traces map back
  to original `.zig` `file:line:col` locations and Zig variable names.

## Prerequisites

Install these tools in `PATH` on the host build machine:

- Zig `0.17.0` (`zig`)
- CBMC `6.8.0` or newer (`cbmc` and `goto-cc`)
- Python 3 and `bash` (only for `zig build self-test`)

## Quick start

1. Build the `zkani` Command-Line Interface (CLI) and run unit tests:
   ```bash
   zig build && zig build test --summary all
   ```
2. Run all must-pass tour examples and zkani's own self-verification proofs:
   ```bash
   zig build verify
   ```
   You can also run the tour examples (`zig build verify-examples`) or
   self-verification proofs (`zig build verify-self`) individually.
3. Run the CLI against the buggy alignment example to inspect a mapped
   counterexample:
   ```bash
   ./zig-out/bin/zkani verify examples/alignment/align_up_buggy.zig
   ```
4. Run the drift-prevention, CLI, and examples integration test suites:
   ```bash
   zig build self-test
   ```

## Writing a proof harness

Export zero-argument `proof_*` functions and bind `pub const panic`:

```zig
const zkani = @import("zkani");

pub const panic = zkani.panic;

pub export fn proof_checked_add() void {
    const a = zkani.any(u32);
    const b = zkani.any(u32);
    const sum, const ov = @addWithOverflow(a, b);
    if (ov == 0) {
        zkani.assert(sum >= a, "non-overflowing sum is monotonic");
    }
    zkani.cover(ov == 0);
    zkani.cover(ov != 0);
}
```

## CLI reference

Run `zkani help` to inspect all options. Common commands:

```bash
# Discover proof_* harnesses using Zig's Abstract Syntax Tree (AST) parser:
zkani list examples/

# Verify a file or directory with an explicit loop bound and target:
zkani verify --unwind 16 --target riscv64-freestanding proofs/

# Verify a harness importing a production module and emit JavaScript Object
# Notation (JSON):
zkani verify --dep math=src/math.zig --json proofs/math_proof.zig
```

## Integrating with `build.zig`

Add `zkani` to your project's `build.zig.zon`, import `@import("zkani")` in
`build.zig`, and call `zkani.addVerifyStep`:

```zig
const std = @import("std");
const zkani = @import("zkani");

pub fn build(b: *std.Build) void {
    const zkani_dep = b.dependency("zkani", .{});
    const verify = zkani.addVerifyStep(b, zkani_dep, .{
        .root_source_file = b.path("proofs/math_proof.zig"),
        .imports = &.{
            .{ .name = "math", .source_file = b.path("src/math.zig") },
        },
        .target = "riscv64-freestanding",
        .unwind = 16,
    });
    b.step("verify", "Run formal verification proofs").dependOn(verify);
}
```

## Repository layout

| Path | Role |
| --- | --- |
| `src/lib.zig`, `src/lib/panic.zig` | Core primitives (`any`, `assume`, `assert`, `cover`) and 28-method Zig `0.17.0` panic namespace. |
| `src/cli.zig`, `src/cli/` | Modular CLI driver (`args`, `discover`, `pipeline`, `cbmc`, `source_map`, `counterexample`, `report`). |
| `shim/zkani_cbmc_shim.h` | Minimal sound CBMC compatibility header injected via `goto-cc -include`. |
| `examples/` | Progressive tour ([`examples/README.md`](examples/README.md)) covering alignment, runtime safety, bounded loops, reachability, rich Zig types, and the standalone [`examples/showcase/`](examples/showcase/README.md) Zig `0.17.0` package. |
| `proofs/` | Formal self-verification proofs ([`proofs/README.md`](proofs/README.md)) verifying `zkani`'s own `src/cli/` argument parser, stem sanitizer, bloat detector, source mapper, and anti-drift verdict classifier. |
| `tests/` | Declarative CBMC drift-prevention suite (`cases.json`, `runner.py`), CLI integration tests (`cli_integration.py`, `consumer_integration.py`), and full examples/showcase integration tests (`examples_integration.py`). |
| `docs/development.md` | Engineering, security, review, and documentation standards for contributors. |

## Contributing

Read [`development.md`](docs/development.md) before modifying code or tests.
See [`README.md`](tests/README.md) for details on the self-test suites.

## Legal

Unless otherwise stated, zkani source code and provided binaries are
distributed under the terms of the MIT License. See [`LICENSE.md`](LICENSE.md)
for the full text and [`CONTRIBUTORS.md`](CONTRIBUTORS.md) for the list of
copyright holders.

All product names, logos, brands, trademarks, and registered trademarks are
property of their respective owners. Company, product, and service names used
in this repository are for identification purposes only and do not imply
endorsement.
