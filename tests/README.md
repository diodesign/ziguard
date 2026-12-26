# ziguard self-test and integration suites

This directory contains three verification suites (see also
[`docs/architecture.md`](../docs/architecture.md)):

- **Drift-prevention self-tests** (`run.sh`, `runner.py`,
  `cases.json`): exercises `ziguard.panic`, `ziguard.any`, `ziguard.anyRange`,
  `ziguard.anySlice`, `ziguard.CheckedAllocator`, `ziguard.assume`,
  `ziguard.assert`, `ziguard.cover`, atomics with `std.crypto.secureZero`, and
  the C Bounded Model Checker (CBMC) end-to-end across 75 must-pass and
  must-fail harnesses.
- **Command-Line Interface (CLI) and downstream `build.zig` integration tests**
  (`cli.py`, `hardening.py`, `release_checks.py`, `consumer.py`): exercises
  `ziguard list`, `ziguard verify`, `--json`, source-location mapping
  (including relative `@import` submodules), counterexample extraction,
  `@compileError` rejections and exact diagnostic messages for allocators and
  tagged unions, target layout guards, bloat detection, `$TMPDIR` and UTF-8
  JavaScript Object Notation (JSON) edge cases, missing-tool diagnostics,
  `riscv64-freestanding`, installed `src/lib/allocator.zig` bundling, and an
  external Zig consumer project wired via `ziguard.addVerifyStep`.
- **Examples and standalone showcase integration tests**
  (`examples.py`): exercises every tour example under `examples/`
  (must-pass and must-fail) plus the standalone `examples/showcase/` project
  (`zig build`, `zig build run`, `zig build test`, `zig build verify`, and the
  negative demo proof).

## Running the suites

```bash
# Run the drift-prevention, CLI, and examples integration test suites
# (use `-j1` on memory-constrained hosts to run CBMC sequentially):
zig build self-test -j1

# Run only the 75-case CBMC drift-prevention self-test suite:
./tests/run.sh

# Run native Zig unit tests (including SafeAllocator leak checks):
zig build test --summary all
```

All three suites store temporary `.c`, `.goto`, and `--cache-dir` artifacts in
ephemeral directories under `$TMPDIR` (defaulting to `/tmp`) that are deleted
automatically on exit, leaving the repository clean.

## Anti-drift enforcement rules

`tests/runner.py` enforces these invariants on every run:

- **Zero compiler warnings**: every generated C file compiled with
  `goto-cc -Wall -Wextra -include shim/cbmc.h` emits zero warnings.
- **Zero hosted panic bloat**: generated C never pulls in
  `debug_defaultPanic`, `Io_Threaded`, or `debug_Dwarf_` symbols on host or
  `-target x86_64-freestanding`.
- **Exact failure matching and counterexample traces**: every must-fail
  verification harness exits `10` (never a compile error, timeout, or
  `no-body` failure), fails exclusively on its expected CBMC property or
  panic description with explicit host layout flags plus `--bounds-check
  --pointer-check --signed-overflow-check --div-by-zero-check
  --unwinding-assertions`, and emits a non-empty counterexample trace.
- **Loud `--cover cover` enforcement**: the runner parses `--json-ui` with
  `--drop-unused-functions` and fails loudly whenever `totalGoals == 0` or
  any goal status is not `satisfied`.
- **Bounded execution**: every `cbmc` invocation uses `timeout 60`.

## Test inventory

| File | Coverage |
| --- | --- |
| `tests/cases.json` | Declarative manifest of all 75 drift-prevention self-test cases. |
| `tests/integer_overflow.zig` | Unsigned overflow (`must-fail`), signed overflow (`must-fail`), checked arithmetic (`must-pass` + cover). |
| `tests/slice_bounds.zig` | Out-of-bounds indexing (`must-fail`), `start > end` sub-slicing (`must-fail`), bounds-checked access (`must-pass` + cover). |
| `tests/runtime_panics.zig` | Null unwrap, `unreachable`, division by zero, `@panic`, `std.debug.assert`, and narrowing `@intCast` (`must-fail` and guarded `must-pass` pairs). |
| `tests/cover_reachability.zig` | Contradictory `assume`, `cover(false)`, unreachable branch, unreachable helper cover, zero-goal rejection, and multi-harness isolation. |
| `tests/unwind_bounds.zig` | Bounded loop with `--unwind 4` (`must-fail` unwinding assertion) and `--unwind 10` (`must-pass` + cover). |
| `tests/pointers_and_structs.zig` | Backing arrays with pointers/slices, regular/`packed`/`extern` structs, optionals, 1024-variant exhaustive enum, broken invariant, out-of-bounds (OOB) write, null C pointer dereference, `@ptrFromInt` cast-to-null, and dangling stack pointer access (`must-fail` and guarded `must-pass` pairs). |
| `tests/allocators.zig` | `std.heap.FixedBufferAllocator` and `ziguard.CheckedAllocator` Out-Of-Memory (OOM), leak, double-free, unowned/wrong-length/wrong-alignment free, zero-length raw alloc/resize, `max_live`, and resize-of-freed harnesses (`must-pass` and `must-fail` pairs). |
| `tests/tagged_unions.zig` | Tagged unions (all forms, 32-variant union, `noreturn` skipping, inactive field panic, unreachable variant cover), `ziguard.anyRange`, and `ziguard.anySlice` (including 65-element `--unwind` and OOB panic). |
| `tests/atomics_and_crypto.zig` | `std.atomic.Value`, `std.atomic.spinLoopHint()`, and `std.crypto.secureZero` on host and `riscv64-freestanding` (`must-pass` and `must-fail` pairs). |
| `tests/cli.py`, `tests/hardening.py`, `tests/release_checks.py` | End-to-end CLI verification, `--json` schema, mapped `.zig:line:col` counterexamples (including relative imports and struct fields), `@compileError` rejections and exact-message checks, inline assembly rejection, target layout guards, security hardening, `$TMPDIR`/UTF-8/missing-tool checks, and bloat diagnostics. |
| `tests/consumer.py` | External Zig consumer test verifying `ziguard.addVerifyStep` on `riscv64-freestanding`, installed `src/lib/allocator.zig` bundling, and allocator/union proofs from an isolated prefix. |
| `tests/examples.py` | End-to-end test exercising every tour example in `examples/` and the standalone `examples/showcase/` project. |
