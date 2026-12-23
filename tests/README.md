# zkani self-test and integration suites

This directory contains three verification suites:

- **Drift-prevention self-tests** (`run_self_tests.sh`, `runner.py`,
  `cases.json`): exercises `zkani.panic`, `zkani.any`, `zkani.assume`,
  `zkani.assert`, `zkani.cover`, and the C Bounded Model Checker (CBMC)
  end-to-end across 34 must-pass and must-fail harnesses.
- **Command-Line Interface (CLI) and downstream `build.zig` integration tests**
  (`cli_integration.py`, `consumer_integration.py`): exercises `zkani list`,
  `zkani verify`, `--json`, source-location mapping, counterexample extraction,
  bloat detection, `riscv64-freestanding`, and an external Zig `0.17.0`
  consumer project wired via `zkani.addVerifyStep`.
- **Examples and standalone showcase integration tests**
  (`examples_integration.py`): exercises every tour example under `examples/`
  (must-pass and must-fail) plus the standalone `examples/showcase/` project
  (`zig build`, `zig build run`, `zig build test`, `zig build verify`, and the
  negative demo proof).

## Running the suites

```bash
# Run the drift-prevention, CLI, and examples integration test suites:
zig build self-test

# Run only the 34-case CBMC drift-prevention self-test suite:
./tests/run_self_tests.sh

# Run native Zig unit tests (including SafeAllocator leak checks):
zig build test --summary all
```

All three suites store temporary `.c`, `.goto`, and `--cache-dir` artifacts in
ephemeral directories under `/tmp` that are deleted automatically on exit,
leaving the repository clean.

## Anti-drift enforcement rules

`tests/runner.py` enforces these invariants on every run:

- **Zero compiler warnings**: every generated C file compiled with
  `goto-cc -Wall -Wextra -include shim/zkani_cbmc_shim.h` emits zero warnings.
- **Zero hosted panic bloat**: generated C never pulls in
  `debug_defaultPanic`, `Io_Threaded`, or `Dwarf_` symbols on host or
  `-target x86_64-freestanding`.
- **Exact failure matching**: every must-fail verification harness exits `10`
  (never a compile error, timeout, or `no-body` failure) and fails exclusively
  on its expected CBMC property or panic description with
  `--bounds-check --pointer-check --signed-overflow-check --div-by-zero-check
  --unwinding-assertions`.
- **Loud `--cover cover` enforcement**: the runner parses `--json-ui` with
  `--drop-unused-functions` and fails loudly whenever `totalGoals == 0` or
  any goal status is not `satisfied`.
- **Bounded execution**: every `cbmc` invocation uses `timeout 60`.

## Test inventory

| File | Coverage |
| --- | --- |
| `tests/cases.json` | Declarative manifest of all 34 drift-prevention self-test cases. |
| `tests/integer_overflow.zig` | Unsigned overflow (`must-fail`), signed overflow (`must-fail`), checked arithmetic (`must-pass` + cover). |
| `tests/slice_bounds.zig` | Out-of-bounds indexing (`must-fail`), `start > end` sub-slicing (`must-fail`), bounds-checked access (`must-pass` + cover). |
| `tests/runtime_panics.zig` | Null unwrap, `unreachable`, division by zero, `@panic`, and `std.debug.assert` (`must-fail` and guarded `must-pass` pairs). |
| `tests/cover_reachability.zig` | Contradictory `assume`, `cover(false)`, unreachable branch, unreachable helper cover, zero-goal rejection, and multi-harness isolation. |
| `tests/unwind_bounds.zig` | Bounded loop with `--unwind 4` (`must-fail` unwinding assertion) and `--unwind 10` (`must-pass` + cover). |
| `tests/pointers_and_structs.zig` | Backing arrays with pointers/slices, regular/`packed`/`extern` structs, optionals, 1024-variant exhaustive enum, broken invariant, and out-of-bounds (OOB) write. |
| `tests/cli_integration.py` | End-to-end CLI verification, `--json` schema, mapped `.zig:line:col` counterexamples, security hardening, and bloat diagnostics. |
| `tests/consumer_integration.py` | External Zig `0.17.0` consumer test verifying `zkani.addVerifyStep` on `riscv64-freestanding`. |
| `tests/examples_integration.py` | End-to-end test exercising every tour example in `examples/` and the standalone `examples/showcase/` project. |
