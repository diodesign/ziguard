# ziguard

[![CI](https://github.com/diodesign/ziguard/actions/workflows/ci.yml/badge.svg?branch=stable)](https://github.com/diodesign/ziguard/actions/workflows/ci.yml)

_I really, really, really wanna zig and ziguard_

ziguard is a Bounded Model Checker (BMC) for Zig powered by
`zig build-obj -ofmt=c` and the C Bounded Model Checker (CBMC). It checks
every input to your Zig code, up to the loop bounds you set, for Zig runtime
safety violations and failed assertions.

This branch (`devel`) tracks the `26.1` (`26.1.0`) beta development series
leading toward the `26.2` stable release. For the latest stable release
(`26.0.0`), see the `stable` branch or GitHub Releases.

## Overview

ziguard verifies Zig functions symbolically across all reachable inputs within
explicit loop bounds rather than sampling test cases. Proof harnesses import
production Zig modules directly, route all 28 Zig runtime safety hooks straight
to CBMC assertions, enforce reachability so contradictory assumptions fail
loudly, and map failing checks and concrete counterexamples back to original
`.zig` `file:line:col` locations with zero manual C translation.

For full reference guides, see [the documentation](docs/index.md):

- [**Usage and Command-Line Interface (CLI) reference**](docs/usage.md):
  writing proof harnesses, core primitives (`any` including tagged unions,
  `assume`, `assert`, `cover`), convenience helpers (`anyRange`, `anySlice`),
  allocator verification (`CheckedAllocator`), CLI flags, JavaScript Object
  Notation (JSON) output, `build.zig` integration (`ziguard.addVerifyStep`),
  and large-project memory scheduling recipes.
- [**Examples walkthrough**](docs/examples.md): progressive tour of alignment,
  runtime safety hooks, bounded loops, reachability, rich Zig types, tagged
  unions, allocator verification, and the standalone
  [`examples/showcase/`](examples/showcase/README.md) package.
- [**Architecture and technical details**](docs/architecture.md): verification
  pipeline, minimal CBMC shim, all 28 Zig panic hooks, inline assembly and
  target layout guards, source mapping, self-verification proofs, and
  self-test suites.
- [**Development and review standards**](docs/development.md): engineering,
  security, soundness, and documentation rules for contributors.

## Requirements and platforms

Install these tools in `PATH` on the host build machine:

- **Zig `0.17.0` or higher (`zig`)**: your verified modules must also compile
  on this Zig version, because ziguard invokes `zig build-obj -ofmt=c` from
  `PATH`.
- **CBMC `6.8.0` or newer (`cbmc` and `goto-cc`)**: Ubuntu 24.04 `apt` ships
  CBMC `5.95`, which is too old. Install `ubuntu-24.04-cbmc-6.8.0-Linux.deb`
  from the [CBMC 6.8.0 release](https://github.com/diffblue/cbmc/releases/tag/cbmc-6.8.0)
  (see [`.github/workflows/ci.yml`](.github/workflows/ci.yml) for the exact
  SHA-256 verified install commands).
- **Host C compiler (`gcc` or `clang`)**: used by `goto-cc`'s C preprocessor.
- **Python 3 and `bash`**: required only to run `zig build self-test`.

**Platforms:** Tested on Linux `x86_64`. macOS is untested (issue reports are
welcome). Windows is unsupported.

## Use it in your project

1. Add ziguard to your `build.zig.zon`:
   ```bash
   zig fetch --save git+https://github.com/diodesign/ziguard#v26.2.0
   ```
2. Wire a verification step in `build.zig` (do not pass a cross-target to
   `b.dependency("ziguard", .{})`; pass cross targets in `VerifyOptions`):
   ```zig
   const std = @import("std");
   const ziguard = @import("ziguard");

   pub fn build(b: *std.Build) void {
       const ziguard_dep = b.dependency("ziguard", .{});
       const verify = ziguard.addVerifyStep(b, ziguard_dep, .{
           .root_source_file = b.path("proofs/align_proof.zig"),
           .imports = &.{
               .{ .name = "math", .source_file = b.path("src/math.zig") },
           },
       });
       b.step("verify", "Run formal verification proofs").dependOn(verify);
   }
   ```
3. Write a proof harness importing your production module directly:
   ```zig
   const ziguard = @import("ziguard");
   const math = @import("math");

   pub const panic = ziguard.panic;

   pub export fn proof_align_up() void {
       const addr = ziguard.any(usize);
       const shift = ziguard.anyRange(u6, 0, 24);
       const alignment: usize = @as(usize, 1) << shift;
       const aligned = math.alignUp(addr, alignment);
       ziguard.assert(aligned >= addr, "aligned address never wraps");
       ziguard.cover(addr == 0 and aligned == 0);
       ziguard.cover(addr > 0 and aligned > addr);
   }
   ```
4. Run `zig build verify`. When `math.alignUp` contains an overflow bug (such
   as `(addr + (alignment - 1)) & ~(alignment - 1)` in
   [`examples/alignment/buggy.zig`](examples/alignment/buggy.zig)), ziguard
   reports the exact `.zig:line:col` and concrete failing inputs:

```text
[FAIL] proofs/align_proof.zig::proof_align_up -> Zig panic: integer overflow
  location: src/math.zig:4:18
  source:   return (addr + (alignment - 1)) & ~(alignment - 1);
  counterexample:
    addr = 18446744073696968704 (0xffffffffff400000)
    alignment = 16777216 (0x1000000)

Summary: 0/1 proofs passed, 1 failed
```

## Quick start (building ziguard itself)

1. Build the `ziguard` CLI and run unit tests:
   ```bash
   zig build && zig build test --summary all
   ```
2. Run all must-pass tour examples and ziguard's own self-verification proofs:
   ```bash
   zig build verify
   ```
   Pass `-j1` (or `--maxrss 10G` on 16 GiB hosts) to bound peak CBMC memory.
3. Inspect a mapped counterexample on the buggy alignment or showcase demos:
   ```bash
   ./zig-out/bin/ziguard verify examples/alignment/buggy.zig
   ```
4. Run the drift-prevention, CLI, and examples integration test suites:
   ```bash
   zig build self-test -j1
   ```

## Limitations

- **Bounded loops**: CBMC checks execution paths up to your `--unwind` bound
  and fails loudly via `--unwinding-assertions` if any loop can exceed it.
- **C-backend model, not shipped machine code**: ziguard verifies the C code
  emitted by `zig build-obj -ofmt=c` in `Debug` or `ReleaseSafe`, not compiled
  Low Level Virtual Machine (LLVM) `ReleaseFast` binaries.
- **Cross-object `@memcpy`**: Zig `-ofmt=c` emits raw cross-object pointer
  comparisons for `@memcpy` alias checks, so CBMC `--pointer-check` rejects
  disjoint `@memcpy` (including `Allocator.dupe` and `std.ArrayList.empty` /
  `initCapacity`). Use `@memmove` or `std.mem.copyForwards` for disjoint
  copies, and `std.ArrayList.initBuffer` with `appendBounded` for bounded
  lists.
- **Unchecked `@enumFromInt` and `@errorCast`**: upstream Zig `-ofmt=c` omits
  safety checks on both; validate untrusted tags explicitly via
  `std.enums.fromInt` or `switch`.
- **Allocator Use-After-Free (UAF) boundary**: `ziguard.CheckedAllocator`
  catches leaks, double frees, wrong-size/alignment frees, and allocator
  Application Programming Interface (API) UAF, but raw dangling pointer
  dereferences inside its single backing buffer are not caught by CBMC
  `--pointer-check`. Complement allocator proofs with native
  `std.heap.SafeAllocator` unit tests.
- **Sequential freestanding scope**: no Operating System (OS) Input/Output
  (I/O), sockets, system calls, libc, multi-threaded interleavings, or inline
  assembly (except pure `std.atomic.spinLoopHint()` CPU hints;
  `std.atomic.Value` is modeled sequentially). `std.HashMap` is untested, and
  `ziguard.any` does not yet support error unions, `@Vector`, or
  `f16`/`f80`/`f128`.
- **Platform coverage**: tested on Linux `x86_64` only.

## Contributing

Read [`CONTRIBUTING.md`](CONTRIBUTING.md) and
[`docs/development.md`](docs/development.md) before modifying code, tests, or
documentation. Report security or silent false-pass soundness issues privately
via [`SECURITY.md`](SECURITY.md). See
[`docs/architecture.md`](docs/architecture.md),
[`tests/README.md`](tests/README.md), and
[`proofs/README.md`](proofs/README.md) for details on the verification
pipeline, self-test suites, and formal self-verification proofs.

## Legal

Unless otherwise stated, ziguard source code and provided binaries are
distributed under the terms of the MIT License. See [`LICENSE.md`](LICENSE.md)
for the full text, [`CONTRIBUTORS.md`](CONTRIBUTORS.md) for copyright holders,
and [`SECURITY.md`](SECURITY.md) for patch eligibility and verification
non-certification terms.

All product names, logos, brands, trademarks, and registered trademarks are
property of their respective owners. Company, product, and service names used
in this repository are for identification purposes only and do not imply
endorsement.
