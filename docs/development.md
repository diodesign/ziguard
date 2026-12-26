# ziguard development and review standards

This document defines the engineering, safety, security, and documentation
standards for ziguard. Every contribution to `src/`, `shim/`, `examples/`,
`proofs/`, `tests/`, `build.zig`, and `docs/` follows these rules.

## Priority hierarchy

ziguard prioritizes **Safety > Security > Soundness > Correctness >
Maintainability**. In a Bounded Model Checker (BMC), a silent false pass, an
unverified code path, or an unchecked error is a P0 security defect.

## Structural and formatting rules

- **Line width**: Wrap all `.zig`, `.h`, `.sh`, `.py`, `.md`, and `.yml` files
  at `<= 80` columns (excluding markdown table rows and long URLs). Format all
  Zig files with `zig fmt`.
- **File size**: Keep every source and script file `<= 500` lines. Decompose
  growing modules into cohesive subfolders (`src/lib/panic.zig`,
  `src/cli/args.zig`, `src/cli/pipeline.zig`) rather than flat
  `prefix_subname.zig` clusters.
- **Zero dead code and zero stubs**: Every top-level declaration must have a
  production caller or belong to the documented public Application Programming
  Interface (API). Remove superseded code and its orphaned unit tests
  immediately. Never commit `TODO` stubs or silent no-ops.
- **Submodule test wiring**: Place unit `test` blocks at the bottom of the
  `.zig` file they test, call `std.testing.refAllDecls(@This())`, and import
  every child submodule (`_ = @import("sub.zig");`) inside its parent's
  `test` block so `zig build test` executes every unit test.
- **Mechanism versus policy**: Define repository paths once in a single
  `Layout` struct at the top of `build.zig`, separate test-case data from
  runner logic (`tests/cases.json` and `tests/runner.py`), and keep
  `build.zig` cache-pure with `b.findProgramLazy`, `addPassthruArgs`, and
  `addFileInput`.

## Idiomatic Zig rules

- **Enum dispatch**: Never write `if (std.mem.eql(...)) else if (...)` chains
  for commands, Command-Line Interface (CLI) flags, or JavaScript Object
  Notation (JSON) status keys. Define an `enum`, parse with
  `std.meta.stringToEnum`, and dispatch with `switch`.
- **Modern Zig APIs (Zig `0.17.0` or higher)**: Use `@backingInt`,
  `@fromBackingInt`, `@splat`, `allocator.print`, `list.last()`,
  `std.heap.SafeAllocator`, and `std.process.Init` / `std.Io` APIs
  consistently.
- **Integer safety and literals**: Annotate local variables initialized from
  `@min` or `@max` with comptime literals (`const n: usize = @min(x, 64);`),
  use checked (`std.math.add`, `std.math.mul`, `std.math.sub`) or saturating
  (`+|`, `-|`) arithmetic on external lengths and offsets, write hexadecimal
  literals in lowercase (`0x5a`), and replace magic numbers with named
  constants.

## Memory ownership and borrow-checker discipline

- **Dynamic allocation first**: Avoid guessed fixed stack buffers when an
  allocator is available. Every remaining fixed buffer (such as a streaming
  Input/Output (I/O) buffer) must use a named constant with a one-line comment
  justifying its size.
- **Never swallow errors**: Propagate errors with `try` or handle every error
  explicitly. Never discard formatting or cleanup failures with silent
  `catch return` or `catch {}`.
- **Lifetime and leak proofs**: Pair every allocation and ephemeral temporary
  directory immediately with `defer` or `errdefer`. Trace pointer and slice
  lifetimes across container growth (`ArrayList.append`) to prevent
  Use-After-Free (UAF) bugs, and run allocator-using unit tests under
  `std.heap.SafeAllocator` to prove zero memory leaks.

## Security and soundness mandates

- **Zero shell injection**: Invoke `zig`, `goto-cc`, and the C Bounded Model
  Checker (CBMC) directly via argv arrays (`std.process.spawn`), never through
  `sh -c` or string interpolation.
- **Isolated temporary workspaces**: Sanitize ephemeral filenames derived
  from harness or function names, honor `$TMPDIR` (falling back to `/tmp`),
  reject path traversal and invalid target files, pass `--cache-dir` inside
  the ephemeral temp directory so verification never pollutes repository
  caches, and remove every ephemeral directory via `defer` (never bypass
  cleanup traps with `exec`).
- **Bounded execution and Denial of Service (DoS) prevention**: Bound every
  loop and queue, enforce an explicit timeout on every CBMC invocation, and
  cap captured `stdout` and `stderr` sizes so runaway traces cannot exhaust
  host memory.
- **Zero silent false passes**: Always pass explicit target layout flags
  (`-target`, `--64`/`--32`, `--LP64`/`--LLP64`/`--ILP32`,
  `--little-endian`/`--big-endian`, and `-DZIGUARD_EXPECT_*` compile-time
  `_Static_assert` guards) plus `--bounds-check --pointer-check
  --signed-overflow-check --div-by-zero-check --unwinding-assertions` to
  CBMC. Reject incompatible cross-Application Binary Interface (ABI) or
  cross-endianness targets, `no-body` failures, parse errors, timeouts, and
  non-zero exit codes loudly. Enforce `--drop-unused-functions --cover cover
  --json-ui` loudly, failing whenever `totalGoals == 0` or `goalsCovered !=
  totalGoals` while cover checking is enabled. Detect accidental hosted panic
  bloat (`debug_defaultPanic`, `Io_Threaded`, `debug_Dwarf_`) and inline
  assembly (excluding exact `std.atomic.spinLoopHint()` CPU no-op hints),
  failing loudly with actionable diagnostics.
- **Supply-chain and source hygiene**: Allow zero backdoors, zero hidden
  bypasses, zero outbound network calls, and zero hidden Unicode
  bidirectional control characters (`U+200B..U+200F`, `U+202A..U+202E`,
  `U+2066..U+2069`, `U+FEFF`).

## Documentation standards

Write all documentation and comments in clear American English using active
voice, present tense, sentence-case headings, and `<= 80` columns (excluding
tables and long URLs). Expand abbreviations on first use per page, cater to
both users and maintainers, and keep documentation synchronized with the code
in the same change.

## Versioning and branching model

ziguard uses Calendar Versioning (CalVer) in `YY.minor.patch` format (matching
Zig's three-part `build.zig.zon` version schema without leading zeros):

- **Even minor numbers** (`26.0.0`, `26.2.0`, `27.0.0`) mark stable releases
  on the `stable` branch, tagged with signed tags (`v26.0.0`).
- **Odd minor numbers** (`26.1.0`, `26.3.0`) mark beta development series on
  the `devel` branch leading toward the next stable release.
- **Patch numbers** (`26.0.1`) carry bug or security fixes on the latest
  stable series (see [`SECURITY.md`](../SECURITY.md)).

Development integrates on `devel` (where Continuous Integration (CI) runs on
maintainer pushes); when a release is ready, maintainers run all four
pre-commit gates, fast-forward or merge `devel` into `stable` (which also runs
CI), and cut a signed release tag.

## Pre-commit verification gates

Run all gates before committing or merging changes:

1. Check formatting and structural limits:
   `zig fmt --check build.zig build.zig.zon src examples proofs tests` plus
   line width (`<= 80` columns), file size (`<= 500` lines), lowercase hex,
   and Unicode Trojan-Source checks.
2. Run unit tests (with `std.heap.SafeAllocator` leak checks across all
   submodules): `zig build && zig build test --summary all`.
3. Run the drift-prevention, CLI, and examples integration test suites:
   `zig build self-test`.
4. Run tour examples and ziguard self-verification proofs:
   `zig build verify-examples`, `zig build verify-self`, and
   `zig build verify`.

---

See also: [Documentation index](index.md) ·
[Usage and CLI reference](usage.md) ·
[Examples walkthrough](examples.md) ·
[Architecture and technical details](architecture.md)
